#!/usr/bin/env bash
set -euo pipefail

# Google Ads Copilot — Search Term Retrieval Ladder
#
# Shared retrieval subsystem for all search-term-dependent skills.
# Implements the ladder defined in data/search-term-retrieval.md, calling the
# Google Ads REST API (googleAds:searchStream) through scripts/lib/gaql.sh.
#
# Usage:
#   source ~/.config/google-ads-copilot/env.sh
#   ./scripts/search-terms-retrieval.sh <customer-id> [date-condition]
#
# Output: structured diagnostics + result rows (one JSON object per line) per step.
# Read-only: this script never mutates anything.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/gaql.sh
source "$SCRIPT_DIR/lib/gaql.sh"

CID="$(gads_normalize_cid "${1:-}")"
DATE_CONDITION="${2:-}"
MIN_SPEND_MICROS=5000000

if [ -z "$CID" ]; then
  echo "Usage: $0 <customer-id> [date-condition]" >&2
  exit 1
fi

# --- date fallback chain (one condition per line) ---
# LAST_90_DAYS / LAST_12_MONTHS are not valid GAQL DURING literals, so the wider
# windows use explicit BETWEEN ranges (GADS_NOW-aware for deterministic tests).
if [ -n "$DATE_CONDITION" ]; then
  DATE_FALLBACK_CHAIN="$DATE_CONDITION"
else
  TODAY=$(gads_today)
  DATE_FALLBACK_CHAIN="segments.date DURING LAST_30_DAYS
segments.date DURING LAST_14_DAYS
segments.date BETWEEN '$(gads_date_days_ago 90)' AND '${TODAY}'
segments.date BETWEEN '$(gads_date_days_ago 365)' AND '${TODAY}'"
fi

# --- helpers ---

ERR_FILE=$(mktemp "${TMPDIR:-/tmp}/gads-retrieval.XXXXXX")
trap 'rm -f "$ERR_FILE"' EXIT

# run_query GAQL → sets QROWS (JSON array). An API error is reported and
# counts as zero rows; the offline guard (rc 3) aborts the whole run.
QROWS="[]"
run_query() {
  local rc=0
  QROWS=$(gaql_search "$CID" "$1" 2>"$ERR_FILE" </dev/null) || rc=$?
  if [ "$rc" -eq 3 ]; then cat "$ERR_FILE" >&2; exit 3; fi
  if [ "$rc" -ne 0 ]; then
    LAST_QUERY_ERROR="$(sed 's/^GAQL error: //' "$ERR_FILE")"
    echo "Query error: ${LAST_QUERY_ERROR}"
    QROWS="[]"
  fi
}

row_count() { printf '%s' "$1" | jq 'length'; }
sum_cost() { printf '%s' "$1" | jq '[.[] | (.metrics.costMicros // 0) | tonumber] | add // 0'; }
print_rows() { printf '%s' "$1" | jq -c '.[]'; }

format_micros_as_dollars() {
  awk -v m="${1:-0}" 'BEGIN { printf "$%.2f\n", m / 1000000 }'
}

classify_campaign_type() {
  case "$1" in
    2|SEARCH)           echo "search" ;;
    10|PERFORMANCE_MAX) echo "pmax" ;;
    *)                  echo "other" ;;
  esac
}

STV_FIELDS="search_term_view.search_term, search_term_view.status, campaign.name, ad_group.name, metrics.impressions, metrics.clicks, metrics.cost_micros, metrics.conversions, metrics.conversions_value, metrics.cost_per_conversion"

query_account_wide() {
  echo "SELECT ${STV_FIELDS} FROM search_term_view WHERE $1 ORDER BY metrics.cost_micros DESC LIMIT 500"
}
query_search_only() {
  echo "SELECT ${STV_FIELDS} FROM search_term_view WHERE $1 AND campaign.advertising_channel_type = 'SEARCH' ORDER BY metrics.cost_micros DESC LIMIT 500"
}
query_campaigns() {
  echo "SELECT campaign.id, campaign.name, campaign.advertising_channel_type, campaign.status, metrics.cost_micros, metrics.clicks, metrics.conversions FROM campaign WHERE $1 ORDER BY metrics.cost_micros DESC LIMIT 25"
}
query_campaign_scoped_classic() {
  echo "SELECT search_term_view.search_term, campaign.name, ad_group.name, metrics.impressions, metrics.clicks, metrics.cost_micros, metrics.conversions FROM search_term_view WHERE $1 AND campaign.resource_name = 'customers/${CID}/campaigns/$2' ORDER BY metrics.cost_micros DESC LIMIT 200"
}
query_pmax_search_term_view() {
  echo "SELECT campaign_search_term_view.search_term, campaign_search_term_view.campaign FROM campaign_search_term_view WHERE campaign_search_term_view.campaign = '$2' AND $1 LIMIT 100"
}
query_pmax_insight() {
  echo "SELECT campaign_search_term_insight.category_label, campaign_search_term_insight.id, campaign_search_term_insight.campaign_id FROM campaign_search_term_insight WHERE campaign_search_term_insight.campaign_id = $2 AND $1 LIMIT 100"
}

