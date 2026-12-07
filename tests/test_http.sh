#!/usr/bin/env bash
# test_http.sh — scripts/lib/http.sh: envelopes, error summaries, mock + offline guard, secrets.
# shellcheck disable=SC2010  # ls | grep on known, generated file names
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

_load_http() {
  # shellcheck source=../scripts/lib/http.sh
  source "$REPO_ROOT/scripts/lib/http.sh"
}

_err_fixture() {
  # _err_fixture FILE HTTP_CODE STATUS ERROR_KEY ERROR_VALUE MESSAGE
  jq -n --argjson c "$2" --arg s "$3" --arg k "$4" --arg v "$5" --arg m "$6" '{http_code: $c, body: {error: {
    code: $c, message: "Request contains an invalid argument.", status: $s,
    details: [{"@type": "type.googleapis.com/google.ads.googleads.v26.errors.GoogleAdsFailure",
               errors: [{errorCode: {($k): $v}, message: $m}], requestId: "req-abc123"}]}}}' > "$1"
}

http_error_body_preserved() {
  t_setup
  _load_http
  _err_fixture "$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_campaignCriteria:mutate.json" 400 INVALID_ARGUMENT \
    criterionError KEYWORD_TEXT_TOO_LONG "Keyword text is too long."
  local env rc=0
  env=$(gads_http_json POST customers/1234567890/campaignCriteria:mutate '{"operations":[]}') || rc=$?
  assert_exit 1 "$rc"
  assert_eq 400 "$(printf '%s' "$env" | jq -r .http_code)"
  assert_eq "Keyword text is too long." "$(printf '%s' "$env" | jq -r '.body.error.details[0].errors[0].message')"
  local s
  s=$(gads_error_summary "$env")
  assert_contains "$s" "criterionError=KEYWORD_TEXT_TOO_LONG"
  assert_contains "$s" "Keyword text is too long."
  assert_contains "$s" "requestId=req-abc123"
  assert_contains "$s" "status=INVALID_ARGUMENT"
  # gads_mutate surfaces the real error (F2), not an empty string.
  # shellcheck source=../scripts/apply-layer/lib/api-mutate.sh
  source "$REPO_ROOT/scripts/apply-layer/lib/api-mutate.sh"
  local r
  r=$(gads_mutate 1234567890 '{"endpoint":"campaignCriteria:mutate","operation":{"create":{}}}' 0)
  assert_eq false "$(printf '%s' "$r" | jq -r .success)"
  assert_contains "$(printf '%s' "$r" | jq -r .error)" "KEYWORD_TEXT_TOO_LONG"
  assert_eq req-abc123 "$(printf '%s' "$r" | jq -r .request_id)"
}

http_duplicate_detected() {
  t_setup
  _load_http
  _err_fixture "$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_campaignCriteria:mutate.json" 400 INVALID_ARGUMENT \
    mutateError RESOURCE_ALREADY_EXISTS "Resource already exists."
  local env
  env=$(gads_http_json POST customers/1234567890/campaignCriteria:mutate '{}') || true
  gads_is_duplicate_error "$env" || fail "RESOURCE_ALREADY_EXISTS not detected as duplicate"
  # shellcheck source=../scripts/apply-layer/lib/api-mutate.sh
  source "$REPO_ROOT/scripts/apply-layer/lib/api-mutate.sh"
  assert_eq true "$(gads_mutate 1234567890 '{"endpoint":"campaignCriteria:mutate","operation":{"create":{}}}' 0 | jq -r .already_exists)"
  # A different error is not a duplicate.
  _err_fixture "$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_campaignCriteria:mutate.json" 400 INVALID_ARGUMENT \
    criterionError KEYWORD_HAS_INVALID_CHARS "bad chars"
  env=$(gads_http_json POST customers/1234567890/campaignCriteria:mutate '{}') || true
  if gads_is_duplicate_error "$env"; then fail "non-duplicate error detected as duplicate"; fi
}

