#!/usr/bin/env bash
set -euo pipefail

# Google Ads Copilot — Negative Keyword Inventory
#
# Verifies whether negatives are running at campaign, ad-group, or shared-list level.
# Uses a minimal shared-set discovery pass first, then upgrades to verified negative-list
# reporting only when shared_set.type is available.
#
# Usage:
#   source ~/.config/google-ads-copilot/env.sh
#   ./scripts/negative-inventory.sh <customer-id>
#
# Read-only. Calls the Google Ads REST API through scripts/lib/gaql.sh.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/gaql.sh
source "$SCRIPT_DIR/lib/gaql.sh"

CID="$(gads_normalize_cid "${1:-}")"
if [ -z "$CID" ]; then
  echo "Usage: $0 <customer-id>" >&2
  exit 1
fi

ERR_FILE=$(mktemp "${TMPDIR:-/tmp}/gads-neginv.XXXXXX")
trap 'rm -f "$ERR_FILE"' EXIT

# run_query GAQL → sets QROWS (JSON array) and QERR ("" or the error summary).
QROWS="[]" QERR=""
run_query() {
  local rc=0
  QERR=""
  QROWS=$(gaql_search "$CID" "$1" 2>"$ERR_FILE" </dev/null) || rc=$?
  if [ "$rc" -eq 3 ]; then cat "$ERR_FILE" >&2; exit 3; fi
  if [ "$rc" -ne 0 ]; then
    QERR="$(sed 's/^GAQL error: //' "$ERR_FILE")"
    QROWS="[]"
  fi
}
row_count() { printf '%s' "$1" | jq 'length'; }
print_rows() { printf '%s' "$1" | jq -c '.[]'; }

# A required query failing means we can't verify anything: say so and stop.
require_ok() {
  if [ -n "$QERR" ]; then
    echo "Query error ($1): $QERR" >&2
    echo "Cannot build a negative inventory without this query. Check access with scripts/gads-doctor.sh." >&2
    exit 1
  fi
}

echo "## Negative Inventory"
echo "- Customer ID: $CID"
echo

# 1. Campaign-level negatives
run_query "SELECT campaign.name, campaign_criterion.keyword.text, campaign_criterion.keyword.match_type, campaign_criterion.negative FROM campaign_criterion WHERE campaign_criterion.negative = TRUE AND campaign_criterion.type = 'KEYWORD' AND campaign_criterion.status != 'REMOVED' LIMIT 200"
require_ok "campaign negatives"
CAMPAIGN_NEG=$QROWS
CAMPAIGN_NEG_ROWS=$(row_count "$CAMPAIGN_NEG")
echo "### Campaign-level negatives"
echo "Rows: $CAMPAIGN_NEG_ROWS"
if [ "$CAMPAIGN_NEG_ROWS" -gt 0 ]; then print_rows "$CAMPAIGN_NEG"; else echo "None found."; fi
echo

# 2. Ad-group-level negatives
run_query "SELECT campaign.name, ad_group.name, ad_group_criterion.keyword.text, ad_group_criterion.keyword.match_type, ad_group_criterion.negative FROM ad_group_criterion WHERE ad_group_criterion.negative = TRUE AND ad_group_criterion.type = 'KEYWORD' AND ad_group_criterion.status != 'REMOVED' LIMIT 200"
require_ok "ad group negatives"
ADGROUP_NEG=$QROWS
ADGROUP_NEG_ROWS=$(row_count "$ADGROUP_NEG")
echo "### Ad-group-level negatives"
echo "Rows: $ADGROUP_NEG_ROWS"
if [ "$ADGROUP_NEG_ROWS" -gt 0 ]; then print_rows "$ADGROUP_NEG"; else echo "None found."; fi
echo

