#!/usr/bin/env bash
# gads-doctor.sh — check that this machine can talk to the Google Ads API.
#
#   scripts/gads-doctor.sh                    local checks + token + accessible accounts
#   scripts/gads-doctor.sh --customer <CID>   also run a small campaign query
#   scripts/gads-doctor.sh --offline          local checks only (no network)
#
# Read-only. Exit 0 when every required check passes, 1 otherwise.
# With GADS_OFFLINE=1 (and no mock), network checks are skipped, not failed.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/gaql.sh
source "$SCRIPT_DIR/lib/gaql.sh"

CUSTOMER_ID=""
OFFLINE=false
while [ $# -gt 0 ]; do
  case "$1" in
    --customer) CUSTOMER_ID="$(gads_normalize_cid "${2:-}")"; shift 2 ;;
    --offline) OFFLINE=true; shift ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)
      # Old usage: test-mcp.sh <customer_id>
      if printf '%s' "$1" | grep -Eq '^[0-9-]{10,12}$'; then CUSTOMER_ID="$(gads_normalize_cid "$1")"; shift
      else echo "Unknown argument: $1" >&2; exit 2; fi ;;
  esac
done
if [ "${GADS_OFFLINE:-0}" = "1" ] && [ -z "${GADS_HTTP_MOCK_DIR:-}" ]; then OFFLINE=true; fi

FAILS=0
ok()   { printf '%b\n' "  ${GREEN}ok${NC}    $*"; }
warn() { printf '%b\n' "  ${YELLOW}warn${NC}  $*"; }
bad()  { printf '%b\n' "  ${RED}FAIL${NC}  $*"; FAILS=$((FAILS + 1)); }
info() { printf '%s\n' "  info  $*"; }

printf '%b\n' "${BOLD}Google Ads Copilot — doctor${NC}"
echo "Kit home: $GADS_KIT_HOME"
echo ""
echo "Local"

# bash ≥ 3.2
if [ "${BASH_VERSINFO[0]}" -gt 3 ] || { [ "${BASH_VERSINFO[0]}" -eq 3 ] && [ "${BASH_VERSINFO[1]}" -ge 2 ]; }; then
  ok "bash ${BASH_VERSION}"
else
  bad "bash ${BASH_VERSION} (need 3.2+)"
fi

if command -v jq >/dev/null 2>&1; then ok "$(jq --version)"; else bad "jq not found (brew install jq / apt-get install jq)"; fi

if command -v curl >/dev/null 2>&1; then
  cv=$(curl --version | head -1 | awk '{print $2}')
  major=${cv%%.*}; rest=${cv#*.}; minor=${rest%%.*}
  if [ "$major" -gt 7 ] || { [ "$major" -eq 7 ] && [ "$minor" -ge 55 ]; }; then ok "curl ${cv}"
  else bad "curl ${cv} (need 7.55+ for -H @file, which keeps tokens off the command line)"; fi
else
  bad "curl not found"
fi

creds=$(gads_credentials_file)
if [ -f "$creds" ]; then
  ctype=$(jq -r '.type // "unknown"' "$creds" 2>/dev/null || echo "unreadable")
  case "$ctype" in
    authorized_user) ok "credentials: ${creds} (authorized_user)" ;;
    service_account) warn "credentials: ${creds} is a service account — fine for the MCP read layer, but the apply layer needs an authorized_user JSON (see data/mcp-config.md)"; FAILS=$((FAILS + 1)) ;;
    *) bad "credentials: ${creds} has type '${ctype}' (need authorized_user)" ;;
  esac
  mode=$(stat -c '%a' "$creds" 2>/dev/null || stat -f '%Lp' "$creds" 2>/dev/null || echo "?")
  case "$mode" in
    600|400) ;;
    *) warn "credentials file mode is ${mode}; run: chmod 600 \"$creds\"" ;;
  esac
else
  bad "credentials: not found (${creds}). Run: $SCRIPT_DIR/apply-layer/gads-auth.sh --init"
fi

if [ -n "${GOOGLE_CLOUD_PROJECT:-}" ]; then ok "GOOGLE_CLOUD_PROJECT set"; else info "GOOGLE_CLOUD_PROJECT not set (needed by the google-ads-mcp server)"; fi
if [ -n "${GOOGLE_ADS_DEVELOPER_TOKEN:-}" ]; then
  info "developer token: set (ignored by Google; safe to remove)"
