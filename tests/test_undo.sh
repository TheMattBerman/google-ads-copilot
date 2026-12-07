#!/usr/bin/env bash
# test_undo.sh — gads-undo.sh plan/commit: drift, order, verify, logging.
# shellcheck disable=SC2010  # ls | grep on known, generated file names
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

SS="POST__customers_1234567890_googleAds:searchStream.json"
_registry() { printf '%s/audit-trail/reversal-registry.json' "$GADS_WORKSPACE"; }

# _route_first MATCH RESPONSE_JSON — prepend a searchStream route.
_route_first() {
  local f="$GADS_HTTP_MOCK_DIR/$SS"
  jq --arg m "$1" --argjson r "$2" '.routes = [{match: [$m], response: $r}] + .routes' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}
_budget_rows() { jq -n -c --argjson m "$1" '{http_code: 200, body: [{results: [{campaignBudget: {resourceName: "customers/1234567890/campaignBudgets/9001", amountMicros: ($m | tostring), explicitlyShared: false}}]}]}'; }
_neg_rows() { jq -n -c '{http_code: 200, body: [{results: [{campaignCriterion: {resourceName: "customers/1234567890/campaignCriteria/111~9101", status: "ENABLED"}}]}]}'; }
_empty_rows() { jq -n -c '{http_code: 200, body: [{results: []}]}'; }

_budget_rec() {
  # _budget_rec ID APPLIED_AT BEFORE AFTER
  jq -n -c --arg id "$1" --arg at "$2" --argjson b "$3" --argjson a "$4" '{
    id: $id, action: "SET_CAMPAIGN_DAILY_BUDGET", manifestType: "SET_CAMPAIGN_DAILY_BUDGET", keyword: "-",
    campaignName: "Brand Search", campaignId: "111", accountId: "1234567890", appliedAt: $at, appliedBy: "t",
    draftSource: "budget.md", planId: "plan-x", reversalAction: "RESTORE_CAMPAIGN_DAILY_BUDGET",
    resourceName: "customers/1234567890/campaignBudgets/9001", budgetResourceName: "customers/1234567890/campaignBudgets/9001",
    beforeMicros: $b, afterMicros: $a, beforeState: {amount_micros: $b}, afterState: {amount_micros: $a}, status: "active"}'
}
_neg_rec() {
  jq -n -c '{id: "rev-20261206-aaaaaa", action: "ADD_NEGATIVE", manifestType: "ADD_NEGATIVE_CAMPAIGN", keyword: "jobs",
    matchType: "PHRASE", scope: "CAMPAIGN", campaignName: "Brand Search", campaignId: "111", accountId: "1234567890",
    appliedAt: "2026-12-06T10:00:00Z", appliedBy: "t", draftSource: "neg.md", planId: "plan-n",
    reversalAction: "REMOVE_NEGATIVE_CAMPAIGN", resourceName: "customers/1234567890/campaignCriteria/111~9101",
    reversalResourceName: "customers/1234567890/campaignCriteria/111~9101", status: "active"}'
}
_seed() {
  mkdir -p "$GADS_WORKSPACE/audit-trail"
  jq -n --argjson r "$1" '{version: 2, reversals: $r}' > "$(_registry)"
}
_undo_plan() {
  UNDO_OUT=$("$UNDO" plan "$@" 2>&1) || UNDO_RC=$?
  UNDO_ID=$(plan_id_from "$UNDO_OUT"); UNDO_CODE=$(code_from "$UNDO_OUT")
}

