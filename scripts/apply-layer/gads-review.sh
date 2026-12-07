#!/usr/bin/env bash
# gads-review.sh — Operator review: parse a draft and show what's in it
#
# Sits between "read the draft markdown" and "run gads-apply.sh".
# Shows a clean, operator-facing summary with action counts, risk levels,
# and a recommendation on whether to proceed.
#
# Usage:
#   ./gads-review.sh <draft-file>          # Review a single draft
#   ./gads-review.sh --all                 # Review all pending drafts

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LIB_DIR="$SCRIPT_DIR/lib"

source "$LIB_DIR/config.sh"
source "$LIB_DIR/parse-draft.sh"



# ═══════════════════════════════════════════════════════════
# Parse arguments
# ═══════════════════════════════════════════════════════════
REVIEW_ALL=false
DRAFT_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --all)     REVIEW_ALL=true; shift ;;
    --workspace) GADS_WORKSPACE="${2:?}"; shift 2 ;;
    -h|--help)
      echo "Usage: gads-review.sh <draft-file> | --all"
      echo ""
      echo "Review a draft or all pending drafts without applying anything."
      echo "Shows action counts, risk levels, and a proceed/defer recommendation."
      exit 0
      ;;
    *)
      DRAFT_FILE="$1"; shift ;;
  esac
done

has_heading() {
  local file="$1"
  local heading="$2"
  grep -q "^${heading}\$" "$file"
}

review_checkbox_state() {
  local file="$1"
  local label="$2"

  awk -v label="$label" '
    index($0, "- [x] " label) == 1 || index($0, "- [X] " label) == 1 { print "done"; exit }
    index($0, "- [ ] " label) == 1 { print "pending"; exit }
  ' "$file"
}

review_value() {
  local file="$1"
  local label="$2"

  awk -v label="$label" '
    {
      prefix = "- **" label ":**"
      if (index($0, prefix) == 1) {
        value = substr($0, length(prefix) + 1)
        sub(/^[[:space:]]+/, "", value)
        print value
        exit
      }
    }
  ' "$file"
}

normalize_review_value() {
  local value="$1"

  case "$value" in
    ""|"____"|"approve | defer | reject")
      echo "pending"
      ;;
    *)
      echo "$value"
      ;;
  esac
}

render_review_checkbox() {
  local label="$1"
  local state="$2"

  case "$state" in
    done)
      echo -e "    ${GREEN}✓${NC} ${label}"
      ;;
    pending)
      echo -e "    ${DIM}○ ${label}${NC}"
      ;;
    *)
      echo -e "    ${YELLOW}! ${label} missing${NC}"
      ;;
  esac
}

