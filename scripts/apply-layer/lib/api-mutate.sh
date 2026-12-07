#!/usr/bin/env bash
# api-mutate.sh — build and send Google Ads mutate operations (via lib/http.sh).
#
#   op=$(gads_op_add_negative_campaign CID CAMPAIGN_ID TEXT MATCH)   # {"endpoint":..,"operation":..}
#   result=$(gads_mutate CID "$op" [validate_only:0|1])
#
# gads_mutate prints:
#   {"success":bool,"resource_name":"...","already_exists":bool,"error":"<summary>",
#    "request_id":"...","validate_only":bool,"http_code":N}
# and returns 0 (inspect .success). Returns 3 only when the offline guard fires.

if [ -n "${_GADS_MUTATE_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_GADS_MUTATE_LOADED=1

# shellcheck source=../../lib/http.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../lib/http.sh"

gads_op_add_negative_campaign() {
  jq -n -c --arg c "customers/$1/campaigns/$2" --arg t "$3" --arg m "$(gads_upper "$4")" \
    '{endpoint: "campaignCriteria:mutate",
      operation: {create: {campaign: $c, negative: true, keyword: {text: $t, matchType: $m}}}}'
}

gads_op_add_negative_adgroup() {
  jq -n -c --arg a "customers/$1/adGroups/$2" --arg t "$3" --arg m "$(gads_upper "$4")" \
    '{endpoint: "adGroupCriteria:mutate",
      operation: {create: {adGroup: $a, negative: true, keyword: {text: $t, matchType: $m}}}}'
}

# gads_op_set_status ENDPOINT RESOURCE_NAME STATUS
gads_op_set_status() {
  jq -n -c --arg e "$1" --arg rn "$2" --arg s "$3" \
    '{endpoint: $e, operation: {updateMask: "status", update: {resourceName: $rn, status: $s}}}'
}

gads_op_set_budget() {
  jq -n -c --arg rn "$1" --argjson micros "$2" \
    '{endpoint: "campaignBudgets:mutate",
      operation: {updateMask: "amount_micros", update: {resourceName: $rn, amountMicros: $micros}}}'
}

# gads_op_remove ENDPOINT RESOURCE_NAME
gads_op_remove() {
  jq -n -c --arg e "$1" --arg rn "$2" '{endpoint: $e, operation: {remove: $rn}}'
}

gads_mutate() {
  local cid="$1" op="$2" validate="${3:-0}"
  local endpoint payload envelope rc=0
  endpoint=$(printf '%s' "$op" | jq -r '.endpoint')
  payload=$(printf '%s' "$op" | jq -c --arg v "$validate" '
    {operations: [.operation]} + (if $v == "1" then {validateOnly: true} else {} end)')
  envelope=$(gads_http_json POST "customers/${cid}/${endpoint}" "$payload") || rc=$?
  [ "$rc" -eq 3 ] && return 3

  local summary="" dup=false
  if [ "$rc" -ne 0 ]; then
    summary=$(gads_error_summary "$envelope")
    if gads_is_duplicate_error "$envelope"; then dup=true; fi
  fi
  printf '%s' "$envelope" | jq -c --arg ok "$([ "$rc" -eq 0 ] && echo true || echo false)" \
    --arg err "$summary" --argjson dup "$dup" --arg v "$validate" '
    {
      success: ($ok == "true"),
      resource_name: ((.body.results? // [])[0].resourceName // ""),
      already_exists: $dup,
      error: $err,
      request_id: ([.. | objects | .requestId? | select(. != null)] | first // ""),
      validate_only: ($v == "1"),
      http_code: .http_code
    }'
}