undo_logged() {
  t_setup apply_basic
  _seed "[$(_neg_rec)]"
  _route_first "campaign_criterion.resource_name = 'customers/1234567890/campaignCriteria/111~9101'" \
    "$(jq -n -c --argjson e "$(_neg_rows)" --argjson g "$(_empty_rows)" '{sequence: [$e, $e, $g]}')"
  UNDO_RC=0; _undo_plan rev-20261206-aaaaaa
  assert_exit 0 "$UNDO_RC"
  assert_eq 1 "$(mock_count '(.path | test("campaignCriteria:mutate")) and .body.validateOnly == true')" "undo plan uses validateOnly"
  assert_eq 0 "$(mutate_count)"
  local out rc=0
  out=$("$UNDO" commit "$UNDO_ID" --confirm "$UNDO_CODE" 2>&1) || rc=$?
  assert_exit 0 "$rc"
  assert_eq 1 "$(mutate_count)"
  assert_eq undone "$(jq -r '.reversals[0].status' "$(_registry)")"
  assert_eq "$UNDO_ID" "$(jq -r '.reversals[0].undoPlanId' "$(_registry)")"
  assert_eq "2026-12-07T12:00:00Z" "$(jq -r '.reversals[0].undoneAt' "$(_registry)")"
  assert_file_contains "$GADS_WORKSPACE/audit-trail/_log.md" "Undo Session"
  assert_file_contains "$GADS_WORKSPACE/audit-trail/_log.md" "rev-20261206-aaaaaa"
  ls "$GADS_WORKSPACE/audit-trail/" | grep -q 'undo-session.md$' || fail "no undo session file"
  # Undo again: record is no longer active.
  UNDO_RC=0; _undo_plan rev-20261206-aaaaaa
  assert_ne 0 "$UNDO_RC"
}

undo_unverified_stays_active() {
  t_setup apply_basic
  _seed "[$(_neg_rec)]"
  # The negative still exists after the remove call → verify fails.
  _route_first "campaign_criterion.resource_name = 'customers/1234567890/campaignCriteria/111~9101'" "$(_neg_rows)"
  UNDO_RC=0; _undo_plan rev-20261206-aaaaaa
  local out rc=0
  out=$("$UNDO" commit "$UNDO_ID" --confirm "$UNDO_CODE" 2>&1) || rc=$?
  assert_ne 0 "$rc"
  assert_contains "$out" "undo_unverified"
  assert_eq active "$(jq -r '.reversals[0].status' "$(_registry)")"
  assert_eq null "$(jq -r '.reversals[0].undoneAt' "$(_registry)")"
  assert_file_contains "$GADS_WORKSPACE/audit-trail/_log.md" "undo_unverified"
}

undo_drift_excluded() {
  t_setup apply_basic
  _seed "[$(_budget_rec rev-20261205-bbbbbb 2026-12-05T10:00:00Z 50000000 55000000)]"
  _route_first "campaign_budget.resource_name = 'customers/1234567890/campaignBudgets/9001'" "$(_budget_rows 52000000)"
  UNDO_RC=0; _undo_plan rev-20261205-bbbbbb
  assert_ne 0 "$UNDO_RC"
  assert_contains "$UNDO_OUT" "drifted"
  assert_contains "$UNDO_OUT" "52000000"
  assert_eq 0 "$(mock_count '.path | test(":mutate$")')" "no validateOnly/mutate for drifted"
  # --include-drifted shows both values and plans from the live value.
  UNDO_RC=0; _undo_plan rev-20261205-bbbbbb --include-drifted
  assert_exit 0 "$UNDO_RC"
  local pf="$GADS_WORKSPACE/audit-trail/plans/${UNDO_ID}.json"
  assert_eq 52000000 "$(jq -r '.actions[0].drift.live.amount_micros' "$pf")"
  assert_eq 55000000 "$(jq -r '.actions[0].drift.expected.amount_micros' "$pf")"
  assert_eq 52000000 "$(jq -r '.actions[0].pre_state.amount_micros' "$pf")"
}