# ═══════════════════════════════════════════════════════════
# Review a single draft
# ═══════════════════════════════════════════════════════════
review_draft() {
  local draft_file="$1"

  # Relative paths resolve against the current directory, then the workspace drafts dir.
  if [ ! -f "$draft_file" ] && [ -f "${GADS_WORKSPACE}/drafts/$(basename "$draft_file")" ]; then
    draft_file="${GADS_WORKSPACE}/drafts/$(basename "$draft_file")"
  fi

  if [ ! -f "$draft_file" ]; then
    echo -e "${RED}Draft not found: ${draft_file}${NC}"
    return 1
  fi

  local draft_name
  draft_name=$(basename "$draft_file")

  echo -e "${BOLD}═══════════════════════════════════════════════════════════${NC}"
  echo -e "${BOLD} Draft Review: ${draft_name}${NC}"
  echo -e "${BOLD}═══════════════════════════════════════════════════════════${NC}"
  echo ""

  # Parse the draft
  local parsed
  if ! parsed=$(parse_draft "$draft_file"); then
    echo -e "${RED}Could not parse draft (see errors above). A manifest must be fixed before it can be planned.${NC}"
    return 1
  fi

  local customer_id customer_name status action_count
  customer_id=$(echo "$parsed" | jq -r '.customer_id')
  customer_name=$(echo "$parsed" | jq -r '.customer_name')
  status=$(echo "$parsed" | jq -r '.status')
  action_count=$(echo "$parsed" | jq -r '.action_count')

  echo -e "  ${BOLD}Account:${NC}  ${customer_name} (${customer_id})"
  echo -e "  ${BOLD}Status:${NC}   ${status}"
  echo -e "  ${BOLD}Actions:${NC}  ${action_count}"
  echo ""

  # Count by type
  local neg_count pause_kw_count pause_ag_count
  neg_count=$(echo "$parsed" | jq '[.actions[] | select(.type == "ADD_NEGATIVE")] | length')
  pause_kw_count=$(echo "$parsed" | jq '[.actions[] | select(.type == "PAUSE_KEYWORD")] | length')
  pause_ag_count=$(echo "$parsed" | jq '[.actions[] | select(.type == "PAUSE_ADGROUP")] | length')

  echo -e "  ${CYAN}Action Breakdown:${NC}"
  [ "$neg_count" -gt 0 ] && echo -e "    📎 ${neg_count} negative keyword addition(s)  ${DIM}— Risk: Low${NC}"
  [ "$pause_kw_count" -gt 0 ] && echo -e "    ⏸️  ${pause_kw_count} keyword pause(s)              ${DIM}— Risk: Low${NC}"
  [ "$pause_ag_count" -gt 0 ] && echo -e "    ⏸️  ${pause_ag_count} ad group pause(s)             ${DIM}— Risk: Medium${NC}"
  echo ""

  # Show each action
  echo -e "  ${CYAN}Actions:${NC}"
  for i in $(seq 0 $((action_count - 1))); do
    local action action_type keyword match_type campaign adgroup reason
    action=$(echo "$parsed" | jq ".actions[$i]")
    action_type=$(echo "$action" | jq -r '.type')
    keyword=$(echo "$action" | jq -r '.keyword')
    match_type=$(echo "$action" | jq -r '.match_type')
    campaign=$(echo "$action" | jq -r '.campaign')
    adgroup=$(echo "$action" | jq -r '.adgroup // "-"')
    reason=$(echo "$action" | jq -r '.reason // ""')

    local icon=""
    case "$action_type" in
      ADD_NEGATIVE)    icon="📎" ;;
      PAUSE_KEYWORD)   icon="⏸️ " ;;
      PAUSE_ADGROUP)   icon="⏸️ " ;;
    esac

    printf "    %s %-3d %-16s \"%-25s [%s]\n" "$icon" "$((i + 1))" "$action_type" "${keyword}\"" "$match_type"
    echo "          Campaign: ${campaign:-?}$( [ "$adgroup" != "-" ] && [ "$adgroup" != "null" ] && printf ' / Ad group: %s' "$adgroup")"
    if [ -n "$reason" ] && [ "$reason" != "null" ]; then
      echo -e "          ${DIM}${reason:0:80}${NC}"
    fi
  done
  echo ""

  # Extract section metadata from the draft file
  local evidence_preview confidence deps
  local evidence_checked collateral_checked dependencies_checked
  local decision decision_reason reviewed_by reviewed_on applied_on notes
  local -a missing_sections=()

  evidence_preview=$(gads_heading_body_line "$draft_file" "## Evidence" | head -c 100)
  confidence=$(gads_heading_body_line "$draft_file" "## Confidence" | head -c 80)
  deps=$(gads_heading_body_line "$draft_file" "## Dependencies" | head -c 120)

  [ -n "$evidence_preview" ] || missing_sections+=("## Evidence")
  [ -n "$confidence" ] || missing_sections+=("## Confidence")
  [ -n "$deps" ] || missing_sections+=("## Dependencies")
  has_heading "$draft_file" "## Review" || missing_sections+=("## Review")

  evidence_checked=$(review_checkbox_state "$draft_file" "Evidence checked")
  collateral_checked=$(review_checkbox_state "$draft_file" "Collateral risk checked")
  dependencies_checked=$(review_checkbox_state "$draft_file" "Dependencies checked")
  decision=$(normalize_review_value "$(review_value "$draft_file" "Decision")")
  decision_reason=$(normalize_review_value "$(review_value "$draft_file" "Decision reason")")
  reviewed_by=$(normalize_review_value "$(review_value "$draft_file" "Reviewed by")")
  reviewed_on=$(normalize_review_value "$(review_value "$draft_file" "Reviewed on")")
  applied_on=$(normalize_review_value "$(review_value "$draft_file" "Applied on")")
  notes=$(normalize_review_value "$(review_value "$draft_file" "Notes")")

  if [ -n "$evidence_preview" ]; then
    echo -e "  ${CYAN}Evidence:${NC} ${evidence_preview}"
    echo ""
  fi

  if [ -n "$confidence" ]; then
    echo -e "  ${CYAN}Confidence:${NC} ${confidence}"
    echo ""
  fi

  if [ -n "$deps" ]; then
    echo -e "  ${CYAN}Dependencies:${NC} ${deps}"
    echo ""
  fi

  echo -e "  ${CYAN}Review Metadata:${NC}"
  render_review_checkbox "Evidence checked" "$evidence_checked"
  render_review_checkbox "Collateral risk checked" "$collateral_checked"
  render_review_checkbox "Dependencies checked" "$dependencies_checked"
  echo -e "    Decision: ${decision}"
  echo -e "    Decision reason: ${decision_reason}"
  echo -e "    Reviewed by: ${reviewed_by}"
  echo -e "    Reviewed on: ${reviewed_on}"
  echo -e "    Applied on: ${applied_on}"
  echo -e "    Notes: ${notes}"
  echo ""

  if [ "${#missing_sections[@]}" -gt 0 ]; then
    echo -e "  ${YELLOW}Completeness Checks:${NC}"
    for section in "${missing_sections[@]}"; do
      echo -e "    ${YELLOW}! Missing or empty ${section}${NC}"
    done
    echo ""
  fi

  # Recommendation
  echo -e "  ${CYAN}Assessment:${NC}"

  local risk_level="LOW"
  [ "$pause_ag_count" -gt 0 ] && risk_level="MEDIUM"

  case "$risk_level" in
    LOW)
      echo -e "    ${GREEN}✅ Low risk — all actions are easily reversible${NC}"
      echo -e "    ${GREEN}   Recommendation: safe to apply${NC}"
      ;;
    MEDIUM)
      echo -e "    ${YELLOW}⚠️  Medium risk — ad group pauses affect multiple keywords${NC}"
      echo -e "    ${YELLOW}   Recommendation: review each ad group pause carefully${NC}"
      ;;
  esac

  echo ""
  local unparseable mode
  mode=$(echo "$parsed" | jq -r '.mode')
  unparseable=$(echo "$parsed" | jq -r '(.unparseable // [])[] | "    ! \(.type) \"\(.keyword)\": \(.parse_error)"')
  if [ -n "$unparseable" ]; then
    echo -e "  ${YELLOW}Unparseable actions (never applied):${NC}"
    echo "$unparseable"
    echo ""
  fi
  if [ "$mode" = "legacy" ]; then
    echo -e "  ${YELLOW}No ## Apply Manifest: this draft cannot be applied until you run${NC}"
    echo -e "  ${DIM}  gads-apply.sh convert ${draft_file}${NC}"
  else
    echo -e "  ${DIM}To plan (dry run + confirm code):  gads-apply.sh plan ${draft_file}${NC}"
  fi
  echo ""
}