# --- diagnostics state ---

RETRIEVAL_MODE="limited"
TOTAL_ROWS=0
CAMPAIGNS_TOTAL=0
CAMPAIGNS_SEARCH=0
CAMPAIGNS_PMAX=0
CAMPAIGNS_OTHER=0
SEARCH_WITH_ROWS=""
PMAX_WITH_ROWS=""
PMAX_WITHOUT_ROWS=""
VISIBILITY_NOTES=""
USED_DATE_CONDITION=""
LAST_QUERY_ERROR=""

echo "## Search Term Retrieval Ladder"
echo "- Customer ID: $CID"
echo "- API: Google Ads REST ${GADS_API_VERSION} (googleAds:searchStream)"
echo "- Minimum spend threshold for classic search-term surfaces: $(format_micros_as_dollars "$MIN_SPEND_MICROS")"
echo

# --- iterate date fallback chain ---

while IFS= read -r dc; do
  [ -n "$dc" ] || continue
  echo "### Trying date condition: $dc"
  echo
  USED_DATE_CONDITION="$dc"
  TOTAL_ROWS=0
  CAMPAIGNS_TOTAL=0
  CAMPAIGNS_SEARCH=0
  CAMPAIGNS_PMAX=0
  CAMPAIGNS_OTHER=0
  SEARCH_WITH_ROWS=""
  PMAX_WITH_ROWS=""
  PMAX_WITHOUT_ROWS=""
  VISIBILITY_NOTES=""

  # Step 1: Account-wide search_term_view
  echo "#### Step 1 — Account-wide search_term_view"
  run_query "$(query_account_wide "$dc")"; OUT=$QROWS
  ROWS=$(row_count "$OUT"); SPEND=$(sum_cost "$OUT")
  echo "Rows: $ROWS"
  echo "Spend: $(format_micros_as_dollars "$SPEND")"
  if [ "$ROWS" -gt 0 ] && [ "$SPEND" -ge "$MIN_SPEND_MICROS" ]; then
    RETRIEVAL_MODE="classic"
    TOTAL_ROWS=$ROWS
    echo "Result: classic mode succeeded at account scope."
    echo
    print_rows "$OUT"
    echo
    break
  fi
  if [ "$ROWS" -gt 0 ]; then
    echo "Result: rows found, but spend is below the $(format_micros_as_dollars "$MIN_SPEND_MICROS") threshold. Trying Step 2."
  else
    echo "Result: no rows. Trying Step 2."
  fi
  echo

  # Step 2: Search-only search_term_view
  echo "#### Step 2 — Search-only search_term_view"
  run_query "$(query_search_only "$dc")"; OUT=$QROWS
  ROWS=$(row_count "$OUT"); SPEND=$(sum_cost "$OUT")
  echo "Rows: $ROWS"
  echo "Spend: $(format_micros_as_dollars "$SPEND")"
  if [ "$ROWS" -gt 0 ] && [ "$SPEND" -ge "$MIN_SPEND_MICROS" ]; then
    RETRIEVAL_MODE="classic-search-only"
    TOTAL_ROWS=$ROWS
    echo "Result: classic-search-only mode succeeded."
    echo
    print_rows "$OUT"
    echo
    break
  fi
  if [ "$ROWS" -gt 0 ]; then
    echo "Result: rows found, but spend is below the $(format_micros_as_dollars "$MIN_SPEND_MICROS") threshold. Trying Step 3."
  else
    echo "Result: no rows. Trying Step 3."
  fi
  echo

  # Step 3: Campaign enumeration → TSV of id, name, type class
  echo "#### Step 3 — Campaign enumeration"
  run_query "$(query_campaigns "$dc")"; CAMPAIGNS_OUT=$QROWS
  CAMPAIGNS_TSV=$(printf '%s' "$CAMPAIGNS_OUT" | jq -r '.[] | [(.campaign.id // ""), (.campaign.name // ""), (.campaign.advertisingChannelType // "" | tostring)] | @tsv')
  CAMPAIGNS_CLASSIFIED=""
  while IFS="$(printf '\t')" read -r id name raw_type; do
    [ -n "$id" ] || continue
    ct=$(classify_campaign_type "$raw_type")
    CAMPAIGNS_TOTAL=$((CAMPAIGNS_TOTAL + 1))
    case "$ct" in
      search) CAMPAIGNS_SEARCH=$((CAMPAIGNS_SEARCH + 1)) ;;
      pmax)   CAMPAIGNS_PMAX=$((CAMPAIGNS_PMAX + 1)) ;;
      *)      CAMPAIGNS_OTHER=$((CAMPAIGNS_OTHER + 1)) ;;
    esac
    CAMPAIGNS_CLASSIFIED="${CAMPAIGNS_CLASSIFIED}${id}	${name}	${ct}
