#!/usr/bin/env bash
# test_apply_plan.sh — gads-apply.sh plan: approval, account match, pre-state,
# guardrails, validateOnly, determinism. All HTTP is mocked.
# shellcheck disable=SC2010  # ls | grep on known, generated file names
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

_plan_file() { printf '%s/audit-trail/plans/%s.json' "$GADS_WORKSPACE" "$1"; }
_plans_count() { ls "$GADS_WORKSPACE/audit-trail/plans" 2>/dev/null | grep -c '\.json$' || true; }

plan_requires_approval() {
  t_setup apply_basic
  local d out rc=0
  d=$(t_draft unapproved-negatives.md)
  out=$("$APPLY" plan "$d" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "not approved"
  assert_contains "$out" "approved_by"
  assert_eq 0 "$(_plans_count)" "no plan written"
  assert_eq 0 "$(mock_count 'true')" "no API calls"
  # A placeholder approval is not an approval.
  sed -e 's/"approved_by": ""/"approved_by": "<name of the human who approved>"/' -e 's/"approved_at": ""/"approved_at": "<ISO 8601>"/' "$d" > "$d.tmp" && mv "$d.tmp" "$d"
  rc=0; "$APPLY" plan "$d" >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
}

plan_account_match() {
  t_setup apply_basic
  local d out rc=0
  d=$(t_draft approved-negatives.md)
  sed 's/Customer ID: 123-456-7890/Customer ID: 111-222-3333/' "$GADS_WORKSPACE/account.md" > "$T/a" && mv "$T/a" "$GADS_WORKSPACE/account.md"
  out=$("$APPLY" plan "$d" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "Account mismatch"
  assert_eq 0 "$(_plans_count)"
  # Missing Customer ID also fails closed.
  rm -f "$GADS_WORKSPACE/account.md"
  rc=0; "$APPLY" plan "$d" >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
  # Explicit override is recorded in the plan.
  out=$("$APPLY" plan "$d" --account-mismatch-ok 2>&1) || fail "override failed: $out"
  assert_eq true "$(jq -r '.flags.account_mismatch_ok' "$(_plan_file "$(plan_id_from "$out")")")"
}

plan_noop_already_paused() {
  t_setup apply_basic
  local d out pf
  d=$(t_draft approved-pause-noop.md)
  out=$("$APPLY" plan "$d" 2>&1) || fail "plan failed: $out"
  pf=$(_plan_file "$(plan_id_from "$out")")
  assert_eq noop "$(jq -r '.actions[] | select(.id == "k1") | .status' "$pf")"
  assert_eq already_paused "$(jq -r '.actions[] | select(.id == "k1") | .code' "$pf")"
  assert_eq 0 "$(mock_count '(.path | test("adGroupCriteria:mutate"))')" "no mutate (not even validateOnly) for the noop pause"
  assert_eq 0 "$(mutate_count)" "plan never mutates"
}

plan_noop_existing_negative() {
  t_setup apply_basic
  local d out pf
  d=$(t_draft approved-existing-negative.md)
  out=$("$APPLY" plan "$d" 2>&1) || fail "plan failed: $out"
  pf=$(_plan_file "$(plan_id_from "$out")")
  assert_eq noop "$(jq -r '.actions[0].status' "$pf")"
  assert_eq already_exists "$(jq -r '.actions[0].code' "$pf")"
  assert_eq valid "$(jq -r '.actions[1].status' "$pf")"
  assert_eq 1 "$(mock_count '(.path | test(":mutate$")) and .body.validateOnly == true')" "validateOnly only for the valid action"
}

plan_lookup_error_aborts() {
  t_setup apply_basic
  local d out rc=0
  d=$(t_draft approved-lookup-error.md)
  out=$("$APPLY" plan "$d" 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_contains "$out" "http_code=500"
  assert_not_contains "$out" "not found"
  assert_eq 0 "$(_plans_count)" "no plan file"
}

plan_ambiguous_match() {
  t_setup apply_basic
  local d out pf
  d=$(t_draft approved-ambiguous.md)
  out=$("$APPLY" plan "$d" 2>&1) || fail "plan failed: $out"
  pf=$(_plan_file "$(plan_id_from "$out")")
  assert_eq invalid "$(jq -r '.actions[0].status' "$pf")"
  assert_eq ambiguous "$(jq -r '.actions[0].code' "$pf")"
  assert_contains "$(jq -r '.actions[0].reason' "$pf")" "2 matches"
  assert_eq valid "$(jq -r '.actions[1].status' "$pf")"
}

plan_validate_only_sent() {
  t_setup apply_basic
  local d out
  d=$(t_draft approved-negatives.md)
  out=$("$APPLY" plan "$d" 2>&1) || fail "plan failed: $out"
  assert_eq 2 "$(mock_count '(.path | test(":mutate$")) and .body.validateOnly == true')"
  assert_eq 0 "$(mutate_count)"
  assert_contains "$out" "CONFIRM CODE: "
  assert_contains "$out" "gads-apply.sh commit $(plan_id_from "$out") --confirm $(code_from "$out")"
  local pf
  pf=$(_plan_file "$(plan_id_from "$out")")
  assert_eq "2026-12-07T12:15:00Z" "$(jq -r .expires_at "$pf")"
  assert_eq "$(jq -r .checksum "$pf" | cut -c1-8)" "$(code_from "$out")"
  assert_eq true "$(jq -r '[.actions[].validate_only.ok] | all' "$pf")"
}

plan_validate_only_rejection_invalid() {
  t_setup apply_basic
  local d out pf
  d=$(t_draft approved-negatives.md)
  jq -n '{http_code: 400, body: {error: {code: 400, status: "INVALID_ARGUMENT", message: "Request contains an invalid argument.",
    details: [{errors: [{errorCode: {criterionError: "KEYWORD_HAS_INVALID_CHARS"}, message: "bad"}], requestId: "r1"}]}}}' \
    > "$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_campaignCriteria:mutate.json"
  local rc=0
  out=$("$APPLY" plan "$d" 2>&1) || rc=$?
  assert_exit 1 "$rc"
  pf=$(_plan_file "$(plan_id_from "$out")")
  assert_eq validate_only_failed "$(jq -r '.actions[0].code' "$pf")"
  assert_contains "$(jq -r '.actions[0].reason' "$pf")" "KEYWORD_HAS_INVALID_CHARS"
}

