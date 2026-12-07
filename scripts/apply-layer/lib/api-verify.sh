#!/usr/bin/env bash
# api-verify.sh — lookups (name → id) and live-state reads via GAQL.
#
# Every function checks the HTTP envelope (through gaql_search). On a non-2xx
# response it prints the error summary to stderr and returns 1 — an API error
# is never reported as "not found". Lookups ignore REMOVED entities and return
# every match so callers can refuse ambiguous names.
#
#   lookup_campaign CID NAME              → {"count":N,"rows":[{campaign_id,campaign_resource_name,budget_resource_name,amount_micros,explicitly_shared,status}]}
#   lookup_adgroup CID CAMPAIGN_ID NAME   → {"count":N,"rows":[{adgroup_id,adgroup_resource_name,status}]}
#   lookup_keyword CID ADGROUP_ID TEXT MATCH → {"count":N,"rows":[{resource_name,criterion_id,status}]}
#   gads_read_state CID STATE_REF_JSON    → state JSON (see below)
#
# State refs (stored in plans and reversal records):
#   {"kind":"negative_campaign","campaign_id":..,"text":..,"match_type":..} → {"negative_exists":bool,"resource_name":..}
#   {"kind":"negative_adgroup","adgroup_id":..,"text":..,"match_type":..}   → {"negative_exists":bool,"resource_name":..}
#   {"kind":"criterion","resource":"campaign_criterion|ad_group_criterion","resource_name":..} → {"negative_exists":bool}
#   {"kind":"keyword","resource_name":..}  → {"status":"ENABLED|PAUSED|MISSING"}
#   {"kind":"adgroup","resource_name":..}  → {"status":"ENABLED|PAUSED|MISSING"}
#   {"kind":"budget","resource_name":..}   → {"amount_micros":N|null,"explicitly_shared":bool}

if [ -n "${_GADS_VERIFY_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_GADS_VERIFY_LOADED=1

# shellcheck source=../../lib/gaql.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../lib/gaql.sh"

_q() { gads_gaql_escape "$1"; }

lookup_campaign() {
  local cid="$1" name="$2" rows
  rows=$(gaql_search "$cid" "SELECT campaign.id, campaign.name, campaign.status, campaign_budget.resource_name, campaign_budget.amount_micros, campaign_budget.explicitly_shared FROM campaign WHERE campaign.name = '$(_q "$name")' AND campaign.status != 'REMOVED'") || return $?
  printf '%s' "$rows" | jq -c --arg cid "$cid" '{count: length, rows: map({
      campaign_id: (.campaign.id | tostring),
      campaign_resource_name: ("customers/" + $cid + "/campaigns/" + (.campaign.id | tostring)),
      status: (.campaign.status // ""),
      budget_resource_name: (.campaignBudget.resourceName // ""),
      amount_micros: ((.campaignBudget.amountMicros // "0") | tonumber),
      explicitly_shared: (.campaignBudget.explicitlyShared // false)
    })}'
}

lookup_adgroup() {
  local cid="$1" campaign_id="$2" name="$3" rows
  rows=$(gaql_search "$cid" "SELECT ad_group.id, ad_group.resource_name, ad_group.name, ad_group.status FROM ad_group WHERE campaign.id = ${campaign_id} AND ad_group.name = '$(_q "$name")' AND ad_group.status != 'REMOVED'") || return $?
  printf '%s' "$rows" | jq -c --arg cid "$cid" '{count: length, rows: map({
      adgroup_id: (.adGroup.id | tostring),
      adgroup_resource_name: (.adGroup.resourceName // ("customers/" + $cid + "/adGroups/" + (.adGroup.id | tostring))),
      status: (.adGroup.status // "")
    })}'
}

lookup_keyword() {
  local cid="$1" adgroup_id="$2" text="$3" match
  match=$(gads_upper "$4")
  local rows
  rows=$(gaql_search "$cid" "SELECT ad_group_criterion.resource_name, ad_group_criterion.criterion_id, ad_group_criterion.status FROM ad_group_criterion WHERE ad_group.id = ${adgroup_id} AND ad_group_criterion.type = 'KEYWORD' AND ad_group_criterion.negative = FALSE AND ad_group_criterion.keyword.text = '$(_q "$text")' AND ad_group_criterion.keyword.match_type = '${match}' AND ad_group_criterion.status != 'REMOVED'") || return $?
  printf '%s' "$rows" | jq -c '{count: length, rows: map({
      resource_name: .adGroupCriterion.resourceName,
      criterion_id: (.adGroupCriterion.criterionId | tostring),
      status: (.adGroupCriterion.status // "")
    })}'
}

