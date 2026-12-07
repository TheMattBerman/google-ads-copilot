#!/usr/bin/env bash
# test_apply_commit.sh — gads-apply.sh commit: confirm code, expiry, drift,
# read-only switch, stdin can't confirm, partial failure, registry lock.
# shellcheck disable=SC2010  # ls | grep on known, generated file names
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

# _plan DRAFT_FIXTURE [extra plan args] → sets D, PLAN_OUT, PLAN_ID, CODE
_plan() {
  D=$(t_draft "$1"); shift
  PLAN_OUT=$("$APPLY" plan "$D" "$@" 2>&1) || fail "plan failed: $PLAN_OUT"
  PLAN_ID=$(plan_id_from "$PLAN_OUT")
  CODE=$(code_from "$PLAN_OUT")
}
_registry() { printf '%s/audit-trail/reversal-registry.json' "$GADS_WORKSPACE"; }
_log() { printf '%s/audit-trail/_log.md' "$GADS_WORKSPACE"; }

commit_success() {
  t_setup apply_basic
  _plan approved-negatives.md
  local out rc=0
  out=$("$APPLY" commit "$PLAN_ID" --confirm "$CODE" 2>&1) || rc=$?
  assert_exit 0 "$rc"
  assert_eq 2 "$(mutate_count)"
  assert_eq 2 "$(jq '[.reversals[] | select(.status == "active" and .verified == true)] | length' "$(_registry)")"
  assert_eq "customers/1234567890/campaignCriteria/111~9101" "$(jq -r '.reversals[0].reversalResourceName' "$(_registry)")"
  assert_file_mode "$(_registry)" 600
  assert_file_contains "$D" "Applied: 2026-12-07T12:00:00Z via plan ${PLAN_ID}"
  assert_file_contains "$GADS_WORKSPACE/drafts/_index.md" "(applied 2026-12-07 via ${PLAN_ID})"
  assert_eq "## Applied" "$(awk '/approved-negatives.md/{print last; exit} /^## /{last=$0}' "$GADS_WORKSPACE/drafts/_index.md")"
  assert_file_contains "$(_log)" "Apply Session"
  assert_eq "2026-12-07T12:00:00Z" "$(jq -r .committed_at "$GADS_WORKSPACE/audit-trail/plans/${PLAN_ID}.json")"
  # Reversal ids: rev-YYYYMMDD-6hex.
  assert_eq 2 "$(jq '[.reversals[].id | select(test("^rev-20261207-[0-9a-f]{6}$"))] | length' "$(_registry)")"
}