# 3. Shared sets (minimal discovery first)
run_query "SELECT shared_set.id, shared_set.name FROM shared_set LIMIT 100"
SHARED_SET_MIN=$QROWS
SHARED_SET_DISCOVERED_ROWS=$(row_count "$SHARED_SET_MIN")
echo "### Shared sets (minimal discovery)"
echo "Rows: $SHARED_SET_DISCOVERED_ROWS"
if [ "$SHARED_SET_DISCOVERED_ROWS" -gt 0 ]; then print_rows "$SHARED_SET_MIN"; else echo "None found."; fi
[ -z "$QERR" ] || echo "Query error: $QERR"
echo

# 4. Shared set type verification
run_query "SELECT shared_set.resource_name, shared_set.name, shared_set.type FROM shared_set LIMIT 100"
SHARED_SET_TYPED=$QROWS
SHARED_SET_TYPE_VERIFIED=1
SHARED_SET_TYPE_NOTE="none"
SHARED_NEG_LIST_ROWS=0
CAMPAIGN_SHARED_ROWS=0
SHARED_CRIT_ROWS=0
NEG_SETS_TSV=""
if [ -n "$QERR" ]; then
  SHARED_SET_TYPE_VERIFIED=0
  SHARED_SET_TYPE_NOTE="Negative-list type could not be verified from shared_set."
fi