plan_deterministic() {
  local a b
  a=$(t_setup apply_basic; d=$(t_draft approved-negatives.md); out=$("$APPLY" plan "$d" 2>&1); id=$(plan_id_from "$out")
      sed "s#$T#<T>#g" "$GADS_WORKSPACE/audit-trail/plans/$id.json"; printf '%s\n' "$out" | sed "s#$T#<T>#g")
  b=$(t_setup apply_basic; d=$(t_draft approved-negatives.md); out=$("$APPLY" plan "$d" 2>&1); id=$(plan_id_from "$out")
      sed "s#$T#<T>#g" "$GADS_WORKSPACE/audit-trail/plans/$id.json"; printf '%s\n' "$out" | sed "s#$T#<T>#g")
  assert_contains "$a" '"checksum"'
  assert_eq "$a" "$b" "plan file + output identical across runs"
}

plan_tracking_placeholder_fails_closed() {
  t_setup apply_basic
  local d rc=0 out
  d=$(t_draft approved-budget.md)
  sed 's/Tracking confidence: High/Tracking confidence: [High | Medium | Low | Broken]/' "$GADS_WORKSPACE/account.md" > "$T/a" && mv "$T/a" "$GADS_WORKSPACE/account.md"
  out=$("$APPLY" plan "$d" 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_contains "$out" "BLOCKED (gate: tracking_confidence)"
}

plan_budget_gates_read_workspace() {
  # The gates read $GADS_WORKSPACE, not the kit directory (F9c).
  t_setup apply_basic
  local d rc=0 out
  d=$(t_draft approved-budget.md)
  rm -f "$GADS_WORKSPACE/drafts/_index.md"
  out=$("$APPLY" plan "$d" 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_contains "$out" "BLOCKED (gate: pending_tracking_drafts)"
  cp "$FIXTURES/workspace/drafts/_index.md" "$GADS_WORKSPACE/drafts/_index.md"
  out=$("$APPLY" plan "$d" 2>&1) || fail "budget plan failed: $out"
  assert_contains "$out" "Budget: current 110000000 -> proposed 110000000 micros (net 0)"
}

plan_cooldown_scoped() {
  t_setup apply_basic
  local d out pf
  d=$(t_draft approved-budget.md)
  mkdir -p "$GADS_WORKSPACE/audit-trail"
  # Same campaign NAME in another account, and a renamed campaign (same id) here.
  jq -n '{version: 2, reversals: [
    {id: "rev-20261205-aaaaaa", action: "SET_CAMPAIGN_DAILY_BUDGET", accountId: "0000000000", campaignId: "111",
     campaignName: "Brand Search", appliedAt: "2026-12-05T12:00:00Z", status: "active"},
    {id: "rev-20261205-bbbbbb", action: "SET_CAMPAIGN_DAILY_BUDGET", accountId: "1234567890", campaignId: "222",
     campaignName: "Generic (old name)", appliedAt: "2026-12-05T12:00:00Z", status: "undone", undoneAt: "2026-12-05T13:00:00Z"}]}' \
    > "$GADS_WORKSPACE/audit-trail/reversal-registry.json"
  local rc=0
  out=$("$APPLY" plan "$d" 2>&1) || rc=$?
  assert_exit 1 "$rc"
  pf=$(_plan_file "$(plan_id_from "$out")")
  assert_eq valid_or_blocked "$(jq -r '.actions[] | select(.id == "b1") | if .code == "budget_set_blocked" then "valid_or_blocked" else .code end' "$pf")" "other account's change ignored"
  assert_eq cooldown "$(jq -r '.actions[] | select(.id == "b2") | .code' "$pf")" "renamed campaign (same id) still in cooldown, undone changes count"
  # --override-cooldown is explicit and recorded.
  out=$("$APPLY" plan "$d" --override-cooldown 2>&1) || fail "override failed: $out"
  pf=$(_plan_file "$(plan_id_from "$out")")
  assert_eq true "$(jq -r '.flags.override_cooldown' "$pf")"
  assert_eq true "$(jq -r '.actions[] | select(.id == "b2") | .cooldown_overridden' "$pf")"
}

