#!/usr/bin/env bash
# validate-plan.sh — Local schema validation for video campaign plan JSON
#
# Validates a plan file against required fields and value constraints
# without making any API calls. This is the first gate before any
# network requests.
#
# Source this file; do not execute directly.

set -euo pipefail

# Validate a video campaign plan JSON file.
# Returns 0 if valid, 1 if invalid. Prints errors to stderr.
validate_video_plan() {
  local plan_file="$1"
  local errors=0

  if [ ! -f "$plan_file" ]; then
    echo "ERROR: Plan file not found: ${plan_file}" >&2
    return 1
  fi

  # Check valid JSON
  if ! jq empty "$plan_file" 2>/dev/null; then
    echo "ERROR: Invalid JSON in ${plan_file}" >&2
    return 1
  fi

  # Required top-level fields
  local required_fields=("customer_id" "campaigns")
  for field in "${required_fields[@]}"; do
    local val
    val=$(jq -r ".${field} // empty" "$plan_file")
    if [ -z "$val" ]; then
      echo "ERROR: Missing required field: ${field}" >&2
      errors=$((errors + 1))
    fi
  done

  # Validate each campaign
  local campaign_count
  campaign_count=$(jq '.campaigns | length' "$plan_file")
  if [ "$campaign_count" -eq 0 ]; then
    echo "ERROR: No campaigns defined" >&2
    errors=$((errors + 1))
  fi

  local i=0
  while [ "$i" -lt "$campaign_count" ]; do
    local prefix=".campaigns[$i]"
    local camp_name
    camp_name=$(jq -r "${prefix}.name // empty" "$plan_file")

    if [ -z "$camp_name" ]; then
      echo "ERROR: Campaign $i missing name" >&2
      errors=$((errors + 1))
    fi

    # Required campaign fields
    for field in "name" "daily_budget_usd" "video_url" "channel_type"; do
      local val
      val=$(jq -r "${prefix}.${field} // empty" "$plan_file")
      if [ -z "$val" ]; then
        echo "ERROR: Campaign '${camp_name:-$i}' missing required field: ${field}" >&2
        errors=$((errors + 1))
      fi
    done

    # channel_type must be VIDEO
    local ch_type
    ch_type=$(jq -r "${prefix}.channel_type // empty" "$plan_file")
    if [ -n "$ch_type" ] && [ "$ch_type" != "VIDEO" ]; then
      echo "ERROR: Campaign '${camp_name:-$i}' channel_type must be VIDEO, got: ${ch_type}" >&2
      errors=$((errors + 1))
    fi

    # Budget must be positive number
    local budget
    budget=$(jq -r "${prefix}.daily_budget_usd // 0" "$plan_file")
    if ! echo "$budget" | grep -qE '^[0-9]+(\.[0-9]+)?$' || [ "$budget" = "0" ]; then
      echo "ERROR: Campaign '${camp_name:-$i}' daily_budget_usd must be a positive number" >&2
      errors=$((errors + 1))
    fi

    # Geo targeting — must have at least one
    local geo_count
    geo_count=$(jq "${prefix}.geo_targets // [] | length" "$plan_file")
    if [ "$geo_count" -eq 0 ]; then
      local allow_broad_geo
      allow_broad_geo=$(jq -r "${prefix}.allow_broad_geo // false" "$plan_file")
      if [ "$allow_broad_geo" = "true" ]; then
        echo "WARN: Campaign '${camp_name:-$i}' has no geo_targets but allow_broad_geo=true" >&2
      else
        echo "ERROR: Campaign '${camp_name:-$i}' has no geo_targets; add geo_targets or set allow_broad_geo=true" >&2
        errors=$((errors + 1))
      fi
    fi

    # Language targeting
    local lang_count
    lang_count=$(jq "${prefix}.languages // [] | length" "$plan_file")
    if [ "$lang_count" -eq 0 ]; then
      local allow_all_languages
      allow_all_languages=$(jq -r "${prefix}.allow_all_languages // false" "$plan_file")
      if [ "$allow_all_languages" = "true" ]; then
        echo "WARN: Campaign '${camp_name:-$i}' has no languages but allow_all_languages=true" >&2
      else
        echo "ERROR: Campaign '${camp_name:-$i}' has no languages specified; add languages or set allow_all_languages=true" >&2
        errors=$((errors + 1))
      fi
    fi

    # Audience targeting — at least one method
    local audience_lists custom_segments
    audience_lists=$(jq "${prefix}.audience_user_lists // [] | length" "$plan_file")
    custom_segments=$(jq "${prefix}.custom_segments // [] | length" "$plan_file")
    if [ "$audience_lists" -eq 0 ] && [ "$custom_segments" -eq 0 ]; then
      local allow_no_audience
      allow_no_audience=$(jq -r "${prefix}.allow_no_audience // false" "$plan_file")
      if [ "$allow_no_audience" = "true" ]; then
        echo "WARN: Campaign '${camp_name:-$i}' has no audience targeting but allow_no_audience=true" >&2
      else
        echo "ERROR: Campaign '${camp_name:-$i}' has no audience targeting; add user lists/custom segments or set allow_no_audience=true" >&2
        errors=$((errors + 1))
      fi
    fi

    # Network settings validation
    local net_youtube net_content_network
    net_youtube=$(jq -r "${prefix}.network.youtube // true" "$plan_file")
    net_content_network=$(jq -r "${prefix}.network.content_network // false" "$plan_file")
    if [ "$net_content_network" = "true" ]; then
      local allow_content_network
      allow_content_network=$(jq -r "${prefix}.network.allow_content_network // false" "$plan_file")
      if [ "$allow_content_network" = "true" ]; then
        echo "WARN: Campaign '${camp_name:-$i}' has content_network=true with explicit allow_content_network=true" >&2
      else
        echo "ERROR: Campaign '${camp_name:-$i}' has content_network=true — set false or explicitly set network.allow_content_network=true" >&2
        errors=$((errors + 1))
      fi
    fi
    if [ "$net_youtube" = "false" ]; then
      echo "WARN: Campaign '${camp_name:-$i}' has youtube=false — unusual for a video campaign" >&2
    fi

    # Status must be PAUSED if specified
    local status
    status=$(jq -r "${prefix}.status // \"PAUSED\"" "$plan_file")
    if [ "$status" != "PAUSED" ]; then
      echo "ERROR: Campaign '${camp_name:-$i}' status must be PAUSED for safety (got: ${status})" >&2
      errors=$((errors + 1))
    fi

    i=$((i + 1))
  done

  if [ "$errors" -gt 0 ]; then
    echo "Schema validation failed with ${errors} error(s)" >&2
    return 1
  fi

  return 0
}
