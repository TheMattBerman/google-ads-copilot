#!/usr/bin/env bash
# config.sh — Shared configuration for the apply layer and read helpers.
#
# Single source of truth for the Google Ads REST API version and limits.

if [ -n "${_GADS_CONFIG_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_GADS_CONFIG_LOADED=1

# shellcheck source=../../lib/env.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../lib/env.sh"

# Google Ads REST API version.
# v26 released 2026-10-14, sunset Nov 2027 (https://developers.google.com/google-ads/api/docs/sunset-dates). Bump at least every 6 months.
# The committed sunset table lives in data/api-versions.json; scripts/check-api-version.sh watches it.
GADS_API_VERSION="${GADS_API_VERSION:-v26}"
if ! printf '%s' "$GADS_API_VERSION" | grep -Eq '^v[0-9]+$'; then
  echo "ERROR: GADS_API_VERSION must look like v26 (got '${GADS_API_VERSION}')" >&2
  exit 2
fi
GADS_API_BASE="${GADS_API_BASE:-https://googleads.googleapis.com/${GADS_API_VERSION}}"

# Limits
GADS_MAX_ACTIONS_PER_SESSION="${GADS_MAX_ACTIONS_PER_SESSION:-50}"
# shellcheck disable=SC2034  # used by lib/plan.sh and the apply scripts
GADS_PLAN_TTL_SECONDS=900          # plans expire 15 minutes after creation
# shellcheck disable=SC2034
GADS_MUTATION_DELAY_SECONDS="0.5"  # pause between live mutations (skipped in mock mode)

# Read the value of the first markdown bullet matching "- Key: Value".
gads_markdown_field() {
  local file="$1"
  local label="$2"

  awk -v label="$label" '
    index($0, "- " label ":") == 1 {
      value = substr($0, length(label) + 4)
      sub(/^[[:space:]]+/, "", value)
      print value
      exit
    }
  ' "$file"
}

# Read the first non-empty line immediately after a markdown heading.
gads_heading_body_line() {
  local file="$1"
  local heading="$2"

  awk -v heading="$heading" '
    $0 == heading { capture = 1; next }
    capture && NF {
      print
      exit
    }
  ' "$file"
}
