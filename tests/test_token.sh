#!/usr/bin/env bash
# test_token.sh — token cache location, permissions, keying; gads-auth.sh basics.
# shellcheck disable=SC2010  # ls | grep on known, generated file names
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

_tok() {
  bash -c 'source "$1/scripts/lib/http.sh"; get_access_token' _ "$REPO_ROOT"
}

token_cache_perms() {
  t_setup
  local tok files
  tok=$(_tok) || fail "get_access_token failed"
  assert_eq "ACCESS-DO-NOT-LEAK" "$tok"
  files=$(ls "$XDG_CACHE_HOME/google-ads-copilot/" | grep '^token-' || true)
  assert_eq 1 "$(printf '%s\n' "$files" | grep -c .)" "one cache file"
  assert_file_mode "$XDG_CACHE_HOME/google-ads-copilot/$files" 600
  assert_file_mode "$XDG_CACHE_HOME/google-ads-copilot" 700
  # Second call uses the cache: no new token request.
  _tok >/dev/null
  assert_eq 1 "$(mock_count '.path | test("oauth2")')" "token refreshed once"
  # The refresh request body was redacted in the log.
  assert_no_secret_in "$GADS_HTTP_MOCK_DIR/requests.log"
}

token_cache_keyed() {
  t_setup
  _tok >/dev/null
  sed 's/cid.apps/other-client.apps/' "$GOOGLE_APPLICATION_CREDENTIALS" > "$T/creds2.json"
  GOOGLE_APPLICATION_CREDENTIALS="$T/creds2.json" _tok >/dev/null
  assert_eq 2 "$(ls "$XDG_CACHE_HOME/google-ads-copilot/" | grep -c '^token-')" "different creds → different cache files"
  assert_eq 2 "$(mock_count '.path | test("oauth2")')"
}

token_no_tmp() {
  t_setup
  export TMPDIR="$T/tmp"
  _tok >/dev/null
  assert_no_file "/tmp/gads-copilot-token.json"
  assert_eq "" "$(ls "$TMPDIR")" "no token files in TMPDIR"
}

token_rejects_service_account() {
  t_setup
  printf '%s\n' '{"type":"service_account","client_email":"x@y","private_key":"k"}' > "$GOOGLE_APPLICATION_CREDENTIALS"
  local out rc=0
  out=$(_tok 2>&1) || rc=$?
  assert_ne 0 "$rc"
  assert_contains "$out" "authorized_user"
}

auth_init_scaffolds_private_files() {
  t_setup
  local out
  out=$("$REPO_ROOT/scripts/apply-layer/gads-auth.sh" --init)
  assert_file_mode "$XDG_CONFIG_HOME/google-ads-copilot/credentials.json" 600
  assert_file_mode "$XDG_CONFIG_HOME/google-ads-copilot/env.sh" 600
  echo "edited" >> "$XDG_CONFIG_HOME/google-ads-copilot/env.sh"
  out=$("$REPO_ROOT/scripts/apply-layer/gads-auth.sh" --init)
  assert_contains "$out" "not overwriting"
  assert_file_contains "$XDG_CONFIG_HOME/google-ads-copilot/env.sh" "edited"
}

auth_dev_token_never_printed() {
  t_setup
  printf '%s\n' '{"http_code":200,"body":{"resourceNames":["customers/1234567890"]}}' > "$GADS_HTTP_MOCK_DIR/GET__customers:listAccessibleCustomers.json"
  local out
  out=$(GOOGLE_ADS_DEVELOPER_TOKEN="DEVTOKEN-DO-NOT-LEAK" "$REPO_ROOT/scripts/apply-layer/gads-auth.sh" 2>&1) || fail "gads-auth check failed: $out"
  assert_contains "$out" "set (ignored by Google; safe to remove)"
  assert_not_contains "$out" "DEVTOKEN"
  out=$("$REPO_ROOT/scripts/apply-layer/gads-auth.sh" 2>&1) || fail "gads-auth without dev token failed: $out"
  assert_contains "$out" "optional"
  assert_contains "$out" "1234567890"
}

run_tests token_cache_perms token_cache_keyed token_no_tmp token_rejects_service_account \
  auth_init_scaffolds_private_files auth_dev_token_never_printed
