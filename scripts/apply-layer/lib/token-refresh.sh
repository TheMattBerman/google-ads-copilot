#!/usr/bin/env bash
# token-refresh.sh — OAuth2 access-token refresh for the Google Ads REST API.
#
#   source lib/token-refresh.sh
#   ACCESS_TOKEN=$(get_access_token)
#
# Credentials: $GOOGLE_APPLICATION_CREDENTIALS, else
# $GADS_CONFIG_DIR/credentials.json. Must be an `authorized_user` JSON
# (client_id, client_secret, refresh_token) — e.g. the file written by
# `gcloud auth application-default login --client-id-file=...`.
#
# Cache: $GADS_CACHE_DIR/token-<sha256(abs creds path + client_id)[:16]>.json,
# written atomically under umask 077 (never world-readable, never in /tmp).
# Secrets never appear on any process argv: the refresh POST body is a 0600
# temp file passed with --data-binary @file (see lib/http.sh).

if [ -n "${_GADS_TOKEN_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_GADS_TOKEN_LOADED=1

# shellcheck source=config.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"

GADS_TOKEN_ENDPOINT="https://oauth2.googleapis.com/token"

gads_credentials_file() {
  if [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ]; then
    printf '%s\n' "$GOOGLE_APPLICATION_CREDENTIALS"
  elif [ -f "$GADS_CONFIG_DIR/credentials.json" ]; then
    printf '%s\n' "$GADS_CONFIG_DIR/credentials.json"
  else
    printf '\n'
  fi
}

# Validate the credentials file; prints its absolute path.
_gads_check_creds() {
  local creds_file
  creds_file=$(gads_credentials_file)
  if [ -z "$creds_file" ] || [ ! -f "$creds_file" ]; then
    echo "ERROR: No credentials. Set GOOGLE_APPLICATION_CREDENTIALS or run gads-auth.sh --init" >&2
    return 1
  fi
  local cred_type
  cred_type=$(jq -r '.type // empty' "$creds_file" 2>/dev/null || true)
  if [ "$cred_type" != "authorized_user" ]; then
    echo "ERROR: Credentials file type is '${cred_type}', expected 'authorized_user'." >&2
    echo "       The apply layer needs an OAuth2 refresh-token JSON (service accounts work for the MCP read layer only)." >&2
    return 1
  fi
  (cd "$(dirname "$creds_file")" && printf '%s/%s\n' "$(pwd)" "$(basename "$creds_file")")
}

gads_token_cache_path() {
  local abs client_id key
  abs=$(_gads_check_creds) || return 1
  client_id=$(jq -r '.client_id // ""' "$abs")
  key=$(printf '%s\n%s' "$abs" "$client_id" | gads_sha256 | cut -c1-16)
  printf '%s/token-%s.json\n' "$GADS_CACHE_DIR" "$key"
}

_gads_token_valid() {
  local cache="$1"
  [ -f "$cache" ] || return 1
  local expires_at now
  expires_at=$(jq -r '.expires_at // 0' "$cache" 2>/dev/null || echo 0)
  now=$(gads_now_epoch)
  [ "$((expires_at - 60))" -gt "$now" ]
}

_gads_refresh_token() {
  local cache="$1" abs
  abs=$(_gads_check_creds) || return 1
  gads_ensure_private_dir "$GADS_CACHE_DIR"

  local body envelope rc
  body=$(umask 077 && mktemp "${TMPDIR:-/tmp}/gads-form.XXXXXX")
  # Build the form body from the file directly: secrets never touch argv.
  jq -r '"client_id=\(.client_id|@uri)&client_secret=\(.client_secret|@uri)&refresh_token=\(.refresh_token|@uri)&grant_type=refresh_token"' \
    "$abs" > "$body"
  rc=0
  envelope=$(gads_http_form "$GADS_TOKEN_ENDPOINT" "$body") || rc=$?
  rm -f "$body"
  if [ "$rc" -ne 0 ]; then
    echo "ERROR: Token refresh failed: $(gads_error_summary "$envelope")" >&2
    return "$rc"
  fi

  local now tmp
  now=$(gads_now_epoch)
  tmp=$(umask 077 && mktemp "${GADS_CACHE_DIR}/.token.XXXXXX")
  if ! printf '%s' "$envelope" | jq -e --argjson now "$now" --arg iso "$(gads_now_iso)" '
      .body.access_token as $t
      | if ($t | type) != "string" or ($t | length) == 0 then error("no access_token") else . end
      | {access_token: $t, expires_at: ($now + ((.body.expires_in // 3600) | tonumber)), refreshed_at: $iso}
    ' > "$tmp" 2>/dev/null; then
    rm -f "$tmp"
    echo "ERROR: Token refresh returned no access_token." >&2
    return 1
  fi
  chmod 600 "$tmp"
  mv -f "$tmp" "$cache"
}

# Main entry: print a valid access token (refreshing if needed).
get_access_token() {
  local cache
  cache=$(gads_token_cache_path) || return 1
  if ! _gads_token_valid "$cache"; then
    _gads_refresh_token "$cache" || return $?
  fi
  jq -r '.access_token' "$cache"
}

# Remove the cached token for the current credentials.
gads_clear_token_cache() {
  local cache
  cache=$(gads_token_cache_path) || return 1
  rm -f "$cache"
}

# http.sh provides gads_http_form / gads_error_summary.
# shellcheck source=../../lib/http.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../lib/http.sh"