else
  info "developer token: not set (optional — sunset by Google in Sept 2026; leave unset)"
fi
[ -n "${GOOGLE_ADS_LOGIN_CUSTOMER_ID:-}" ] && info "login-customer-id: $(gads_normalize_cid "$GOOGLE_ADS_LOGIN_CUSTOMER_ID")"
[ "${GADS_READ_ONLY:-0}" = "1" ] && info "GADS_READ_ONLY=1: commits and the smoke test are disabled"

# API version table / sunset warning (never fails the doctor).
while IFS= read -r line; do
  case "$line" in
    OK:*) ok "API ${line#OK: }" ;;
    *) warn "${line#WARN: }" ;;
  esac
done <<EOF_VER
$("$SCRIPT_DIR/check-api-version.sh" --warn-only 2>&1)
EOF_VER

echo ""
echo "MCP read layer (informational)"
if [ -f "$GADS_KIT_HOME/data/google-ads-mcp.tools_config.yaml" ]; then
  info "read-only tools config: $GADS_KIT_HOME/data/google-ads-mcp.tools_config.yaml"
fi
if [ -n "${GOOGLE_ADS_MCP_TOOLS_CONFIG:-}" ]; then info "GOOGLE_ADS_MCP_TOOLS_CONFIG=${GOOGLE_ADS_MCP_TOOLS_CONFIG}"; fi
if $OFFLINE || [ -n "${GADS_HTTP_MOCK_DIR:-}" ]; then
  info "skipped 'claude mcp list' / 'codex mcp list' (offline / mock mode)"
else
  for cli in claude codex; do
    if command -v "$cli" >/dev/null 2>&1; then
      if "$cli" mcp list 2>/dev/null | grep -q 'google-ads-mcp'; then info "$cli: google-ads-mcp is configured"
      else info "$cli: google-ads-mcp not found in '$cli mcp list' (see data/mcp-config.md)"; fi
    fi
  done
fi

echo ""
echo "Google Ads API (${GADS_API_VERSION})"
if $OFFLINE; then
  info "skipped: offline (GADS_OFFLINE=1 or --offline)"
else
  rc=0
  tok=$(get_access_token 2>"${TMPDIR:-/tmp}/gads-doctor.$$") || rc=$?
  err=$(cat "${TMPDIR:-/tmp}/gads-doctor.$$" 2>/dev/null); rm -f "${TMPDIR:-/tmp}/gads-doctor.$$"
  if [ "$rc" -eq 0 ] && [ -n "$tok" ]; then
    ok "OAuth token refresh"
    if env=$(gads_http GET "customers:listAccessibleCustomers"); then
      n=$(printf '%s' "$env" | jq '(.body.resourceNames // []) | length')
      ok "listAccessibleCustomers: ${n} account(s): $(printf '%s' "$env" | jq -r '[(.body.resourceNames // [])[] | sub("^customers/"; "")] | join(", ")')"
    else
      bad "listAccessibleCustomers: $(gads_error_summary "$env")"
    fi
    if [ -n "$CUSTOMER_ID" ]; then
      if rows=$(gaql_search "$CUSTOMER_ID" "SELECT campaign.id, campaign.name, campaign.status FROM campaign WHERE campaign.status != 'REMOVED' LIMIT 10" 2>"${TMPDIR:-/tmp}/gads-doctor.$$"); then
        ok "campaign query for ${CUSTOMER_ID}: $(printf '%s' "$rows" | jq 'length') campaign(s)"
        printf '%s' "$rows" | jq -r '.[] | "          \(.campaign.id)  \(.campaign.status)  \(.campaign.name)"'
      else
        bad "campaign query for ${CUSTOMER_ID}: $(sed 's/^GAQL error: //' "${TMPDIR:-/tmp}/gads-doctor.$$")"
      fi
      rm -f "${TMPDIR:-/tmp}/gads-doctor.$$"
    fi
  else
    bad "OAuth token refresh failed: ${err:-no token}"
  fi
fi

echo ""
if [ "$FAILS" -eq 0 ]; then
  printf '%b\n' "${GREEN}All required checks passed.${NC}"
  exit 0
fi
printf '%b\n' "${RED}${FAILS} check(s) need attention.${NC}"
exit 1
