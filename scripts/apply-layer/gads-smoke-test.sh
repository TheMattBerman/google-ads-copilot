#!/usr/bin/env bash
# gads-smoke-test.sh — owner-run, end-to-end LIVE write-cycle check.
#
#   gads-smoke-test.sh --live negative --customer <CID> --campaign-id <ID> [--workspace DIR]
#   gads-smoke-test.sh --live budget   --customer <CID> --campaign-id <ID> [--workspace DIR]
#
# negative: add an EXACT campaign negative "_gads_copilot_smoke_test" → verify →
#           remove → verify removal.
# budget:   lower a non-shared campaign budget by min(5%, 1 currency unit) →
#           verify → restore → verify (held for well under 60 s).
#
# Safety: requires --live, an explicit customer and campaign id (no auto-pick),
# and a confirmation typed as the customer ID on the terminal (/dev/tty, never
# stdin). Refuses when GADS_READ_ONLY=1. After the first successful mutation a
# trap restores the account (removes the negative / restores the budget),
# verifies, and logs — on success, failure, or Ctrl-C. Every run is logged to
# workspace/ads/audit-trail/.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/plan.sh
source "$SCRIPT_DIR/lib/plan.sh"

TEST_KEYWORD="_gads_copilot_smoke_test"
LIVE=false MODE="" CUSTOMER_ID="" CAMPAIGN_ID=""

usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --live) LIVE=true; shift ;;
    --customer) CUSTOMER_ID="$(gads_normalize_cid "${2:-}")"; shift 2 ;;
    --campaign-id) CAMPAIGN_ID="${2:-}"; shift 2 ;;
    --workspace) export GADS_WORKSPACE="${2:?}"; shift 2 ;;
    negative|budget) MODE="$1"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

$LIVE || gads_die 2 "This test changes a LIVE account. Re-run with --live (see --help)."
gads_refuse_if_read_only
[ -n "$MODE" ] || gads_die 2 "Choose a mode: negative or budget."
printf '%s' "$CUSTOMER_ID" | grep -Eq '^[0-9]{10}$' || gads_die 2 "--customer must be a 10-digit customer ID."
printf '%s' "$CAMPAIGN_ID" | grep -Eq '^[0-9]+$' || gads_die 2 "--campaign-id must be a numeric campaign id (no auto-pick)."
gads_have_tty || gads_die 2 "No interactive terminal: the smoke test needs a typed confirmation on /dev/tty (stdin is never read)."
gads_require_workspace

echo "Google Ads Copilot — LIVE write-cycle smoke test (API ${GADS_API_VERSION})"
echo "  Mode: ${MODE}  Customer: ${CUSTOMER_ID}  Campaign id: ${CAMPAIGN_ID}"
ANSWER=$(gads_read_tty "This will make a temporary LIVE change. Type the customer ID (${CUSTOMER_ID}) to proceed: ")
[ "$(gads_normalize_cid "$ANSWER")" = "$CUSTOMER_ID" ] || { echo "Cancelled. Nothing was changed."; exit 1; }

ROWS=$(gaql_search "$CUSTOMER_ID" "SELECT campaign.id, campaign.name, campaign_budget.resource_name, campaign_budget.amount_micros, campaign_budget.explicitly_shared FROM campaign WHERE campaign.id = ${CAMPAIGN_ID} AND campaign.status != 'REMOVED'") || gads_die 1 "Campaign lookup failed."
[ "$(printf '%s' "$ROWS" | jq 'length')" -eq 1 ] || gads_die 1 "Campaign ${CAMPAIGN_ID} not found."
CAMPAIGN_NAME=$(printf '%s' "$ROWS" | jq -r '.[0].campaign.name')

audit_session_start "Smoke Test" "gads-smoke-test.sh ${MODE}" "$CUSTOMER_ID" "$CAMPAIGN_NAME" 1 "-"
STEP=0
log() { STEP=$((STEP + 1)); audit_log_row "$STEP" "$1" "Campaign: ${CAMPAIGN_NAME}" "$2" "$3" "-"; echo "  [$STEP] $1 — $2: $3"; }

RESTORE_KIND="" RESTORE_RN="" RESTORE_MICROS="" RESULT="failed"

