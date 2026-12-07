#!/usr/bin/env bash
# check-api-version.sh — is the pinned Google Ads API version close to sunset?
#
#   scripts/check-api-version.sh [--warn-only]
#
# Reads data/api-versions.json (no network). Exits 1 when the pinned version's
# sunset month starts within 90 days of today (or has passed), so the weekly
# api-version-watch workflow fails and the repo owner gets an email.
# Also warns when GADS_API_VERSION overrides to a version missing from the table.
# Uses GADS_NOW when set (tests).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/env.sh
source "$SCRIPT_DIR/lib/env.sh"

WARN_ONLY=false
[ "${1:-}" = "--warn-only" ] && WARN_ONLY=true

TABLE="$GADS_KIT_HOME/data/api-versions.json"
[ -f "$TABLE" ] || gads_die 2 "missing $TABLE"
pinned=$(jq -r '.pinned' "$TABLE")
active="${GADS_API_VERSION:-$pinned}"
status=0

if [ "$active" != "$pinned" ]; then
  if [ "$(jq -r --arg v "$active" '.versions[$v] // empty' "$TABLE")" = "" ]; then
    echo "WARN: GADS_API_VERSION=${active} is not in data/api-versions.json (pinned: ${pinned}). It may be sunset or unreleased."
  else
    echo "NOTE: GADS_API_VERSION=${active} overrides the pinned ${pinned}."
  fi
fi

sunset=$(jq -r --arg v "$active" '.versions[$v] // empty' "$TABLE")
if [ -z "$sunset" ]; then
  echo "WARN: no sunset date recorded for ${active}."
  $WARN_ONLY || status=1
else
  sunset_epoch=$(gads_epoch_from_iso "${sunset}-01T00:00:00Z")
  days=$(( (sunset_epoch - $(gads_now_epoch)) / 86400 ))
  if [ "$days" -le 90 ]; then
    echo "WARN: Google Ads API ${active} sunsets ${sunset} (${days} days from $(gads_today)). Bump the pinned version (lib/config.sh + data/api-versions.json)."
    $WARN_ONLY || status=1
  else
    echo "OK: Google Ads API ${active} sunsets ${sunset} (${days} days away; table checked $(jq -r .checked "$TABLE"))."
  fi
fi
exit "$status"