plan_force_removed() {
  t_setup apply_basic
  local d out rc=0
  d=$(t_draft approved-budget.md)
  out=$("$APPLY" plan "$d" --force 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "--override-cooldown"
}

plan_requires_workspace() {
  t_setup apply_basic
  local d out rc=0
  d=$(t_draft approved-negatives.md)
  cp "$d" "$T/draft.md"
  out=$(GADS_WORKSPACE="$T/missing" "$APPLY" plan "$T/draft.md" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_no_file "$T/missing"
}

# ── Budget guardrail cases from evals/apply_cases.json through the real plan ──
_budget_case() {
  local id="$1" c actual expected
  c=$(jq -c --arg id "$id" '.[] | select(.id == $id)' "$REPO_ROOT/evals/apply_cases.json")
  [ -n "$c" ] || { fail "no case $id"; return; }
  actual=$(printf '%s' "$c" | jq -c .input | bash "$TESTS_DIR/lib/budget_case.sh")
  expected=$(printf '%s' "$c" | jq -c .expected)
  assert_eq "true" "$(jq -n --argjson a "$actual" --argjson e "$expected" '$e | to_entries | all(. as $kv | $a[$kv.key] == $kv.value)')" \
    "case $id: expected $expected got $actual"
}
plan_budget_tracking_gate() { _budget_case tracking-low-blocks-budget-write; }
plan_budget_pending_tracking_draft() { _budget_case pending-tracking-draft-blocks-budget-write; }
plan_budget_max_pct_cap() { _budget_case max-pct-change-blocks-large-move; }
plan_budget_noop_delta() { _budget_case tiny-change-is-noop-delta; }
plan_budget_cooldown() { _budget_case cooldown-blocks-repeat-budget-change; }
plan_budget_neutrality() { _budget_case budget-neutral-unless-explicitly-allowed; }
plan_budget_net_increase_cap() { _budget_case net-increase-capped-at-10-pct; }
plan_budget_neutral_passes() { _budget_case budget-neutral-reallocation-passes; }
plan_budget_cooldown_override() { _budget_case cooldown-override-is-explicit; }

plan_templates_refused_until_approved() {
  t_setup apply_basic
  local tpl d rc
  for tpl in negative-draft.md pause-draft.md budget-draft.md; do
    d="$GADS_WORKSPACE/drafts/tpl-$tpl"
    sed -e 's/\[10-digit CID\]/123-456-7890/' -e 's/"proposed_daily_budget_micros": 0/"proposed_daily_budget_micros": 1000000/' "$REPO_ROOT/drafts/templates/$tpl" > "$d"
    rc=0; "$APPLY" plan "$d" >"$T/out" 2>&1 || rc=$?
    assert_exit 2 "$rc"
    assert_file_contains "$T/out" "not approved"
  done
  assert_eq 0 "$(_plans_count)" "no plan written"
  assert_eq 0 "$(mock_count 'true')" "no API calls"
}

run_tests plan_requires_approval plan_account_match plan_noop_already_paused plan_noop_existing_negative \
  plan_lookup_error_aborts plan_ambiguous_match plan_validate_only_sent plan_validate_only_rejection_invalid \
  plan_deterministic plan_tracking_placeholder_fails_closed plan_budget_gates_read_workspace plan_cooldown_scoped \
  plan_force_removed plan_requires_workspace \
  plan_budget_tracking_gate plan_budget_pending_tracking_draft plan_budget_max_pct_cap plan_budget_noop_delta \
  plan_budget_cooldown plan_budget_neutrality plan_budget_net_increase_cap plan_budget_neutral_passes plan_budget_cooldown_override \
  plan_templates_refused_until_approved