gads_read_state() {
  local cid="$1" ref="$2" kind rows rn
  kind=$(printf '%s' "$ref" | jq -r '.kind')
  rn=$(printf '%s' "$ref" | jq -r '.resource_name // ""')
  case "$kind" in
    negative_campaign|negative_adgroup)
      local text match scope_filter res
      text=$(printf '%s' "$ref" | jq -r '.text')
      match=$(printf '%s' "$ref" | jq -r '.match_type' | tr '[:lower:]' '[:upper:]')
      if [ "$kind" = "negative_campaign" ]; then
        res="campaign_criterion"
        scope_filter="campaign.id = $(printf '%s' "$ref" | jq -r '.campaign_id')"
      else
        res="ad_group_criterion"
        scope_filter="ad_group.id = $(printf '%s' "$ref" | jq -r '.adgroup_id')"
      fi
      rows=$(gaql_search "$cid" "SELECT ${res}.resource_name FROM ${res} WHERE ${scope_filter} AND ${res}.type = 'KEYWORD' AND ${res}.negative = TRUE AND ${res}.keyword.text = '$(_q "$text")' AND ${res}.keyword.match_type = '${match}' AND ${res}.status != 'REMOVED'") || return $?
      printf '%s' "$rows" | jq -c '{negative_exists: (length > 0), resource_name: ([.[] | (.campaignCriterion // .adGroupCriterion).resourceName] | first // "")}'
      ;;
    criterion)
      local res
      res=$(printf '%s' "$ref" | jq -r '.resource')
      rows=$(gaql_search "$cid" "SELECT ${res}.resource_name, ${res}.status FROM ${res} WHERE ${res}.resource_name = '$(_q "$rn")'") || return $?
      printf '%s' "$rows" | jq -c '{negative_exists: (map((.campaignCriterion // .adGroupCriterion).status // "ENABLED") | map(select(. != "REMOVED")) | length > 0)}'
      ;;
    keyword)
      rows=$(gaql_search "$cid" "SELECT ad_group_criterion.resource_name, ad_group_criterion.status FROM ad_group_criterion WHERE ad_group_criterion.resource_name = '$(_q "$rn")'") || return $?
      printf '%s' "$rows" | jq -c '{status: ((.[0].adGroupCriterion.status) // "MISSING")}'
      ;;
    adgroup)
      rows=$(gaql_search "$cid" "SELECT ad_group.resource_name, ad_group.status FROM ad_group WHERE ad_group.resource_name = '$(_q "$rn")'") || return $?
      printf '%s' "$rows" | jq -c '{status: ((.[0].adGroup.status) // "MISSING")}'
      ;;
    budget)
      rows=$(gaql_search "$cid" "SELECT campaign_budget.resource_name, campaign_budget.amount_micros, campaign_budget.explicitly_shared FROM campaign_budget WHERE campaign_budget.resource_name = '$(_q "$rn")'") || return $?
      printf '%s' "$rows" | jq -c '{amount_micros: (if length > 0 then ((.[0].campaignBudget.amountMicros // "0") | tonumber) else null end),
                                  explicitly_shared: ((.[0].campaignBudget.explicitlyShared) // false)}'
      ;;
    *)
      echo "ERROR: unknown state ref kind '${kind}'" >&2
      return 1
      ;;
  esac
}

# gads_state_matches EXPECTED LIVE → true when every key in EXPECTED equals LIVE.
gads_state_matches() {
  jq -n -e --argjson e "$1" --argjson l "$2" 'all($e | to_entries[]; $l[.key] == .value)' >/dev/null 2>&1
}
