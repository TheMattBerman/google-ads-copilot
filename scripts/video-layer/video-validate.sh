#!/usr/bin/env bash
# video-validate.sh — Validate a Video campaign plan against schema + live account
#
# Three validation levels (runs in order, stops on failure):
#   1. LOCAL  — JSON schema checks (no network)
#   2. READ   — Account exists, videos resolve, audiences exist
#   3. API    — validateOnly mutation probes (expected to fail for VIDEO)
#
# Usage:
#   ./video-validate.sh <plan.json>                  # All three levels
#   ./video-validate.sh <plan.json> --local-only     # Schema check only
#   ./video-validate.sh <plan.json> --read-only      # Schema + read checks
#
# This script NEVER creates, updates, or enables anything.
# validateOnly probes are the closest it gets to a write, and those
# are explicitly documented to fail for VIDEO resources (MUTATE_NOT_ALLOWED).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

source "${SCRIPT_DIR}/lib/validate-plan.sh"
source "${SCRIPT_DIR}/lib/video-api.sh"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

PLAN_FILE="${1:-}"
MODE="${2:---all}"

if [ -z "$PLAN_FILE" ]; then
  echo "Usage: $0 <plan.json> [--local-only|--read-only|--all]"
  echo ""
  echo "Validation levels:"
  echo "  --local-only  JSON schema validation only (no network)"
  echo "  --read-only   Schema + read-only account checks"
  echo "  --all         Schema + read + validateOnly API probes (default)"
  exit 1
fi

case "$MODE" in
  --local-only|--read-only|--all) ;;
  *)
    echo "ERROR: Unknown mode: ${MODE}" >&2
    echo "Usage: $0 <plan.json> [--local-only|--read-only|--all]" >&2
    exit 1
    ;;
esac

echo -e "${BOLD}================================================================${NC}"
echo -e "${BOLD} Video Campaign Plan Validator${NC}"
echo -e "${BOLD} API Version: ${GADS_API_VERSION}${NC}"
echo -e "${BOLD}================================================================${NC}"
echo ""

# ─── Level 1: Local schema validation ─────────────────────────────

echo -e "${BLUE}Level 1: Local Schema Validation${NC}"
echo ""

if validate_video_plan "$PLAN_FILE"; then
  echo -e "  ${GREEN}PASS${NC} — Plan schema is valid"
else
  echo -e "  ${RED}FAIL${NC} — Fix schema errors above before proceeding"
  exit 1
fi

# Print plan summary
CUSTOMER_ID=$(jq -r '.customer_id' "$PLAN_FILE")
CUSTOMER_NAME=$(jq -r '.customer_name // "unknown"' "$PLAN_FILE")
CAMPAIGN_COUNT=$(jq '.campaigns | length' "$PLAN_FILE")

echo ""
echo "  Plan summary:"
echo "    Customer:   ${CUSTOMER_NAME} (${CUSTOMER_ID})"
echo "    Campaigns:  ${CAMPAIGN_COUNT}"

local_i=0
while [ "$local_i" -lt "$CAMPAIGN_COUNT" ]; do
  local_name=$(jq -r ".campaigns[$local_i].name" "$PLAN_FILE")
  local_budget=$(jq -r ".campaigns[$local_i].daily_budget_usd" "$PLAN_FILE")
  local_status=$(jq -r ".campaigns[$local_i].status" "$PLAN_FILE")
  echo "    [$((local_i+1))] ${local_name} — \$${local_budget}/day — ${local_status}"
  local_i=$((local_i + 1))
done

echo ""

if [ "$MODE" = "--local-only" ]; then
  echo -e "${GREEN}Local validation complete. No network calls made.${NC}"
  exit 0
fi

# ─── Level 2: Read-only account checks ────────────────────────────

echo -e "${BLUE}Level 2: Read-Only Account Checks${NC}"
echo ""

read_errors=0

echo -n "  Acquiring token... "
ACCESS_TOKEN=$(get_access_token)
echo -e "${GREEN}OK${NC}"

# Check account exists
echo -n "  Account readable... "
account_info=$(video_check_account "$CUSTOMER_ID")
acct_name="${account_info%%|*}"
rest="${account_info#*|}"
acct_currency="${rest%%|*}"
acct_tz="${rest#*|}"
echo -e "${GREEN}OK${NC} — ${acct_name} (${acct_currency}, ${acct_tz})"

