#!/usr/bin/env bash
# video-api.sh — Google Ads API helpers for Video campaign operations
#
# Provides read-only query functions and validateOnly mutation attempts
# for Video campaign resources. Handles the known MUTATE_NOT_ALLOWED
# error for VIDEO resources gracefully.
#
# Source this file; do not execute directly.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Reuse apply-layer's config and token refresh
APPLY_LIB="${SCRIPT_DIR}/../../apply-layer/lib"
# shellcheck source=../../apply-layer/lib/config.sh
source "${APPLY_LIB}/config.sh"
# shellcheck source=../../apply-layer/lib/token-refresh.sh
source "${APPLY_LIB}/token-refresh.sh"

# ─── HTTP helpers ──────────────────────────────────────────────────

video_require_google_ads_env() {
  local missing=()

  [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ] || missing+=("GOOGLE_APPLICATION_CREDENTIALS")
  [ -n "${GOOGLE_ADS_DEVELOPER_TOKEN:-}" ] || missing+=("GOOGLE_ADS_DEVELOPER_TOKEN")

  if [ "${#missing[@]}" -gt 0 ]; then
    echo "ERROR: Missing Google Ads environment variables: ${missing[*]}" >&2
    echo "       Source your Google Ads env file before read/API validation, e.g.:" >&2
    echo "       set -a; source data/google-ads-mcp.test.env.sh; set +a" >&2
    return 1
  fi
}

_video_api_post() {
  local customer_id="$1"
  local endpoint="$2"
  local payload="$3"
  video_require_google_ads_env
  ACCESS_TOKEN="${ACCESS_TOKEN:-$(get_access_token)}"
  local response http_code body
  response=$(curl -sS -w "\nHTTP_STATUS:%{http_code}" -X POST "${GADS_API_BASE}/customers/${customer_id}/${endpoint}" \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    -H "developer-token: ${GOOGLE_ADS_DEVELOPER_TOKEN}" \
    ${GOOGLE_ADS_LOGIN_CUSTOMER_ID:+-H "login-customer-id: ${GOOGLE_ADS_LOGIN_CUSTOMER_ID}"} \
    -H "Content-Type: application/json" \
    -d "$payload")
  http_code=$(printf '%s\n' "$response" | sed -n 's/^HTTP_STATUS://p' | tail -1)
  body=$(printf '%s\n' "$response" | sed '/^HTTP_STATUS:/d')

  if ! printf '%s' "$body" | jq empty >/dev/null 2>&1; then
    jq -n --arg code "${http_code:-unknown}" --arg body "$body" \
      '{transport_error: true, http_code: $code, message: "Non-JSON response from Google Ads API", body: $body}'
    return 0
  fi

  if [ -n "${http_code:-}" ] && [ "$http_code" -lt 200 -o "$http_code" -ge 300 ]; then
    printf '%s' "$body" | jq --arg code "$http_code" '. + {http_code: $code}'
    return 0
  fi

  printf '%s' "$body"
}

_video_gaql() {
  local customer_id="$1"
  local query="$2"
  _video_api_post "$customer_id" "googleAds:searchStream" \
    "$(jq -n --arg q "$query" '{query: $q}')"
}

# ─── Read-only checks ─────────────────────────────────────────────

# Verify account exists and is readable. Prints customer name or fails.
video_check_account() {
  local customer_id="$1"
  local result
  result=$(_video_gaql "$customer_id" \
    "SELECT customer.descriptive_name, customer.currency_code, customer.time_zone FROM customer LIMIT 1")
  local name
  name=$(echo "$result" | jq -r '.[0].results[0].customer.descriptiveName // empty' 2>/dev/null)
  if [ -z "$name" ]; then
    echo "ERROR: Cannot read account ${customer_id}" >&2
    echo "$result" | jq '.' >&2 2>/dev/null || echo "$result" >&2
    return 1
  fi
  local currency tz
  currency=$(echo "$result" | jq -r '.[0].results[0].customer.currencyCode // "?"' 2>/dev/null)
  tz=$(echo "$result" | jq -r '.[0].results[0].customer.timeZone // "?"' 2>/dev/null)
  echo "${name}|${currency}|${tz}"
}