http_404_version_hint() {
  t_setup
  _load_http
  printf '%s\n' '{"http_code":404,"body":"<html>Not Found</html>"}' > "$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_googleAds:searchStream.json"
  local env s
  env=$(gads_http_json POST customers/1234567890/googleAds:searchStream '{"query":"SELECT campaign.id FROM campaign"}') || true
  s=$(gads_error_summary "$env")
  assert_contains "$s" "Google Ads API v26 is not available (sunset?). Update GADS_API_VERSION / pull the latest kit."
  # gaql_search surfaces it instead of returning "0 rows" (F14).
  # shellcheck source=../scripts/lib/gaql.sh
  source "$REPO_ROOT/scripts/lib/gaql.sh"
  local out rc=0
  out=$(gaql_search 1234567890 "SELECT campaign.id FROM campaign" 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_contains "$out" "is not available (sunset?)"
}

http_cloud_project_hint() {
  t_setup
  _load_http
  _err_fixture "$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_googleAds:searchStream.json" 403 PERMISSION_DENIED \
    authorizationError CLOUD_PROJECT_NOT_APPROVED_FOR_PRODUCTION "The Cloud project is not approved."
  local env s
  env=$(gads_http_json POST customers/1234567890/googleAds:searchStream '{}') || true
  s=$(gads_error_summary "$env")
  assert_contains "$s" "CLOUD_PROJECT_NOT_APPROVED_FOR_PRODUCTION"
  assert_contains "$s" "Apply for Explorer Access"
}

http_no_secrets_in_argv_or_log() {
  t_setup
  export GOOGLE_ADS_DEVELOPER_TOKEN="DEVTOKEN-DO-NOT-LEAK"
  mkdir -p "$T/bin"
  cat > "$T/bin/curl" <<'SHIM'
#!/usr/bin/env bash
# curl shim: logs argv; refuses to run in mock mode; fakes Google responses.
printf '%s\n' "$*" >> "$SHIM_LOG"
if [ -n "${GADS_HTTP_MOCK_DIR:-}" ]; then echo "curl called in mock mode" >> "$SHIM_LOG.violations"; exit 97; fi
out="" url="" prev=""
for a in "$@"; do
  [ "$prev" = "-o" ] && out="$a"
  prev="$a"; url="$a"
done
case "$url" in
  *oauth2*) printf '%s' '{"access_token":"ACCESS-DO-NOT-LEAK","expires_in":3600}' > "$out" ;;
  *) printf '%s' '[{"results":[{"campaign":{"id":"1"}}]}]' > "$out" ;;
esac
printf '200'
SHIM
  chmod +x "$T/bin/curl"
  export SHIM_LOG="$T/curl-argv.log"
  # 1) Mock mode: curl is never invoked; requests.log is redacted.
  PATH="$T/bin:$PATH" bash -c 'source "$1/scripts/lib/gaql.sh"; gaql_search 1234567890 "SELECT campaign.id FROM campaign"' _ "$REPO_ROOT" >/dev/null 2>&1 || true
  assert_no_file "$SHIM_LOG.violations" "curl must not run in mock mode"
  assert_file_exists "$GADS_HTTP_MOCK_DIR/requests.log"
  assert_no_secret_in "$GADS_HTTP_MOCK_DIR/requests.log"
  assert_file_contains "$GADS_HTTP_MOCK_DIR/requests.log" '<redacted>'
  # 2) Real transport through the shim: secrets never on argv.
  rm -f "$XDG_CACHE_HOME"/google-ads-copilot/token-*.json
  local out
  out=$(env -u GADS_HTTP_MOCK_DIR GADS_OFFLINE=0 PATH="$T/bin:$PATH" bash -c \
    'source "$1/scripts/lib/gaql.sh"; gaql_search 1234567890 "SELECT campaign.id FROM campaign"' _ "$REPO_ROOT" 2>&1) || fail "shim run failed: $out"
  assert_file_exists "$SHIM_LOG"
  assert_no_secret_in "$SHIM_LOG"
  assert_file_contains "$SHIM_LOG" "-H @"
  assert_file_contains "$SHIM_LOG" "--data-binary @"
  # No temp header/body files left behind.
  assert_eq "" "$(ls "$TMPDIR" | grep -E '^gads-(hdr|resp|body|form)' || true)" "temp files cleaned"
}