# Check videos resolve via YouTube oEmbed
echo "  Video URL checks:"
vid_i=0
while [ "$vid_i" -lt "$CAMPAIGN_COUNT" ]; do
  vid_url=$(jq -r ".campaigns[$vid_i].video_url" "$PLAN_FILE")
  vid_name=$(jq -r ".campaigns[$vid_i].name" "$PLAN_FILE")
  echo -n "    [${vid_name}] ${vid_url} ... "

  oembed_result=$(curl -s "https://www.youtube.com/oembed?url=${vid_url}&format=json" 2>/dev/null)
  oembed_title=$(echo "$oembed_result" | jq -r '.title // empty' 2>/dev/null)

  if [ -n "$oembed_title" ]; then
    echo -e "${GREEN}OK${NC} — ${oembed_title}"
  else
    echo -e "${RED}FAIL${NC} — Video not public or URL invalid"
    read_errors=$((read_errors + 1))
  fi
  vid_i=$((vid_i + 1))
done

# Check user lists referenced in plan
echo "  Audience list checks:"
list_i=0
while [ "$list_i" -lt "$CAMPAIGN_COUNT" ]; do
  camp_name=$(jq -r ".campaigns[$list_i].name" "$PLAN_FILE")
  list_count=$(jq ".campaigns[$list_i].audience_user_lists // [] | length" "$PLAN_FILE")

  if [ "$list_count" -eq 0 ]; then
    echo "    [${camp_name}] No user lists referenced (using custom segments only)"
  else
    list_j=0
    while [ "$list_j" -lt "$list_count" ]; do
      list_id=$(jq -r ".campaigns[$list_i].audience_user_lists[$list_j].list_id" "$PLAN_FILE")
      list_name=$(jq -r ".campaigns[$list_i].audience_user_lists[$list_j].name" "$PLAN_FILE")
      echo -n "    [${camp_name}] List '${list_name}' (${list_id}) ... "

      # Query the specific user list
      list_result=$(_video_gaql "$CUSTOMER_ID" \
        "SELECT user_list.id, user_list.name, user_list.membership_status, user_list.size_for_search FROM user_list WHERE user_list.id = ${list_id}")
      found_status=$(echo "$list_result" | jq -r '.[0].results[0].userList.membershipStatus // empty' 2>/dev/null)
      found_size=$(echo "$list_result" | jq -r '.[0].results[0].userList.sizeForSearch // empty' 2>/dev/null)

      if [ -z "$found_status" ]; then
        echo -e "${RED}NOT FOUND${NC}"
        read_errors=$((read_errors + 1))
      elif [ "$found_status" = "OPEN" ]; then
        echo -e "${GREEN}OK${NC} — OPEN, search size: ${found_size}"
      else
        echo -e "${YELLOW}WARN${NC} — status: ${found_status}, search size: ${found_size}"
        read_errors=$((read_errors + 1))
      fi
      list_j=$((list_j + 1))
    done
  fi
  list_i=$((list_i + 1))
done

# Check for existing VIDEO campaigns (context awareness)
echo "  Existing VIDEO campaigns in account:"
existing=$(video_list_campaigns "$CUSTOMER_ID")
existing_count=$(echo "$existing" | jq '[.[].results // [] | length] | add // 0' 2>/dev/null)
if [ "$existing_count" -eq 0 ]; then
  echo "    None found"
else
  echo "$existing" | jq -r '.[].results[]? | "    - \(.campaign.name) [ID: \(.campaign.id)] [\(.campaign.status)]"' 2>/dev/null
fi

# Check for existing custom audiences
echo "  Existing custom audiences in account:"
custom_aud=$(video_list_custom_audiences "$CUSTOMER_ID")
custom_count=$(echo "$custom_aud" | jq '[.[].results // [] | length] | add // 0' 2>/dev/null)
if [ "$custom_count" -eq 0 ]; then
  echo "    None found — custom segments in plan must be created during build"
else
  echo "$custom_aud" | jq -r '.[].results[]? | "    - \(.customAudience.name) [ID: \(.customAudience.id)] [\(.customAudience.status)]"' 2>/dev/null
fi

echo ""

if [ "$read_errors" -gt 0 ]; then
  echo -e "${RED}Read-only validation failed with ${read_errors} blocking issue(s).${NC}"
  echo -e "${RED}Fix videos/audiences before using this as a build spec.${NC}"
  exit 1
fi