# ═══════════════════════════════════════════════════════════
# Review all pending drafts
# ═══════════════════════════════════════════════════════════
review_all() {
  echo -e "${BOLD}═══════════════════════════════════════════════════════════${NC}"
  echo -e "${BOLD} Review All Pending Drafts${NC}"
  echo -e "${BOLD}═══════════════════════════════════════════════════════════${NC}"
  echo ""

  local found=0

  while IFS= read -r -d '' draft_file; do
    local draft_name
    draft_name=$(basename "$draft_file")
    [[ "$draft_name" == _* ]] && continue

    local status
    status=$(awk 'index($0, "Status: ") == 1 { print substr($0, 9); exit }' "$draft_file")
    [ -z "$status" ] && status="unknown"
    if [ "$status" = "proposed" ] || [ "$status" = "approved" ]; then
      found=$((found + 1))
      review_draft "$draft_file"
    fi
  done < <(find "$DRAFTS_DIR" -name "*.md" -print0 2>/dev/null | sort -z)

  if [ "$found" -eq 0 ]; then
    echo -e "  ${DIM}No pending drafts found.${NC}"
    echo ""
  else
    echo -e "${BOLD}═══════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD} Total: ${found} pending draft(s)${NC}"
    echo -e "${BOLD}═══════════════════════════════════════════════════════════${NC}"
  fi
}

# ═══════════════════════════════════════════════════════════
# Dispatch
# ═══════════════════════════════════════════════════════════
if $REVIEW_ALL; then
  gads_workspace_or_exit0
  DRAFTS_DIR="${GADS_WORKSPACE}/drafts"
  review_all
elif [ -n "$DRAFT_FILE" ]; then
  gads_resolve_workspace
  review_draft "$DRAFT_FILE"
else
  echo "Usage: gads-review.sh <draft-file> | --all"
  exit 1
fi