commit_bad_code() {
  t_setup apply_basic
  _plan approved-negatives.md
  local out rc=0
  out=$("$APPLY" commit "$PLAN_ID" --confirm deadbeef 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "code"
  rc=0; "$APPLY" commit "$PLAN_ID" >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
  assert_eq 0 "$(mutate_count)"
}

commit_expired() {
  t_setup apply_basic
  _plan approved-negatives.md
  local out rc=0
  out=$(GADS_NOW=2026-12-07T12:15:01Z "$APPLY" commit "$PLAN_ID" --confirm "$CODE" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "expired"
  assert_eq 0 "$(mutate_count)"
}

commit_draft_changed() {
  t_setup apply_basic
  _plan approved-negatives.md
  echo "edited after planning" >> "$D"
  local out rc=0
  out=$("$APPLY" commit "$PLAN_ID" --confirm "$CODE" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "Draft changed"
  assert_eq 0 "$(mutate_count)"
}

commit_plan_tampered() {
  t_setup apply_basic
  _plan approved-negatives.md
  local pf="$GADS_WORKSPACE/audit-trail/plans/${PLAN_ID}.json"
  jq '.actions[0].mutation.operation.create.keyword.text = "something else"' "$pf" > "$pf.tmp" && mv "$pf.tmp" "$pf"
  local rc=0
  "$APPLY" commit "$PLAN_ID" --confirm "$CODE" >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
  assert_eq 0 "$(mutate_count)"
}

commit_once() {
  t_setup apply_basic
  _plan approved-negatives.md
  "$APPLY" commit "$PLAN_ID" --confirm "$CODE" >/dev/null 2>&1 || fail "first commit failed"
  local out rc=0
  out=$("$APPLY" commit "$PLAN_ID" --confirm "$CODE" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "already committed"
  assert_eq 2 "$(mutate_count)"
}

commit_budget_flag() {
  t_setup apply_basic
  _plan approved-budget.md
  local out rc=0
  out=$("$APPLY" commit "$PLAN_ID" --confirm "$CODE" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "--confirm-budgets"
  assert_eq 0 "$(mutate_count)"
  rc=0
  out=$("$APPLY" commit "$PLAN_ID" --confirm "$CODE" --confirm-budgets 2>&1) || rc=$?
  assert_exit 0 "$rc"
  assert_eq 2 "$(mutate_count)"
  assert_eq "50000000,60000000" "$(jq -r '[.reversals[].beforeMicros] | join(",")' "$(_registry)")"
  assert_eq "55000000,55000000" "$(jq -r '[.reversals[].afterMicros] | join(",")' "$(_registry)")"
}

commit_drift_skips() {
  t_setup apply_basic
  _plan approved-pause.md
  # Someone paused the keyword by hand after the plan was made.
  local f="$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_googleAds:searchStream.json"
  jq '(.routes[] | select(.match | join(" ") | test("333~555")) | .response) |= .sequence[1]' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  local out rc=0
  out=$("$APPLY" commit "$PLAN_ID" --confirm "$CODE" 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_contains "$out" "drifted"
  assert_eq 0 "$(mutate_count)" "no mutate on drift"
  assert_file_contains "$(_log)" "drifted"
  if [ -f "$(_registry)" ]; then
    assert_eq 0 "$(jq '.reversals | length' "$(_registry)")" "no reversal for a drifted action"
  fi
}

commit_stdin_pipe_cannot_confirm() {
  t_setup apply_basic
  D=$(t_draft approved-negatives.md)
  local out rc=0
  out=$(echo confirm | run_without_tty "$APPLY" "$D" 2>&1) || rc=$?
  assert_ne 0 "$rc"
  assert_contains "$out" "terminal"
  assert_eq 0 "$(mutate_count)" "zero mutate requests"
  # Even with a plan in hand, commit never reads stdin.
  _plan approved-negatives.md
  rc=0
  out=$(printf '%s\n' "$CODE" | "$APPLY" commit "$PLAN_ID" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_eq 0 "$(mutate_count)"
  # requests.log never holds a mutate without validateOnly.
  assert_eq 0 "$(mock_count '(.path | test(":mutate$")) and (.body.validateOnly != true)')"
}

commit_legacy_tty_flow() {
  # The deprecated interactive flow works only with a real terminal and the typed code.
  t_setup apply_basic
  D=$(t_draft approved-negatives.md)
  local out rc=0
  out=$(run_with_tty "wrong-code
" "$APPLY" "$D" 2>&1) || rc=$?
  assert_ne 0 "$rc"
  assert_eq 0 "$(mutate_count)"
}

commit_read_only() {
  t_setup apply_basic
  _plan approved-negatives.md
  local out rc=0
  out=$(GADS_READ_ONLY=1 "$APPLY" commit "$PLAN_ID" --confirm "$CODE" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "GADS_READ_ONLY"
  assert_eq 0 "$(mutate_count)"
}

commit_partial_logged() {
  t_setup apply_basic
  _plan approved-negatives.md
  local f="$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_campaignCriteria:mutate.json"
  jq '(.routes[] | select(.match == ["\"text\":\"careers\""]) | .response) = {http_code: 500, body: {error: {code: 500, status: "INTERNAL", message: "Internal error encountered.", details: [{errors: [{errorCode: {internalError: "INTERNAL_ERROR"}, message: "Internal error encountered."}], requestId: "req-500"}]}}}' \
    "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  local out rc=0
  out=$("$APPLY" commit "$PLAN_ID" --confirm "$CODE" 2>&1) || rc=$?
  assert_exit 4 "$rc"
  assert_eq 2 "$(mutate_count)" "both attempted"
  assert_eq 1 "$(jq '.reversals | length' "$(_registry)")" "registry has only the success"
  assert_eq jobs "$(jq -r '.reversals[0].keyword' "$(_registry)")"
  assert_file_contains "$(_log)" "INTERNAL_ERROR"
  assert_file_contains "$(_log)" "\"jobs\""
  local session
  session=$(ls "$GADS_WORKSPACE/audit-trail/" | grep 'apply-session.md$' | head -1)
  assert_file_contains "$GADS_WORKSPACE/audit-trail/$session" "INTERNAL_ERROR"
  assert_file_contains "$GADS_WORKSPACE/audit-trail/$session" "\"careers\""
}

commit_operator() {
  t_setup apply_basic
  _plan approved-negatives.md
  "$APPLY" commit "$PLAN_ID" --confirm "$CODE" >/dev/null 2>&1 || fail "commit failed"
  assert_file_contains "$(_log)" "test-operator"
  assert_eq test-operator "$(jq -r '.reversals[0].appliedBy' "$(_registry)")"
  if grep -rq 'Matt' "$GADS_WORKSPACE/audit-trail"; then fail "hard-coded operator name in audit trail"; fi
  if grep -q 'Operator:\*\* Matt' "$REPO_ROOT/scripts/apply-layer/lib/audit-write.sh"; then fail "Matt literal in audit-write.sh"; fi
}

registry_lock() {
  t_setup apply_basic
  _plan approved-negatives.md
  mkdir -p "$GADS_WORKSPACE/audit-trail"
  mkdir "$(_registry).lock"
  "$APPLY" commit "$PLAN_ID" --confirm "$CODE" > "$T/commit.out" 2>&1 &
  local pid=$! rc=0
  sleep 2
  kill -0 "$pid" 2>/dev/null || fail "commit did not wait for the registry lock"
  rmdir "$(_registry).lock"
  wait "$pid" || rc=$?
  assert_exit 0 "$rc"
  assert_eq 2 "$(jq '.reversals | length' "$(_registry)")"
  assert_no_file "$(_registry).lock"
  # Writes are atomic: no temp files left next to the registry.
  assert_eq "" "$(ls "$GADS_WORKSPACE/audit-trail" | grep -E 'reversal-registry\.json\.' || true)"
}

run_tests commit_success commit_bad_code commit_expired commit_draft_changed commit_plan_tampered commit_once \
  commit_budget_flag commit_drift_skips commit_stdin_pipe_cannot_confirm commit_legacy_tty_flow commit_read_only \
  commit_partial_logged commit_operator registry_lock
