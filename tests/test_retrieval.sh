#!/usr/bin/env bash
# test_retrieval.sh — read-layer scripts (search-term ladder, negative inventory)
# against mocked searchStream responses. The JSON in
# evals/fixtures/retrieval-regressions/ (flat MCP-style rows) is converted to
# the REST searchStream shape at runtime.
# shellcheck disable=SC2010
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

RR="$REPO_ROOT/evals/fixtures/retrieval-regressions"
SS="POST__customers_1234567890_googleAds:searchStream.json"

# _rest CASE FILE → searchStream envelope with nested camelCase rows (int64 as strings).
_rest() {
  jq -c '
    def camel: split("_") | .[0] + ([.[1:][] | (.[0:1] | ascii_upcase) + .[1:]] | join(""));
    def nest: reduce to_entries[] as $e ({}; setpath($e.key | split(".") | map(camel);
                ($e.value | if type == "number" then tostring else . end)));
    {http_code: 200, body: (if (.results | length) == 0 then [] else [{results: (.results | map(nest)), fieldMask: "x", requestId: "req"}] end)}
  ' "$RR/$1/$2"
}

# _routes CASE 'match1|not1;...' FILE ... → write the searchStream router.
_router() {
  local case="$1"; shift
  local routes="[]" m n f
  while [ $# -gt 0 ]; do
    m="$1"; n="$2"; f="$3"; shift 3
    routes=$(jq -c --arg m "$m" --arg n "$n" --argjson r "$(_rest "$case" "$f")" \
      '. + [{match: ($m | split("&&")), not: (if $n == "" then [] else ($n | split("&&")) end), response: $r}]' <<EOF2
$routes
EOF2
)
  done
  jq -n --argjson routes "$routes" --argjson d "$(_rest "$case" empty.json)" '{routes: $routes, default: $d}' > "$GADS_HTTP_MOCK_DIR/$SS"
}

ACCOUNT_WIDE_NOT="advertising_channel_type = 'SEARCH'&&campaign.resource_name ="

retrieval_low_spend_then_between_success() {
  t_setup
  _router retrieval_low_spend_then_between_success \
    "FROM search_term_view WHERE segments.date DURING LAST_30_DAYS" "$ACCOUNT_WIDE_NOT" step1_last30.json \
    "FROM search_term_view WHERE segments.date BETWEEN" "$ACCOUNT_WIDE_NOT" step1_between.json
  local out
  out=$("$REPO_ROOT/scripts/search-terms-retrieval.sh" 1234567890 2>&1) || fail "script failed: $out"
  assert_contains "$out" 'rows found, but spend is below the $5.00 threshold'
  assert_contains "$out" 'Date range: segments.date BETWEEN'
  assert_contains "$out" "segments.date BETWEEN '2026-09-08' AND '2026-12-07'"
  assert_contains "$out" 'Retrieval mode: classic'
  assert_contains "$out" '"searchTerm":"crm pricing"'
  assert_eq 0 "$(mock_count '.path | test(":mutate")')" "read-only"
  assert_eq "$(mock_count '.path | test("searchStream")')" "$(mock_count '((.body | objects | .query) // "" | test("PARAMETERS omit_unselected_resource_names=true$"))')"
}

retrieval_state_reset() {
  t_setup
  _router retrieval_state_reset \
    "FROM campaign WHERE segments.date DURING LAST_30_DAYS" "" campaigns_last30.json \
    "FROM search_term_view WHERE segments.date BETWEEN" "$ACCOUNT_WIDE_NOT" step1_between.json
  local out
  out=$("$REPO_ROOT/scripts/search-terms-retrieval.sh" 1234567890 2>&1) || fail "script failed: $out"
  assert_contains "$out" 'Retrieval mode: classic'
  assert_contains "$out" 'Campaigns probed: 0 total, 0 Search, 0 PMax, 0 other'
  assert_contains "$out" 'PMax campaigns without rows: none'
  # The PMax probes ran during the first window.
  assert_ne 0 "$(mock_count '((.body | objects | .query) // "" | test("campaign_search_term_view.campaign = '"'"'customers/1234567890/campaigns/777'"'"'"))')"
}

negative_non_negative_shared_sets() {
  t_setup
  _router negative_non_negative_shared_sets \
    "SELECT shared_set.id, shared_set.name FROM shared_set" "" shared_set_min.json \
    "SELECT shared_set.resource_name, shared_set.name, shared_set.type FROM shared_set" "" shared_set_typed.json
  local out
  out=$("$REPO_ROOT/scripts/negative-inventory.sh" 1234567890 2>&1) || fail "script failed: $out"
  assert_contains "$out" 'Verified negative keyword shared sets: 0'
  assert_contains "$out" 'Shared negative lists: 0'
  assert_contains "$out" 'Shared negative-list attachments: 0'
  assert_contains "$out" 'Verification result: No negatives found anywhere'
}

negative_verified_filtering() {
  t_setup
  _router negative_verified_filtering \
    "SELECT shared_set.id, shared_set.name FROM shared_set" "" shared_set_min.json \
    "SELECT shared_set.resource_name, shared_set.name, shared_set.type FROM shared_set" "" shared_set_typed.json \
    "FROM campaign_shared_set WHERE campaign_shared_set.shared_set = 'customers/1234567890/sharedSets/neg-1'" "" campaign_shared_neg.json \
    "FROM shared_criterion WHERE shared_criterion.shared_set = 'customers/1234567890/sharedSets/neg-1'" "" shared_criterion_neg.json
  local out
  out=$("$REPO_ROOT/scripts/negative-inventory.sh" 1234567890 2>&1) || fail "script failed: $out"
  assert_contains "$out" 'Verified negative keyword shared sets: 1'
  assert_contains "$out" 'Shared negative lists: 1'
  assert_contains "$out" 'Shared negative-list attachments: 1'
  assert_contains "$out" 'Shared negative-list keyword members: 1'
  assert_contains "$out" 'Verification result: Negatives are active in the account'
}

negative_inventory_surfaces_errors() {
  # An auth/API error is reported as such, never as "no negatives found" (F14).
  t_setup
  jq -n '{http_code: 401, body: {error: {code: 401, status: "UNAUTHENTICATED", message: "Request had invalid authentication credentials."}}}' \
    > "$GADS_HTTP_MOCK_DIR/$SS"
  local out rc=0
  out=$("$REPO_ROOT/scripts/negative-inventory.sh" 1234567890 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_contains "$out" "UNAUTHENTICATED"
  assert_not_contains "$out" "No negatives found anywhere"
}

retrieval_wrappers_exec_directly() {
  local f
  for f in search-terms-fallback.sh test-search-terms.sh; do
    grep -q 'exec "$(dirname "$0")/search-terms-retrieval.sh"' "$REPO_ROOT/scripts/$f" || fail "$f does not exec search-terms-retrieval.sh"
  done
}

list_customers_rest() {
  t_setup
  printf '%s\n' '{"http_code":200,"body":{"resourceNames":["customers/1234567890","customers/1112223333"]}}' \
    > "$GADS_HTTP_MOCK_DIR/GET__customers:listAccessibleCustomers.json"
  local out
  out=$("$REPO_ROOT/scripts/list-customers.sh" 2>&1) || fail "list-customers failed: $out"
  assert_contains "$out" "1234567890"
  assert_contains "$out" "1112223333"
  printf '%s\n' '{"http_code":403,"body":{"error":{"code":403,"status":"PERMISSION_DENIED","message":"denied","details":[{"errors":[{"errorCode":{"authorizationError":"CLOUD_PROJECT_NOT_APPROVED_FOR_PRODUCTION"},"message":"x"}]}]}}}' \
    > "$GADS_HTTP_MOCK_DIR/GET__customers:listAccessibleCustomers.json"
  local rc=0
  out=$("$REPO_ROOT/scripts/list-customers.sh" 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_contains "$out" "Explorer Access"
}

doctor_mocked() {
  t_setup
  chmod 600 "$GOOGLE_APPLICATION_CREDENTIALS"
  printf '%s\n' '{"http_code":200,"body":{"resourceNames":["customers/1234567890"]}}' > "$GADS_HTTP_MOCK_DIR/GET__customers:listAccessibleCustomers.json"
  jq -n '{http_code: 200, body: [{results: [{campaign: {id: "111", name: "Brand Search", status: "ENABLED"}}]}]}' > "$GADS_HTTP_MOCK_DIR/$SS"
  local out rc=0
  out=$(GOOGLE_ADS_DEVELOPER_TOKEN="DEVTOKEN-DO-NOT-LEAK" "$REPO_ROOT/scripts/gads-doctor.sh" --customer 123-456-7890 2>&1) || rc=$?
  assert_exit 0 "$rc"
  assert_contains "$out" "listAccessibleCustomers: 1 account(s): 1234567890"
  assert_contains "$out" "campaign query for 1234567890: 1 campaign(s)"
  assert_contains "$out" "set (ignored by Google; safe to remove)"
  assert_not_contains "$out" "DO-NOT-LEAK"
  assert_contains "$out" "skipped 'claude mcp list'"
  # The old name still works.
  out=$("$REPO_ROOT/scripts/test-mcp.sh" 2>&1) || fail "test-mcp.sh wrapper failed: $out"
  # Offline without mocks: network checks are skipped, not failed.
  out=$(env -u GADS_HTTP_MOCK_DIR GADS_OFFLINE=1 "$REPO_ROOT/scripts/gads-doctor.sh" 2>&1) || fail "offline doctor failed: $out"
  assert_contains "$out" "skipped: offline"
}

api_version_check() {
  t_setup
  local out rc=0
  out=$("$REPO_ROOT/scripts/check-api-version.sh" 2>&1) || rc=$?
  assert_exit 0 "$rc"
  assert_contains "$out" "OK: Google Ads API v26 sunsets 2027-11"
  rc=0; out=$(GADS_NOW=2027-09-01T00:00:00Z "$REPO_ROOT/scripts/check-api-version.sh" 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_contains "$out" "61 days"
  rc=0; out=$(GADS_API_VERSION=v99 "$REPO_ROOT/scripts/check-api-version.sh" --warn-only 2>&1) || rc=$?
  assert_exit 0 "$rc"
  assert_contains "$out" "not in data/api-versions.json"
}

kit_home() {
  local out
  out=$("$REPO_ROOT/scripts/gads-home.sh")
  assert_eq "$REPO_ROOT" "$out"
  out=$(GADS_HOME="$REPO_ROOT/data/.." "$REPO_ROOT/scripts/gads-home.sh")
  assert_eq "$REPO_ROOT" "$out"
}

run_tests retrieval_low_spend_then_between_success retrieval_state_reset negative_non_negative_shared_sets \
  negative_verified_filtering negative_inventory_surfaces_errors retrieval_wrappers_exec_directly list_customers_rest \
  doctor_mocked api_version_check kit_home
