#!/usr/bin/env bash
# list-customers.sh — list the Google Ads accounts your credentials can access.
#
# Usage:
#   source ~/.config/google-ads-copilot/env.sh
#   ./scripts/list-customers.sh
#
# Read-only. Calls customers:listAccessibleCustomers (REST) through scripts/lib/http.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/http.sh
source "$SCRIPT_DIR/lib/http.sh"

echo "Discovering accessible Google Ads accounts (API ${GADS_API_VERSION})..."
echo ""

if ! RESULT=$(gads_http GET "customers:listAccessibleCustomers"); then
  echo "Error listing accounts: $(gads_error_summary "$RESULT")"
  echo ""
  echo "Check your setup with: $SCRIPT_DIR/gads-doctor.sh"
  exit 1
fi

echo "Accessible accounts:"
echo "═══════════════════════════════════════════"
printf '%s' "$RESULT" | jq -r '(.body.resourceNames // [])[] | sub("^customers/"; "")'
echo "═══════════════════════════════════════════"
echo ""
echo "Check one account:"
echo "  $SCRIPT_DIR/gads-doctor.sh --customer <customer_id>"
echo ""
echo "Start an audit:"
echo "  /google-ads connect select <customer_id>"
echo "  /google-ads audit"