echo "### Shared-set type verification"
if [ "$SHARED_SET_TYPE_VERIFIED" -eq 1 ]; then
  NEG_SETS_TSV=$(printf '%s' "$SHARED_SET_TYPED" | jq -r '.[] | select(.sharedSet.type == "NEGATIVE_KEYWORDS")
    | [(.sharedSet.resourceName // ""), (.sharedSet.name // "unnamed")] | @tsv')
  SHARED_NEG_LIST_ROWS=$(printf '%s' "$SHARED_SET_TYPED" | jq '[.[] | select(.sharedSet.type == "NEGATIVE_KEYWORDS")] | length')
  echo "Verified negative keyword shared sets: $SHARED_NEG_LIST_ROWS"
  if [ "$SHARED_NEG_LIST_ROWS" -gt 0 ]; then
    printf '%s' "$SHARED_SET_TYPED" | jq -r '.[] | select(.sharedSet.type == "NEGATIVE_KEYWORDS")
      | "- \(.sharedSet.name // "unnamed") (\(.sharedSet.resourceName // ""))"'
  else
    echo "No verified negative keyword shared sets found."
  fi
else
  echo "$SHARED_SET_TYPE_NOTE"
  echo "Query error: $QERR"
fi
echo

if [ "$SHARED_SET_TYPE_VERIFIED" -eq 1 ]; then
  # 5. Campaign-to-shared-set links
  echo "### Campaign -> shared negative-list attachments"
  while IFS="$(printf '\t')" read -r resource _name; do
    [ -n "$resource" ] || continue
    run_query "SELECT campaign.name, campaign_shared_set.shared_set FROM campaign_shared_set WHERE campaign_shared_set.shared_set = '$(gads_gaql_escape "$resource")' LIMIT 100"
    ROWS=$(row_count "$QROWS")
    CAMPAIGN_SHARED_ROWS=$((CAMPAIGN_SHARED_ROWS + ROWS))
    [ "$ROWS" -eq 0 ] || print_rows "$QROWS"
  done <<EOF_SETS
$NEG_SETS_TSV
EOF_SETS
  echo "Rows: $CAMPAIGN_SHARED_ROWS"
  [ "$CAMPAIGN_SHARED_ROWS" -ne 0 ] || echo "None found."
  echo

  # 6. Shared criteria / actual keywords in verified negative shared lists
  echo "### Shared negative-list keyword members"
  while IFS="$(printf '\t')" read -r resource _name; do
    [ -n "$resource" ] || continue
    run_query "SELECT shared_criterion.shared_set, shared_criterion.keyword.text, shared_criterion.keyword.match_type FROM shared_criterion WHERE shared_criterion.shared_set = '$(gads_gaql_escape "$resource")' AND shared_criterion.type = 'KEYWORD' LIMIT 200"
    if [ -n "$QERR" ]; then
      # If the type filter errors, fall back to an unfiltered per-set query.
      run_query "SELECT shared_criterion.shared_set, shared_criterion.keyword.text FROM shared_criterion WHERE shared_criterion.shared_set = '$(gads_gaql_escape "$resource")' LIMIT 200"
    fi
    ROWS=$(printf '%s' "$QROWS" | jq '[.[] | select(.sharedCriterion.keyword.text != null)] | length')
    SHARED_CRIT_ROWS=$((SHARED_CRIT_ROWS + ROWS))
    [ "$ROWS" -eq 0 ] || print_rows "$QROWS"
  done <<EOF_SETS
$NEG_SETS_TSV
EOF_SETS
  echo "Rows: $SHARED_CRIT_ROWS"
  [ "$SHARED_CRIT_ROWS" -ne 0 ] || echo "None found."
else
  run_query "SELECT campaign.name, campaign_shared_set.shared_set FROM campaign_shared_set LIMIT 100"
  CAMPAIGN_SHARED=$QROWS
  CAMPAIGN_SHARED_ROWS=$(row_count "$CAMPAIGN_SHARED")
  echo "### Campaign -> shared-set attachments (type unverified)"
  echo "Rows: $CAMPAIGN_SHARED_ROWS"
  if [ "$CAMPAIGN_SHARED_ROWS" -gt 0 ]; then print_rows "$CAMPAIGN_SHARED"; else echo "None found."; fi
  echo

  run_query "SELECT shared_criterion.shared_set, shared_criterion.keyword.text, shared_criterion.keyword.match_type FROM shared_criterion WHERE shared_criterion.type = 'KEYWORD' LIMIT 200"
  if [ -n "$QERR" ]; then
    run_query "SELECT shared_criterion.shared_set, shared_criterion.keyword.text FROM shared_criterion LIMIT 200"
  fi
  SHARED_CRIT=$QROWS
  SHARED_CRIT_ROWS=$(printf '%s' "$SHARED_CRIT" | jq '[.[] | select(.sharedCriterion.keyword.text != null)] | length')
  echo "### Shared-set keyword members (type unverified)"
  echo "Rows: $SHARED_CRIT_ROWS"
  if [ "$SHARED_CRIT_ROWS" -gt 0 ]; then print_rows "$SHARED_CRIT"; else echo "None found."; fi
fi
echo

# Summary
echo "---"
echo
echo "## Negative Inventory Diagnostics"
echo "- Campaign negatives: $CAMPAIGN_NEG_ROWS"
echo "- Ad-group negatives: $ADGROUP_NEG_ROWS"
echo "- Shared sets discovered: $SHARED_SET_DISCOVERED_ROWS"
if [ "$SHARED_SET_TYPE_VERIFIED" -eq 1 ]; then
  echo "- Shared negative lists: $SHARED_NEG_LIST_ROWS"
  echo "- Shared negative-list attachments: $CAMPAIGN_SHARED_ROWS"
  echo "- Shared negative-list keyword members: $SHARED_CRIT_ROWS"
else
  echo "- Shared-set type verification: unavailable"
  echo "- Shared-set attachments (type unverified): $CAMPAIGN_SHARED_ROWS"
  echo "- Shared-set keyword members (type unverified): $SHARED_CRIT_ROWS"
  echo "- Diagnostic note: $SHARED_SET_TYPE_NOTE"
fi

if [ "$CAMPAIGN_NEG_ROWS" -gt 0 ] || [ "$ADGROUP_NEG_ROWS" -gt 0 ] || { [ "$SHARED_SET_TYPE_VERIFIED" -eq 1 ] && [ "$SHARED_CRIT_ROWS" -gt 0 ]; }; then
  echo "- Verification result: Negatives are active in the account"
elif [ "$SHARED_SET_TYPE_VERIFIED" -eq 1 ]; then
  echo "- Verification result: No negatives found anywhere"
else
  echo "- Verification result: Shared-set negatives could not be verified"
fi
