#!/usr/bin/env bash
# gaql.sh — run GAQL through googleAds:searchStream (REST, via lib/http.sh).
#
#   rows=$(gaql_search CID "SELECT campaign.id FROM campaign WHERE ... LIMIT 10") || handle_error
#
# Prints a JSON array of result rows (all searchStream batches flattened) in the
# REST shape, e.g. [{"campaign":{"id":"123","name":"Brand"}}]. int64 fields come
# back as strings; use tonumber in jq. On a non-2xx response it prints the
# one-line error summary to stderr and returns 1 (3 when offline).
#
# Like the google-ads-mcp server, every query gets
# PARAMETERS omit_unselected_resource_names=true unless it already has PARAMETERS.

if [ -n "${_GADS_GAQL_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_GADS_GAQL_LOADED=1

# shellcheck source=http.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/http.sh"

gaql_search() {
  local cid query envelope rc=0 payload
  cid=$(gads_normalize_cid "$1")
  query="$2"
  case "$query" in
    *PARAMETERS*) ;;
    *) query="${query} PARAMETERS omit_unselected_resource_names=true" ;;
  esac
  payload=$(jq -n -c --arg q "$query" '{query: $q}')
  envelope=$(gads_http_json POST "customers/${cid}/googleAds:searchStream" "$payload") || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "GAQL error: $(gads_error_summary "$envelope")" >&2
    return "$rc"
  fi
  printf '%s' "$envelope" | jq -c '[(.body | if type == "array" then .[] else . end) | (.results // [])[]]'
}