restore() {
  local rc=$?
  trap - EXIT INT TERM
  case "$RESTORE_KIND" in
    negative)
      local r s
      r=$(gads_mutate "$CUSTOMER_ID" "$(gads_op_remove campaignCriteria:mutate "$RESTORE_RN")" 0) || true
      s=$(gads_read_state "$CUSTOMER_ID" "$(jq -n -c --arg rn "$RESTORE_RN" '{kind: "criterion", resource: "campaign_criterion", resource_name: $rn}')" || echo '{}')
      if [ "$(printf '%s' "$s" | jq -r '.negative_exists')" = "false" ]; then
        log "RESTORE remove test negative" "$RESTORE_RN" "restored + verified"
      else
        log "RESTORE remove test negative" "$RESTORE_RN" "RESTORE NOT VERIFIED — remove it by hand: $(printf '%s' "$r" | jq -r '.error')"
        rc=1
      fi
      ;;
    budget)
      local r s
      r=$(gads_mutate "$CUSTOMER_ID" "$(gads_op_set_budget "$RESTORE_RN" "$RESTORE_MICROS")" 0) || true
      s=$(gads_read_state "$CUSTOMER_ID" "$(jq -n -c --arg rn "$RESTORE_RN" '{kind: "budget", resource_name: $rn}')" || echo '{}')
      if [ "$(printf '%s' "$s" | jq -r '.amount_micros')" = "$RESTORE_MICROS" ]; then
        log "RESTORE budget" "${RESTORE_MICROS} micros" "restored + verified"
      else
        log "RESTORE budget" "${RESTORE_MICROS} micros" "RESTORE NOT VERIFIED — set it back by hand: $(printf '%s' "$r" | jq -r '.error')"
        rc=1
      fi
      ;;
  esac
  [ "$rc" -eq 0 ] && [ "$RESULT" = "passed" ] || RESULT="failed"
  audit_session_end "- **Smoke test:** ${MODE} ${RESULT}"
  echo "Smoke test ${MODE}: ${RESULT}. Logged to ${_SESSION_FILE}"
  exit "$rc"
}

if [ "$MODE" = "negative" ]; then
  r=$(gads_mutate "$CUSTOMER_ID" "$(gads_op_add_negative_campaign "$CUSTOMER_ID" "$CAMPAIGN_ID" "$TEST_KEYWORD" EXACT)" 0)
  if [ "$(printf '%s' "$r" | jq -r '.success')" != "true" ]; then
    log "ADD test negative" "\"${TEST_KEYWORD}\" [EXACT]" "failed: $(printf '%s' "$r" | jq -r '.error')"
    audit_session_end "- **Smoke test:** negative failed"; exit 1
  fi
  RESTORE_RN=$(printf '%s' "$r" | jq -r '.resource_name'); RESTORE_KIND=negative
  trap restore EXIT INT TERM
  log "ADD test negative" "$RESTORE_RN" "applied"
  s=$(gads_read_state "$CUSTOMER_ID" "$(jq -n -c --arg rn "$RESTORE_RN" '{kind: "criterion", resource: "campaign_criterion", resource_name: $rn}')")
  if [ "$(printf '%s' "$s" | jq -r '.negative_exists')" != "true" ]; then
    log "VERIFY test negative" "$RESTORE_RN" "not found"; exit 1
  fi
  log "VERIFY test negative" "$RESTORE_RN" "verified"
  RESULT=passed
  exit 0   # trap removes the negative and verifies the removal
fi

# budget mode
BUDGET_RN=$(printf '%s' "$ROWS" | jq -r '.[0].campaignBudget.resourceName // ""')
CURRENT=$(printf '%s' "$ROWS" | jq -r '(.[0].campaignBudget.amountMicros // "0") | tonumber')
SHARED=$(printf '%s' "$ROWS" | jq -r '.[0].campaignBudget.explicitlyShared // false')
[ -n "$BUDGET_RN" ] || gads_die 1 "Campaign has no budget."
[ "$SHARED" != "true" ] || gads_die 1 "Shared budgets are out of scope for the smoke test."
DELTA=$(( CURRENT * 5 / 100 ))
[ "$DELTA" -gt 1000000 ] && DELTA=1000000
TEST_MICROS=$(( (CURRENT - DELTA) / 10000 * 10000 ))
[ "$DELTA" -gt 0 ] && [ "$TEST_MICROS" -gt 0 ] && [ "$TEST_MICROS" -lt "$CURRENT" ] || gads_die 1 "Budget too small for a safe smoke test."

r=$(gads_mutate "$CUSTOMER_ID" "$(gads_op_set_budget "$BUDGET_RN" "$TEST_MICROS")" 0)
if [ "$(printf '%s' "$r" | jq -r '.success')" != "true" ]; then
  log "LOWER budget" "${CURRENT} -> ${TEST_MICROS}" "failed: $(printf '%s' "$r" | jq -r '.error')"
  audit_session_end "- **Smoke test:** budget failed"; exit 1
fi
RESTORE_KIND=budget RESTORE_RN="$BUDGET_RN" RESTORE_MICROS="$CURRENT"
trap restore EXIT INT TERM
log "LOWER budget" "${CURRENT} -> ${TEST_MICROS} micros" "applied"
s=$(gads_read_state "$CUSTOMER_ID" "$(jq -n -c --arg rn "$BUDGET_RN" '{kind: "budget", resource_name: $rn}')")
if [ "$(printf '%s' "$s" | jq -r '.amount_micros')" != "$TEST_MICROS" ]; then
  log "VERIFY lowered budget" "expected ${TEST_MICROS}" "mismatch: got $(printf '%s' "$s" | jq -r '.amount_micros')"
  exit 1   # trap restores the original budget
fi
log "VERIFY lowered budget" "${TEST_MICROS} micros" "verified"
RESULT=passed
exit 0     # trap restores the original budget and verifies
