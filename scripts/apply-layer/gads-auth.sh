#!/usr/bin/env bash
# gads-auth.sh — set up and check Google Ads API authentication.
#
#   gads-auth.sh            check credentials, refresh a token, list accessible customers
#   gads-auth.sh --init     scaffold ~/.config/google-ads-copilot/{credentials.json,env.sh} (0600, never overwrites)
#   gads-auth.sh --refresh  drop the cached token and refresh
#   gads-auth.sh --token    print the current access token (debugging only; warns first)
#
# The developer token is optional: Google sunset developer tokens in Sept 2026
# (sent tokens are ignored). Access levels now belong to the Google Cloud
# project that owns your OAuth client.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/http.sh
source "$SCRIPT_DIR/../lib/http.sh"

MODE="${1:-check}"

case "$MODE" in
  -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  --init)
    gads_ensure_private_dir "$GADS_CONFIG_DIR"
    for pair in "credentials.json:google-ads-adc-authorized-user.template.json" "env.sh:google-ads-mcp.test.env.example.sh"; do
      dest="$GADS_CONFIG_DIR/${pair%%:*}"
      src="$GADS_KIT_HOME/data/${pair#*:}"
      if [ -e "$dest" ]; then
        echo "exists, not overwriting: $dest"
        continue
      fi
      (umask 077 && cp "$src" "$dest")
      chmod 600 "$dest"
      echo "created (0600): $dest"
    done
    echo ""
    echo "Next: fill in $GADS_CONFIG_DIR/credentials.json (or point GOOGLE_APPLICATION_CREDENTIALS at the"
    echo "authorized_user JSON written by 'gcloud auth application-default login'), edit env.sh, then:"
    echo "  source $GADS_CONFIG_DIR/env.sh && $GADS_KIT_HOME/scripts/gads-doctor.sh"
    exit 0
    ;;
  check|--refresh|--token) ;;
  *) echo "Unknown option: $MODE" >&2; exit 2 ;;
esac

printf '%b\n' "${BOLD}Google Ads API — Authentication Check${NC}"
echo "  API version: ${GADS_API_VERSION}"
echo ""

CREDS=$(gads_credentials_file)
printf '  Credentials file:              '
if [ -n "$CREDS" ] && [ -f "$CREDS" ]; then
  echo "ok ($(basename "$CREDS"))"
else
  echo "MISSING — set GOOGLE_APPLICATION_CREDENTIALS or run: gads-auth.sh --init"
  exit 1
fi

printf '  GOOGLE_ADS_DEVELOPER_TOKEN:    '
if [ -n "${GOOGLE_ADS_DEVELOPER_TOKEN:-}" ]; then
  echo "set (ignored by Google; safe to remove)"
else
  echo "not set (optional — sunset by Google in Sept 2026; leave unset)"
fi

printf '  GOOGLE_ADS_LOGIN_CUSTOMER_ID:  '
if [ -n "${GOOGLE_ADS_LOGIN_CUSTOMER_ID:-}" ]; then
  gads_normalize_cid "$GOOGLE_ADS_LOGIN_CUSTOMER_ID"; echo ""
else
  echo "not set (direct account access)"
fi
echo ""

if [ "$MODE" = "--refresh" ]; then
  echo "Dropping cached token..."
  gads_clear_token_cache || true
fi

printf '  Acquiring access token... '
if ACCESS_TOKEN=$(get_access_token); then
  echo "ok"
  if [ "$MODE" = "--token" ]; then
    echo "WARNING: printing a live access token. Do not paste it anywhere; it grants account access for up to an hour." >&2
    echo "  Token: ${ACCESS_TOKEN}"
  fi
  CACHE=$(gads_token_cache_path)
  if [ -f "$CACHE" ]; then
    echo "  Cache: ${CACHE} (expires in $(( $(jq -r '.expires_at' "$CACHE") - $(gads_now_epoch) ))s)"
  fi
else
  echo "FAILED"
  echo ""
  echo "  Common fixes:"
  echo "  - GOOGLE_APPLICATION_CREDENTIALS must point to an authorized_user JSON"
  echo "  - The refresh_token may be revoked: re-run 'gcloud auth application-default login --scopes=...'"
  exit 1
fi
echo ""

printf '  listAccessibleCustomers... '
rc=0
ENV_JSON=$(gads_http GET "customers:listAccessibleCustomers") || rc=$?
if [ "$rc" -eq 0 ]; then
  echo "ok ($(printf '%s' "$ENV_JSON" | jq '.body.resourceNames | length') accessible account(s))"
  printf '%s' "$ENV_JSON" | jq -r '.body.resourceNames[]? | "    - " + .'
else
  echo "FAILED"
  echo "  $(gads_error_summary "$ENV_JSON")"
  exit 1
fi
echo ""
echo "Auth check complete."