if [ "$MODE" = "--read-only" ]; then
  echo -e "${GREEN}Read-only validation complete. No mutations attempted.${NC}"
  exit 0
fi

# ─── Level 3: validateOnly API probes ─────────────────────────────

echo -e "${BLUE}Level 3: validateOnly API Probes${NC}"
echo ""
echo -e "  ${YELLOW}NOTE: VIDEO resources are expected to return MUTATE_NOT_ALLOWED.${NC}"
echo -e "  ${YELLOW}This is a known Google Ads API limitation, not a script bug.${NC}"
echo ""

# Find an existing VIDEO campaign/ad group for targeting probes.
# This mirrors the observed VIDEO targeting failure mode without creating anything.
existing_video_campaign_id=$(video_list_campaigns "$CUSTOMER_ID" | jq -r '.[].results[]?.campaign.id' 2>/dev/null | head -1)
existing_video_adgroup_id=""
if [ -n "$existing_video_campaign_id" ]; then
  existing_video_adgroup_id=$(_video_gaql "$CUSTOMER_ID" \
    "SELECT ad_group.id FROM ad_group WHERE campaign.id = ${existing_video_campaign_id} AND ad_group.status != 'REMOVED' LIMIT 1" \
    | jq -r '.[].results[]?.adGroup.id' 2>/dev/null | head -1)
fi

probe1_result="SKIPPED"
probe2_result="SKIPPED"
probe3_result="SKIPPED"

if [ -z "$existing_video_campaign_id" ]; then
  echo -e "  ${YELLOW}SKIP${NC} — No existing VIDEO campaign found for validateOnly targeting probes."
else
  echo "  Existing VIDEO campaign probe target: ${existing_video_campaign_id}"

  # Probe 1: Campaign criterion (US geo targeting, validateOnly) against existing VIDEO campaign
  echo -n "  Probe: campaignCriteria:mutate (US geo targeting on existing VIDEO campaign, validateOnly) ... "
  geo_payload=$(jq -n --arg cid "$CUSTOMER_ID" --arg camp_id "$existing_video_campaign_id" '{
    operations: [{
      create: {
        campaign: ("customers/" + $cid + "/campaigns/" + $camp_id),
        location: { geoTargetConstant: "geoTargetConstants/2840" }
      }
    }]
  }')
  probe1_result=$(video_validate_only "$CUSTOMER_ID" "campaignCriteria:mutate" "$geo_payload" "geo targeting" || true)
  if [ "$probe1_result" = "OK" ]; then
    echo -e "${GREEN}ACCEPTED${NC}"
  elif [ "$probe1_result" = "MUTATE_NOT_ALLOWED" ]; then
    echo -e "${YELLOW}MUTATE_NOT_ALLOWED${NC} (known VIDEO limitation)"
  else
    echo -e "${RED}${probe1_result}${NC}"
  fi

  # Probe 2: Campaign criterion (English language targeting, validateOnly) against existing VIDEO campaign
  echo -n "  Probe: campaignCriteria:mutate (English language on existing VIDEO campaign, validateOnly) ... "
  lang_payload=$(jq -n --arg cid "$CUSTOMER_ID" --arg camp_id "$existing_video_campaign_id" '{
    operations: [{
      create: {
        campaign: ("customers/" + $cid + "/campaigns/" + $camp_id),
        language: { languageConstant: "languageConstants/1000" }
      }
    }]
  }')
  probe2_result=$(video_validate_only "$CUSTOMER_ID" "campaignCriteria:mutate" "$lang_payload" "language targeting" || true)
  if [ "$probe2_result" = "OK" ]; then
    echo -e "${GREEN}ACCEPTED${NC}"
  elif [ "$probe2_result" = "MUTATE_NOT_ALLOWED" ]; then
    echo -e "${YELLOW}MUTATE_NOT_ALLOWED${NC} (known VIDEO limitation)"
  else
    echo -e "${RED}${probe2_result}${NC}"
  fi

  if [ -z "$existing_video_adgroup_id" ]; then
    echo -e "  ${YELLOW}SKIP${NC} — No existing VIDEO ad group found for user-list targeting probe."
  else
    echo "  Existing VIDEO ad group probe target: ${existing_video_adgroup_id}"

    probe_user_list_id=$(jq -r '[.campaigns[].audience_user_lists[]?.list_id][0] // empty' "$PLAN_FILE")
    if [ -z "$probe_user_list_id" ]; then
      probe3_result="SKIPPED"
      echo -e "  ${YELLOW}SKIP${NC} — No user list in plan for ad-group targeting probe."
    else
      # Probe 3: Ad group criterion (user list targeting, validateOnly) against existing VIDEO ad group
      echo -n "  Probe: adGroupCriteria:mutate (user list ${probe_user_list_id} on existing VIDEO ad group, validateOnly) ... "
      criterion_payload=$(jq -n --arg cid "$CUSTOMER_ID" --arg ag_id "$existing_video_adgroup_id" --arg list_id "$probe_user_list_id" '{
        operations: [{
          create: {
            adGroup: ("customers/" + $cid + "/adGroups/" + $ag_id),
            userList: { userList: ("customers/" + $cid + "/userLists/" + $list_id) }
          }
        }]
      }')
      probe3_result=$(video_validate_only "$CUSTOMER_ID" "adGroupCriteria:mutate" "$criterion_payload" "user list targeting" || true)
      if [ "$probe3_result" = "OK" ]; then
        echo -e "${GREEN}ACCEPTED${NC}"
      elif [ "$probe3_result" = "MUTATE_NOT_ALLOWED" ]; then
        echo -e "${YELLOW}MUTATE_NOT_ALLOWED${NC} (known VIDEO limitation)"
      else
        echo -e "${RED}${probe3_result}${NC}"
      fi
    fi
  fi