undo_reverse_order() {
  t_setup apply_basic
  _seed "[$(_budget_rec rev-20261201-aaaaaa 2026-12-01T10:00:00Z 50000000 55000000), $(_budget_rec rev-20261203-bbbbbb 2026-12-03T10:00:00Z 55000000 60000000)]"
  local seq
  seq=$(jq -n -c --argjson a "$(_budget_rows 60000000)" --argjson b "$(_budget_rows 55000000)" --argjson c "$(_budget_rows 50000000)" \
    '{sequence: [$a, $a, $b, $b, $c]}')
  _route_first "campaign_budget.resource_name = 'customers/1234567890/campaignBudgets/9001'" "$seq"
  printf '%s\n' '{"http_code":200,"body":{"results":[{"resourceName":"customers/1234567890/campaignBudgets/9001"}]}}' \
    > "$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_campaignBudgets:mutate.json"
  UNDO_RC=0; _undo_plan rev-20261201-aaaaaa rev-20261203-bbbbbb
  assert_exit 0 "$UNDO_RC"
  local pf="$GADS_WORKSPACE/audit-trail/plans/${UNDO_ID}.json"
  assert_eq "rev-20261203-bbbbbb,rev-20261201-aaaaaa" "$(jq -r '[.actions[].rev_id] | join(",")' "$pf")" "newest first"
  local out rc=0
  out=$("$UNDO" commit "$UNDO_ID" --confirm "$UNDO_CODE" 2>&1) || rc=$?
  assert_exit 0 "$rc"
  assert_eq "55000000,50000000" "$(jq -s -r '[.[] | select((.path | test(":mutate$")) and (.body.validateOnly != true)) | .body.operations[0].update.amountMicros] | join(",")' "$GADS_HTTP_MOCK_DIR/requests.log")" "ends at the original value"
  assert_eq "undone,undone" "$(jq -r '[.reversals[].status] | join(",")' "$(_registry)")"
}

undo_never_enables_preexisting_pause() {
  # Pausing an already-paused keyword is a noop: no mutate and no reversal record,
  # so there is nothing an undo could "re-enable".
  t_setup apply_basic
  local d out pid code rc=0
  d=$(t_draft approved-pause-noop.md)
  out=$("$APPLY" plan "$d" 2>&1) || fail "plan failed: $out"
  pid=$(plan_id_from "$out"); code=$(code_from "$out")
  "$APPLY" commit "$pid" --confirm "$code" >/dev/null 2>&1 || true
  assert_eq 0 "$(jq '[.reversals[] | select(.action == "PAUSE_KEYWORD")] | length' "$(_registry)")"
  assert_eq 0 "$(mock_count '(.path | test("adGroupCriteria:mutate"))')"
  UNDO_RC=0; _undo_plan --plan "$pid"
  assert_not_contains "$UNDO_OUT" "ENABLE_KEYWORD"
}

undo_commit_guards() {
  t_setup apply_basic
  _seed "[$(_neg_rec)]"
  _route_first "campaign_criterion.resource_name = 'customers/1234567890/campaignCriteria/111~9101'" "$(_neg_rows)"
  UNDO_RC=0; _undo_plan rev-20261206-aaaaaa
  local rc=0
  "$UNDO" commit "$UNDO_ID" --confirm 00000000 >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
  rc=0; GADS_READ_ONLY=1 "$UNDO" commit "$UNDO_ID" --confirm "$UNDO_CODE" >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
  rc=0; GADS_NOW=2026-12-07T12:20:00Z "$UNDO" commit "$UNDO_ID" --confirm "$UNDO_CODE" >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
  rc=0; echo "$UNDO_CODE" | run_without_tty "$UNDO" rev-20261206-aaaaaa >/dev/null 2>&1 || rc=$?
  assert_ne 0 "$rc"
  assert_eq 0 "$(mutate_count)"
}

undo_list_read_only() {
  t_setup apply_basic
  _seed "[$(_neg_rec)]"
  local out
  out=$("$UNDO" --list 2>&1) || fail "list failed"
  assert_contains "$out" "rev-20261206-aaaaaa"
  assert_eq 0 "$(mock_count 'true')"
  out=$(GADS_WORKSPACE="$T/none" "$UNDO" --list 2>&1) || fail "list without workspace must exit 0"
}

run_tests undo_logged undo_unverified_stays_active undo_drift_excluded undo_reverse_order \
  undo_never_enables_preexisting_pause undo_commit_guards undo_list_read_only