"
  done <<EOF_CAMPAIGNS
$CAMPAIGNS_TSV
EOF_CAMPAIGNS

  echo "- Total: $CAMPAIGNS_TOTAL"
  echo "- Search: $CAMPAIGNS_SEARCH"
  echo "- PMax: $CAMPAIGNS_PMAX"
  echo "- Other: $CAMPAIGNS_OTHER"
  echo

  if [ "$CAMPAIGNS_TOTAL" -eq 0 ]; then
    VISIBILITY_NOTES="No campaigns surfaced for date range: $dc."
    echo "No campaigns found for this date range. Trying next window."
    echo
    continue
  fi

  # Step 4: Campaign-scoped classic retrieval (Search campaigns)
  if [ "$CAMPAIGNS_SEARCH" -gt 0 ]; then
    echo "#### Step 4 — Campaign-scoped classic retrieval (Search campaigns)"
    STEP4_ROWS_TOTAL=0
    STEP4_SPEND_TOTAL=0
    while IFS="$(printf '\t')" read -r id name ct; do
      [ "$ct" = "search" ] || continue
      echo "##### $name (Search, ID: $id)"
      run_query "$(query_campaign_scoped_classic "$dc" "$id")"; OUT=$QROWS
      ROWS=$(row_count "$OUT"); SPEND=$(sum_cost "$OUT")
      echo "Rows: $ROWS"
      echo "Spend: $(format_micros_as_dollars "$SPEND")"
      if [ "$ROWS" -gt 0 ]; then
        STEP4_ROWS_TOTAL=$((STEP4_ROWS_TOTAL + ROWS))
        STEP4_SPEND_TOTAL=$((STEP4_SPEND_TOTAL + SPEND))
        SEARCH_WITH_ROWS="${SEARCH_WITH_ROWS:+$SEARCH_WITH_ROWS, }$name"
        print_rows "$OUT"
      else
        echo "No rows for this campaign."
      fi
      echo
    done <<EOF_SEARCH
