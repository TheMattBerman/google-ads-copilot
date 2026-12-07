#!/usr/bin/env bash
# test_smoke_guard.sh — gads-smoke-test.sh refuses unsafe runs and always restores.
# shellcheck disable=SC2010  # ls | grep on known, generated file names
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

SMOKE="$REPO_ROOT/scripts/apply-layer/gads-smoke-test.sh"
SS="POST__customers_1234567890_googleAds:searchStream.json"

_smoke_fixture() {
  # _smoke_fixture BUDGET_READ_RESPONSE NEG_READ_RESPONSE
  jq -n --argjson b "$1" --argjson n "$2" '{routes: [
    {match: ["FROM campaign WHERE campaign.id = 111"], response: {http_code: 200, body: [{results: [{
      campaign: {resourceName: "customers/1234567890/campaigns/111", id: "111", name: "Brand Search"},
      campaignBudget: {resourceName: "customers/1234567890/campaignBudgets/9001", amountMicros: "50000000", explicitlyShared: false}}]}]}},
    {match: ["FROM campaign_budget WHERE"], response: $b},
    {match: ["FROM campaign_criterion WHERE"], response: $n}
  ]}' > "$GADS_HTTP_MOCK_DIR/$SS"
  printf '%s\n' '{"http_code":200,"body":{"results":[{"resourceName":"customers/1234567890/campaignBudgets/9001"}]}}' \
    > "$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_campaignBudgets:mutate.json"
  printf '%s\n' '{"http_code":200,"body":{"results":[{"resourceName":"customers/1234567890/campaignCriteria/111~777001"}]}}' \
    > "$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_campaignCriteria:mutate.json"
}
_budget() { jq -n -c --argjson m "$1" '{http_code: 200, body: [{results: [{campaignBudget: {resourceName: "customers/1234567890/campaignBudgets/9001", amountMicros: ($m | tostring), explicitlyShared: false}}]}]}'; }
_neg_exists() { jq -n -c '{http_code: 200, body: [{results: [{campaignCriterion: {resourceName: "customers/1234567890/campaignCriteria/111~777001", status: "ENABLED"}}]}]}'; }
_none() { jq -n -c '{http_code: 200, body: [{results: []}]}'; }

smoke_refuses_without_live() {
  t_setup
  local out rc=0
  out=$(run_with_tty "1234567890
" "$SMOKE" negative --customer 1234567890 --campaign-id 111 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "--live"
  assert_eq 0 "$(mock_count 'true')"
}

smoke_refuses_without_tty() {
  t_setup
  local out rc=0
  out=$(echo 1234567890 | run_without_tty "$SMOKE" --live negative --customer 1234567890 --campaign-id 111 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "terminal"
  assert_eq 0 "$(mock_count 'true')"
}

smoke_refuses_read_only() {
  t_setup
  local out rc=0
  out=$(GADS_READ_ONLY=1 run_with_tty "1234567890
" "$SMOKE" --live negative --customer 1234567890 --campaign-id 111 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "GADS_READ_ONLY"
  assert_eq 0 "$(mock_count 'true')"
}

smoke_requires_explicit_targets() {
  t_setup
  local rc=0
  run_with_tty "1234567890
" "$SMOKE" --live budget --customer 1234567890 >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
  assert_eq 0 "$(mock_count 'true')"
}

smoke_wrong_confirmation_cancels() {
  t_setup
  _smoke_fixture "$(_budget 50000000)" "$(_neg_exists)"
  local out rc=0
  out=$(run_with_tty "9999999999
" "$SMOKE" --live negative --customer 1234567890 --campaign-id 111 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_eq 0 "$(mock_count '.path | test(":mutate$")')"
}

smoke_negative_cycle() {
  t_setup
  local seq
  seq=$(jq -n -c --argjson e "$(_neg_exists)" --argjson g "$(_none)" '{sequence: [$e, $g]}')
  _smoke_fixture "$(_budget 50000000)" "$seq"
  local out rc=0
  out=$(run_with_tty "123-456-7890
" "$SMOKE" --live negative --customer 1234567890 --campaign-id 111 2>&1) || rc=$?
  assert_exit 0 "$rc"
  assert_contains "$out" "passed"
  assert_eq 1 "$(mock_count '((.body | objects | .operations[0].create.keyword.text) // "") == "_gads_copilot_smoke_test"')"
  assert_eq 1 "$(mock_count '((.body | objects | .operations[0].remove) // "") == "customers/1234567890/campaignCriteria/111~777001"')" "test negative removed"
  assert_file_contains "$GADS_WORKSPACE/audit-trail/_log.md" "Smoke Test"
  assert_file_contains "$GADS_WORKSPACE/audit-trail/_log.md" "restored + verified"
}

smoke_restore_on_failure() {
  t_setup
  # Verify after lowering returns the ORIGINAL amount (simulated failure).
  _smoke_fixture "$(_budget 50000000)" "$(_none)"
  local out rc=0
  out=$(run_with_tty "1234567890
" "$SMOKE" --live budget --customer 1234567890 --campaign-id 111 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_eq "49000000,50000000" "$(jq -s -r '[.[] | select(.path | test("campaignBudgets:mutate")) | .body.operations[0].update.amountMicros] | join(",")' "$GADS_HTTP_MOCK_DIR/requests.log")" \
    "lowered by min(5%, 1 unit) then restored"
  assert_file_contains "$GADS_WORKSPACE/audit-trail/_log.md" "RESTORE budget"
  assert_file_contains "$GADS_WORKSPACE/audit-trail/_log.md" "failed"
}

smoke_gaql_escaped() {
  t_setup
  local rc=0
  run_with_tty "1234567890
" "$SMOKE" --live negative --customer 1234567890 --campaign-id "111 OR 1=1" >/dev/null 2>&1 || rc=$?
  assert_exit 2 "$rc"
  assert_eq 0 "$(mock_count 'true')"
  bash -c 'source "$1/scripts/lib/env.sh"; gads_gaql_escape "O'"'"'Brien \\ Co"' _ "$REPO_ROOT" > "$T/esc"
  assert_eq "O\\'Brien \\\\ Co" "$(cat "$T/esc")"
}

run_tests smoke_refuses_without_live smoke_refuses_without_tty smoke_refuses_read_only smoke_requires_explicit_targets \
  smoke_wrong_confirmation_cancels smoke_negative_cycle smoke_restore_on_failure smoke_gaql_escaped
