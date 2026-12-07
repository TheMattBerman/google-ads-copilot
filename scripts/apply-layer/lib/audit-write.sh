#!/usr/bin/env bash
# audit-write.sh — audit trail + reversal registry (all under $GADS_WORKSPACE).
#
#   audit_init                                  ensure audit-trail/, plans/, _log.md, registry
#   audit_session_start KIND SOURCE CID NAME COUNT PLAN_ID   KIND = Apply | Undo
#   audit_log_row INDEX ACTION TARGET DETAIL STATUS REVERSAL_ID   (written immediately)
#   audit_session_end SUMMARY
#   registry_add_record JSON
#   registry_mark_undone REV_ID UNDO_PLAN_ID
#   registry_update <jq args...>                atomic + locked jq rewrite of the registry
#
# Writes: audit-trail/_log.md, audit-trail/<date>-<kind>-session.md,
#         audit-trail/reversal-registry.json (mode 600, atomic replace under a
#         mkdir lock — portable, no flock).

if [ -n "${_GADS_AUDIT_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_GADS_AUDIT_LOADED=1

# shellcheck source=config.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"

_SESSION_FILE=""

audit_paths() {
  AUDIT_DIR="${GADS_WORKSPACE}/audit-trail"
  LOG_FILE="${AUDIT_DIR}/_log.md"
  REGISTRY_FILE="${AUDIT_DIR}/reversal-registry.json"
  PLANS_DIR="${AUDIT_DIR}/plans"
}

audit_init() {
  audit_paths
  mkdir -p "$AUDIT_DIR" "$PLANS_DIR"
  if [ ! -f "$LOG_FILE" ]; then
    printf '# Apply Layer — Audit Trail\n\n---\n' > "$LOG_FILE"
  fi
  if [ ! -f "$REGISTRY_FILE" ]; then
    (umask 077 && printf '%s\n' '{
  "version": "1.0",
  "description": "Registry of all applied actions and their reversal instructions.",
  "reversals": []
}' > "$REGISTRY_FILE")
  fi
  chmod 600 "$REGISTRY_FILE" 2>/dev/null || true
}

# ── Registry (atomic, locked) ──────────────────────────────────────────────
registry_lock() {
  local lock="${REGISTRY_FILE}.lock" waited=0
  while ! mkdir "$lock" 2>/dev/null; do
    if [ "$waited" -ge 100 ]; then
      echo "ERROR: reversal registry is locked (${lock}). Another session may be writing;" >&2
      echo "       if none is running, remove that directory and retry." >&2
      return 1
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
}

registry_unlock() {
  rmdir "${REGISTRY_FILE}.lock" 2>/dev/null || true
}

registry_update() {
  audit_paths
  local tmp rc=0
  registry_lock || return 1
  tmp=$(umask 077 && mktemp "${AUDIT_DIR}/.registry.XXXXXX")
  if jq "$@" "$REGISTRY_FILE" > "$tmp"; then
    chmod 600 "$tmp"
    mv -f "$tmp" "$REGISTRY_FILE"
  else
    rc=1
    rm -f "$tmp"
  fi
  registry_unlock
  return "$rc"
}

registry_add_record() {
  registry_update --argjson rec "$1" '.reversals += [$rec]'
}

registry_mark_undone() {
  registry_update --arg id "$1" --arg plan "$2" --arg at "$(gads_now_iso)" \
    '(.reversals[] | select(.id == $id)) |= (. + {status: "undone", undoneAt: $at, undoPlanId: $plan})'
}

# rev-<YYYYMMDD>-<6 hex>. Legacy rev-NNN ids keep working everywhere.
next_reversal_id() {
  # Sets GADS_LAST_ID (no subshell so the deterministic counter advances).
  gads_new_hex "rev:${1:-}"
  # shellcheck disable=SC2034  # read by callers
  GADS_LAST_ID="rev-$(gads_today | tr -d '-')-${GADS_LAST_HEX}"
}

get_reversal() {
  audit_paths
  jq -c --arg id "$1" '.reversals[] | select(.id == $id)' "$REGISTRY_FILE"
}

# ── Session log (written as it happens, so a crash leaves a trail) ─────────
audit_session_start() {
  local kind="$1" source="$2" cid="$3" name="$4" count="$5" plan_id="$6"
  audit_init
  local now day time_hm lkind
  now=$(gads_now_iso)
  day=$(printf '%s' "$now" | cut -c1-10)
  time_hm=$(printf '%s' "$now" | cut -c12-16)
  lkind=$(gads_lower "$kind")
  _SESSION_FILE="${AUDIT_DIR}/${day}-${lkind}-session.md"
  local op
  op=$(gads_operator)
  {
    printf '\n---\n\n## %s Session — %s %s UTC\n\n' "$kind" "$day" "$time_hm"
    printf '**Operator:** %s\n**Source:** %s\n**Plan:** %s\n**Account:** %s (%s)\n**Actions planned:** %s\n**Started:** %s\n\n' \
      "$op" "$source" "$plan_id" "$name" "$cid" "$count" "$now"
    printf '### Action Results\n\n| # | Action | Target | Detail | Status | Reversal ID |\n|---|--------|--------|--------|--------|-------------|\n'
  } >> "$_SESSION_FILE"
  {
    printf '\n## %s %s — %s Session\n\n' "$day" "$time_hm" "$kind"
    printf '**Operator:** %s\n**Source:** %s\n**Plan:** %s\n**Account:** %s (%s)\n\n' "$op" "$source" "$plan_id" "$name" "$cid"
    printf '| # | Action | Target | Status | Reversal ID |\n|---|--------|--------|--------|-------------|\n'
  } >> "$LOG_FILE"
}

_md_cell() { printf '%s' "$1" | tr '\n|' ' /'; }

audit_log_row() {
  local idx="$1" action="$2" target="$3" detail="$4" status="$5" rev="$6"
  printf '| %s | %s | %s | %s | %s | %s |\n' "$idx" "$(_md_cell "$action")" "$(_md_cell "$target")" \
    "$(_md_cell "$detail")" "$(_md_cell "$status")" "$rev" >> "$_SESSION_FILE"
  printf '| %s | %s | %s | %s | %s |\n' "$idx" "$(_md_cell "$action")" "$(_md_cell "$target — $detail")" \
    "$(_md_cell "$status")" "$rev" >> "$LOG_FILE"
}

audit_session_end() {
  local summary="$1"
  {
    printf '\n### Summary\n%s\n- **Completed:** %s\n' "$summary" "$(gads_now_iso)"
  } >> "$_SESSION_FILE"
  printf '\n%s\n\n---\n' "$summary" >> "$LOG_FILE"
}