$CAMPAIGNS_CLASSIFIED
EOF_SEARCH

    if [ "$STEP4_ROWS_TOTAL" -gt 0 ] && [ "$STEP4_SPEND_TOTAL" -ge "$MIN_SPEND_MICROS" ]; then
      RETRIEVAL_MODE="classic-campaign-scoped"
      TOTAL_ROWS=$STEP4_ROWS_TOTAL
      echo "Result: campaign-scoped classic retrieval succeeded with combined spend $(format_micros_as_dollars "$STEP4_SPEND_TOTAL")."
      echo
      break
    fi
    if [ "$STEP4_ROWS_TOTAL" -gt 0 ]; then
      echo "Result: Search campaigns produced rows, but combined spend $(format_micros_as_dollars "$STEP4_SPEND_TOTAL") is below the $(format_micros_as_dollars "$MIN_SPEND_MICROS") threshold. Trying Step 5."
      echo
    fi
  fi

  # Step 5: PMax campaign-scoped retrieval
  if [ "$CAMPAIGNS_PMAX" -gt 0 ]; then
    echo "#### Step 5 — PMax campaign-scoped retrieval"
    STEP5_ROWS_TOTAL=0
    while IFS="$(printf '\t')" read -r id name ct; do
      [ "$ct" = "pmax" ] || continue
      RESOURCE="customers/$CID/campaigns/$id"
      echo "##### $name (PMax, ID: $id)"
      echo "###### campaign_search_term_view"
      run_query "$(query_pmax_search_term_view "$dc" "$RESOURCE")"; OUT=$QROWS
      ROWS=$(row_count "$OUT")
      echo "Rows: $ROWS"
      if [ "$ROWS" -gt 0 ]; then
        STEP5_ROWS_TOTAL=$((STEP5_ROWS_TOTAL + ROWS))
        PMAX_WITH_ROWS="${PMAX_WITH_ROWS:+$PMAX_WITH_ROWS, }$name"
        print_rows "$OUT"
      else
        PMAX_WITHOUT_ROWS="${PMAX_WITHOUT_ROWS:+$PMAX_WITHOUT_ROWS, }$name"
        echo "No rows."
      fi
      echo "###### campaign_search_term_insight"
      run_query "$(query_pmax_insight "$dc" "$id")"; INSIGHT=$QROWS
      INSIGHT_ROWS=$(row_count "$INSIGHT")
      echo "Insight rows: $INSIGHT_ROWS"
      if [ "$INSIGHT_ROWS" -gt 0 ]; then
        print_rows "$INSIGHT"
      else
        echo "No insight rows (common for newer PMax campaigns)."
      fi
      echo
    done <<EOF_PMAX
$CAMPAIGNS_CLASSIFIED
EOF_PMAX

    if [ "$STEP5_ROWS_TOTAL" -gt 0 ]; then
      RETRIEVAL_MODE="pmax-fallback"
      TOTAL_ROWS=$STEP5_ROWS_TOTAL
      VISIBILITY_NOTES="PMax rows are query text only — no per-term cost/CPA/conversion metrics. Spend thresholding applies only to classic search_term_view surfaces."
      break
    fi
  fi

  echo "No rows found for date range: $dc. Trying next window."
  echo
done <<EOF_CHAIN
$DATE_FALLBACK_CHAIN
EOF_CHAIN

# --- diagnostic summary ---

echo "---"
echo
echo "## Search Term Retrieval Diagnostics"
echo "- Customer ID: $CID"
echo "- Date range: $USED_DATE_CONDITION"
echo "- Retrieval mode: $RETRIEVAL_MODE"
echo "- Rows returned: $TOTAL_ROWS"
echo "- Campaigns probed: $CAMPAIGNS_TOTAL total, $CAMPAIGNS_SEARCH Search, $CAMPAIGNS_PMAX PMax, $CAMPAIGNS_OTHER other"
echo "- Search campaigns with rows: ${SEARCH_WITH_ROWS:-none}"
echo "- PMax campaigns with rows: ${PMAX_WITH_ROWS:-none}"
echo "- PMax campaigns without rows: ${PMAX_WITHOUT_ROWS:-none}"
echo "- Visibility notes: ${VISIBILITY_NOTES:-none}"
[ -z "$LAST_QUERY_ERROR" ] || echo "- Last query error: ${LAST_QUERY_ERROR}"
echo

case "$RETRIEVAL_MODE" in
  classic|classic-search-only)
    echo "## Operator Guidance"
    echo "Full per-term metrics available. All search-term-dependent skills can run at full confidence."
    ;;
  classic-campaign-scoped)
    echo "## Operator Guidance"
    echo "Per-term metrics available at campaign scope. Cross-campaign patterns may be incomplete."
    ;;
  pmax-fallback)
    echo "## Operator Guidance"
    echo "PMax query rows available as language signal. Per-term cost/CPA/conversion metrics are NOT available."
    echo "- Spend thresholding only applies to classic search_term_view surfaces."
    echo "- Negatives: only recommend for extremely obvious junk terms."
    echo "- Intent map: use rows for clustering, but performance profiling is unavailable."
    echo "- RSAs: use rows for buyer-language extraction only."
    echo "- Audit: mark search-term sections as 'PMax visibility-limited'."
    ;;
  limited)
    echo "## Operator Guidance"
    echo "Insufficient search-term visibility across all date ranges tried."
    echo "- Shift to campaign / asset-group / tracking analysis."
    echo "- Request a UI export from the Google Ads interface for exact waste attribution."
    echo "- Do not fabricate search-term conclusions from absent data."
    ;;
esac