fi

# ─── Summary ──────────────────────────────────────────────────────

echo -e "${BOLD}================================================================${NC}"
echo -e "${BOLD} Validation Summary${NC}"
echo -e "${BOLD}================================================================${NC}"
echo ""
echo "  Level 1 (Schema):     PASS"
echo "  Level 2 (Read-only):  PASS"
echo -n "  Level 3 (API):        "

# Count how many probes hit MUTATE_NOT_ALLOWED
blocked=0
skipped=0
api_errors=0
for r in "$probe1_result" "$probe2_result" "$probe3_result"; do
  if [ "$r" = "MUTATE_NOT_ALLOWED" ]; then
    blocked=$((blocked + 1))
  elif [ "$r" = "SKIPPED" ]; then
    skipped=$((skipped + 1))
  elif [ "$r" != "OK" ]; then
    api_errors=$((api_errors + 1))
  fi
done

if [ "$api_errors" -gt 0 ]; then
  echo -e "${RED}${api_errors}/3 probes errored${NC}"
  echo ""
  echo -e "  ${RED}API probe errors are not accepted as validation.${NC}"
  echo -e "  ${RED}Fix the probe/request before using this as a build spec.${NC}"
  exit 1
elif [ "$blocked" -gt 0 ]; then
  echo -e "${YELLOW}${blocked}/3 probes blocked by MUTATE_NOT_ALLOWED${NC}"
  echo ""
  echo -e "  ${YELLOW}VIDEO campaign targeting mutations are blocked by this Google Ads API path.${NC}"
  echo -e "  ${YELLOW}This is expected. Use Google Ads UI or Editor for final build.${NC}"
  echo -e "  ${YELLOW}This plan file serves as the verified build specification.${NC}"
elif [ "$skipped" -gt 0 ]; then
  echo -e "${YELLOW}${skipped}/3 probes skipped${NC}"
  echo ""
  echo -e "  ${YELLOW}No existing VIDEO campaign/ad group was available for live validateOnly targeting probes.${NC}"
  echo -e "  ${YELLOW}Read-only checks passed, but API targeting limitation was not reproduced in this account.${NC}"
else
  echo -e "${GREEN}All probes accepted${NC}"
fi

echo ""
echo "  Recommended next steps:"
echo "    1. Open Google Ads UI for CID ${CUSTOMER_ID}"
echo "    2. Create campaigns PAUSED using this plan as spec"
echo "    3. Verify settings match plan before enabling"
echo "    4. Screenshot final settings for audit trail"
echo ""

# Check if plan documents the API limitation
has_limitation=$(jq -r '.api_limitations.validate_only_blocked // false' "$PLAN_FILE")
if [ "$has_limitation" = "true" ]; then
  echo -e "  ${GREEN}Plan already documents the API limitation. Good.${NC}"
else
  echo -e "  ${YELLOW}Consider adding api_limitations to plan to document this blocker.${NC}"
fi

echo ""
echo -e "${GREEN}Validation complete. No mutations were made.${NC}"