http_offline_guard() {
  t_setup
  unset GADS_HTTP_MOCK_DIR
  export GADS_OFFLINE=1
  mkdir -p "$T/bin"
  printf '#!/bin/sh\necho called >> "%s/curl-called"\nexit 1\n' "$T" > "$T/bin/curl"
  chmod +x "$T/bin/curl"
  local rc=0
  PATH="$T/bin:$PATH" bash -c 'source "$1/scripts/lib/http.sh"; gads_http_json POST customers/1234567890/googleAds:searchStream "{}"' _ "$REPO_ROOT" >/dev/null 2>&1 || rc=$?
  assert_exit 3 "$rc"
  assert_no_file "$T/curl-called" "curl must not run when offline"
  # Token refresh is guarded too.
  rc=0
  PATH="$T/bin:$PATH" bash -c 'source "$1/scripts/lib/http.sh"; get_access_token' _ "$REPO_ROOT" >/dev/null 2>&1 || rc=$?
  assert_exit 3 "$rc"
}

http_dev_token_optional() {
  t_setup
  _load_http
  printf '%s\n' '{"http_code":200,"body":[{"results":[]}]}' > "$GADS_HTTP_MOCK_DIR/POST__customers_1234567890_googleAds:searchStream.json"
  gads_http_json POST customers/1234567890/googleAds:searchStream '{}' >/dev/null
  assert_eq 0 "$(mock_count '(.path | test("searchStream")) and (.headers | has("developer-token"))')" "no dev-token header when unset"
  assert_eq 1 "$(mock_count '(.path | test("searchStream")) and (.headers.Authorization == "Bearer <redacted>")')"
  GOOGLE_ADS_DEVELOPER_TOKEN="DEVTOKEN-DO-NOT-LEAK" GOOGLE_ADS_LOGIN_CUSTOMER_ID="111-222-3333" \
    gads_http_json POST customers/1234567890/googleAds:searchStream '{}' >/dev/null
  assert_eq 1 "$(mock_count '(.path | test("searchStream")) and (.headers["developer-token"] == "<redacted>")')" "dev-token header when set"
  assert_eq 1 "$(mock_count '.headers["login-customer-id"] == "1112223333"')" "login-customer-id digits only"
  assert_no_secret_in "$GADS_HTTP_MOCK_DIR/requests.log"
}

http_no_fixture_fails() {
  t_setup
  _load_http
  local env rc=0
  env=$(gads_http_json POST customers/1234567890/adGroups:mutate '{}') || rc=$?
  assert_exit 1 "$rc"
  assert_eq 599 "$(printf '%s' "$env" | jq -r .http_code)"
  assert_contains "$(printf '%s' "$env" | jq -r .body)" "NO_FIXTURE POST__customers_1234567890_adGroups:mutate__"
}

http_api_version_validated() {
  t_setup
  local out rc=0
  out=$(GADS_API_VERSION=26 bash -c 'source "$1/scripts/apply-layer/lib/config.sh"' _ "$REPO_ROOT" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "GADS_API_VERSION"
  assert_eq "https://googleads.googleapis.com/v25" "$(GADS_API_VERSION=v25 bash -c 'source "$1/scripts/apply-layer/lib/config.sh"; echo "$GADS_API_BASE"' _ "$REPO_ROOT")"
}

run_tests http_error_body_preserved http_duplicate_detected http_404_version_hint http_cloud_project_hint \
  http_no_secrets_in_argv_or_log http_offline_guard http_dev_token_optional http_no_fixture_fails http_api_version_validated