# List user lists (audiences) with sizes. Output: JSON array.
video_list_user_lists() {
  local customer_id="$1"
  _video_gaql "$customer_id" \
    "SELECT user_list.id, user_list.name, user_list.membership_status, user_list.size_for_search, user_list.size_for_display, user_list.type FROM user_list WHERE user_list.membership_status = 'OPEN' ORDER BY user_list.size_for_search DESC"
}

# List custom audiences. Output: JSON array.
video_list_custom_audiences() {
  local customer_id="$1"
  _video_gaql "$customer_id" \
    "SELECT custom_audience.id, custom_audience.name, custom_audience.type, custom_audience.status FROM custom_audience"
}

# List existing VIDEO campaigns. Output: JSON array.
video_list_campaigns() {
  local customer_id="$1"
  _video_gaql "$customer_id" \
    "SELECT campaign.id, campaign.name, campaign.status, campaign.advertising_channel_type, campaign.network_settings.target_youtube, campaign.network_settings.target_content_network, campaign.video_campaign_settings.video_ad_inventory_control.allow_in_feed, campaign.video_campaign_settings.video_ad_inventory_control.allow_in_stream, campaign.video_campaign_settings.video_ad_inventory_control.allow_shorts FROM campaign WHERE campaign.advertising_channel_type = 'VIDEO' AND campaign.status != 'REMOVED'"
}

# Check geo targets on a campaign. Output: JSON array.
video_check_geo_targets() {
  local customer_id="$1"
  local campaign_id="$2"
  _video_gaql "$customer_id" \
    "SELECT campaign_criterion.location.geo_target_constant, campaign_criterion.negative FROM campaign_criterion WHERE campaign.id = ${campaign_id} AND campaign_criterion.type = 'LOCATION'"
}

# Check language targets on a campaign. Output: JSON array.
video_check_language_targets() {
  local customer_id="$1"
  local campaign_id="$2"
  _video_gaql "$customer_id" \
    "SELECT campaign_criterion.language.language_constant FROM campaign_criterion WHERE campaign.id = ${campaign_id} AND campaign_criterion.type = 'LANGUAGE'"
}

# ─── validateOnly probes ──────────────────────────────────────────

# Attempt a validateOnly mutation. Returns 0 if accepted, 1 if rejected.
# Captures and categorizes the MUTATE_NOT_ALLOWED error specifically.
#
# Arguments:
#   $1 - customer_id
#   $2 - endpoint (e.g., "campaigns:mutate")
#   $3 - JSON payload (should NOT include validateOnly — we add it)
#   $4 - description for logging
#
# Output on stdout: "OK" or "MUTATE_NOT_ALLOWED" or "ERROR: <message>"
video_validate_only() {
  local customer_id="$1"
  local endpoint="$2"
  local payload="$3"
  local description="${4:-mutation}"

  # Inject validateOnly: true into the payload
  local full_payload
  full_payload=$(echo "$payload" | jq '. + {validateOnly: true}')

  local result
  result=$(_video_api_post "$customer_id" "$endpoint" "$full_payload")

  if [ "$(echo "$result" | jq -r '.transport_error // false' 2>/dev/null)" = "true" ]; then
    echo "ERROR: $(echo "$result" | jq -r '.message // "transport error"' 2>/dev/null)"
    return 1
  fi

  # Check for errors
  local error_code error_message
  error_code=$(echo "$result" | jq -r '.error.code // empty' 2>/dev/null)

  if [ -z "$error_code" ]; then
    if echo "$result" | jq -e '.results or .partialFailureError or .resourceName' >/dev/null 2>&1; then
      echo "OK"
      return 0
    fi
    echo "ERROR: Unexpected success response shape"
    return 1
  fi

  # Check specifically for MUTATE_NOT_ALLOWED
  local mutate_blocked
  mutate_blocked=$(echo "$result" | jq -r '
    [.error.details[]?.errors[]? |
     select(.errorCode.requestError == "MUTATE_NOT_ALLOWED" or
            .errorCode.mutateError == "MUTATE_NOT_ALLOWED" or
            .errorCode.operationAccessDeniedError == "MUTATE_NOT_ALLOWED")] |
     length' 2>/dev/null)

  if [ "${mutate_blocked:-0}" -gt 0 ]; then
    echo "MUTATE_NOT_ALLOWED"
    return 1
  fi

  # Other error
  error_message=$(echo "$result" | jq -r '.error.message // "unknown"' 2>/dev/null)
  echo "ERROR: ${error_message}"
  return 1
}
