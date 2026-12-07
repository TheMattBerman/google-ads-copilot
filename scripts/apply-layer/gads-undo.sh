#!/usr/bin/env bash
# gads-undo.sh — reverse applied actions with the same plan → commit flow as apply.
#
#   gads-undo.sh plan <rev-id>... [--include-drifted] [--workspace DIR]
#   gads-undo.sh plan --draft <draft-file> | --plan <apply-plan-id>
#       Read each record's live state; it must still equal the record's afterState
#       (budget == afterMicros, status == PAUSED, the negative still exists).
#       Drifted records are excluded unless --include-drifted. Newest first, so
#       stacked budget changes unwind to the original value. validateOnly,
#       checksum, 15-minute expiry — exactly like gads-apply.sh plan.
#   gads-undo.sh commit <undo-plan-id> --confirm <code>
#       Mutate, verify, log (_log.md + "Undo Session"), and mark verified records
#       status "undone" (undoneAt, undoPlanId). Unverified undos stay "active".
#   gads-undo.sh --list [--draft <file>]     read-only list of active reversals
#   gads-undo.sh <rev-id>                    deprecated: plan, then prompt on the terminal
#
# Exit codes match gads-apply.sh (0 ok, 1 none, 2 refused, 3 offline, 4 partial).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/plan.sh
source "$SCRIPT_DIR/lib/plan.sh"

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; }

CMD=""
REV_IDS=""
DRAFT_FILTER=""
PLAN_FILTER=""
TARGET=""
CONFIRM_CODE=""
INCLUDE_DRIFTED=false
LIST_ONLY=false

while [ $# -gt 0 ]; do
  case "$1" in
    plan|commit) if [ -z "$CMD" ]; then CMD="$1"; else TARGET="$1"; fi; shift ;;
    --list) LIST_ONLY=true; shift ;;
    --draft) DRAFT_FILTER="$(basename "${2:?--draft needs a file}")"; shift 2 ;;
    --plan) PLAN_FILTER="${2:?--plan needs a plan id}"; shift 2 ;;
    --confirm) CONFIRM_CODE="${2:-}"; shift 2 ;;
    --include-drifted) INCLUDE_DRIFTED=true; shift ;;
    --workspace) export GADS_WORKSPACE="${2:?}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    *)
      if [ "$CMD" = "commit" ]; then TARGET="$1"; else REV_IDS="${REV_IDS:+$REV_IDS }$1"; fi
      shift ;;
  esac
done

# ── list (read-only) ────────────────────────────────────────────────────────
if $LIST_ONLY; then
  gads_workspace_or_exit0
  audit_paths
  if [ ! -f "$REGISTRY_FILE" ]; then echo "No reversal registry yet (${REGISTRY_FILE})."; exit 0; fi
  rows=$(jq -r --arg d "$DRAFT_FILTER" '
    [.reversals[] | select(.status == "active" and ($d == "" or .draftSource == $d))]
    | .[] | [.id, .action, (if (.keyword // "-") != "-" and (.keyword // "") != "" then .keyword else (.campaignName // "-") end),
             (.matchType // "-"), (.draftSource // "-"), (.appliedAt // "-")] | @tsv' "$REGISTRY_FILE")
  if [ -z "$rows" ]; then echo "No active reversals."; exit 0; fi
  printf '%-22s %-26s %-26s %-8s %-30s %s\n' "ID" "Action" "Keyword/Campaign" "Match" "Draft" "Applied"
  printf '%s\n' "$rows" | while IFS="$(printf '\t')" read -r id action kw mt draft at; do
    printf '%-22s %-26s %-26s %-8s %-30s %s\n' "$id" "$action" "$(printf '%s' "$kw" | cut -c1-26)" "$mt" "$(printf '%s' "$draft" | cut -c1-30)" "$at"
  done
  exit 0
fi

# Build the undo action for one reversal record (supports legacy rev-NNN records).
undo_action_for() {
  local rec="$1" cid="$2"
  jq -n -c --argjson r "$rec" --arg cid "$cid" '
    ($r.reversalAction // "") as $ra
    | ($r.reversalResourceName // $r.resourceName // "") as $rn
    | ($r.manifestType // (if $r.action == "ADD_NEGATIVE" then
          (if ($rn | contains("/adGroupCriteria/")) then "ADD_NEGATIVE_ADGROUP" else "ADD_NEGATIVE_CAMPAIGN" end)
        else $r.action end)) as $t
    | {
        id: $r.id, rev_id: $r.id, applied_at: $r.appliedAt,
        type: ({ADD_NEGATIVE_CAMPAIGN: "REMOVE_NEGATIVE_CAMPAIGN", ADD_NEGATIVE_ADGROUP: "REMOVE_NEGATIVE_ADGROUP",
                PAUSE_KEYWORD: "ENABLE_KEYWORD", PAUSE_ADGROUP: "ENABLE_ADGROUP",
                SET_CAMPAIGN_DAILY_BUDGET: "RESTORE_CAMPAIGN_DAILY_BUDGET"}[$t] // ("UNSUPPORTED:" + $t)),
        target: ("Campaign: " + ($r.campaignName // "?")),
        targets: {campaign: $r.campaignName, adgroup: ($r.adgroupName // null), keyword: $r.keyword, match_type: $r.matchType},
        resolved: {resource_name: $rn, campaign_id: $r.campaignId}
      }
    | if .type == "REMOVE_NEGATIVE_CAMPAIGN" or .type == "REMOVE_NEGATIVE_ADGROUP" then
        ((if .type == "REMOVE_NEGATIVE_CAMPAIGN" then "campaign_criterion" else "ad_group_criterion" end)) as $res
        | . + {detail: ("remove \"" + ($r.keyword // "") + "\" [" + ($r.matchType // "") + "]"),
               state_ref: {kind: "criterion", resource: $res, resource_name: $rn},
               pre_state: {negative_exists: true}, post_state: {negative_exists: false},
               mutation: {endpoint: (if $res == "campaign_criterion" then "campaignCriteria:mutate" else "adGroupCriteria:mutate" end),
                          operation: {remove: $rn}}}
      elif .type == "ENABLE_KEYWORD" or .type == "ENABLE_ADGROUP" then
        . + {detail: ("enable " + (if .type == "ENABLE_KEYWORD" then "\"" + ($r.keyword // "") + "\"" else ($r.adgroupName // $r.keyword // "") end)),
             state_ref: {kind: (if .type == "ENABLE_KEYWORD" then "keyword" else "adgroup" end), resource_name: $rn},
             pre_state: ($r.afterState // {status: "PAUSED"}), post_state: ($r.beforeState // {status: "ENABLED"}),
             mutation: {endpoint: (if .type == "ENABLE_KEYWORD" then "adGroupCriteria:mutate" else "adGroups:mutate" end),
                        operation: {updateMask: "status", update: {resourceName: $rn, status: "ENABLED"}}}}
      elif .type == "RESTORE_CAMPAIGN_DAILY_BUDGET" then
        ($r.budgetResourceName // $rn) as $brn
        | ($r.beforeMicros // $r.beforeState.amount_micros) as $before
        | ($r.afterMicros // $r.afterState.amount_micros) as $after
        | . + {detail: "\($after) -> \($before) micros",
               state_ref: {kind: "budget", resource_name: $brn},
               pre_state: {amount_micros: $after}, post_state: {amount_micros: $before},
               mutation: {endpoint: "campaignBudgets:mutate",
                          operation: {updateMask: "amount_micros", update: {resourceName: $brn, amountMicros: $before}}}}
      else . + {status: "invalid", code: "unsupported", reason: "unsupported reversal for \($t)"} end
    | if .status == null then . + {status: "valid", code: "ok", reason: ""} else . end'
}

cmd_plan() {
  gads_require_workspace
  audit_init
  local sel
  sel=$(jq -c --arg ids "$REV_IDS" --arg d "$DRAFT_FILTER" --arg p "$PLAN_FILTER" '
    ($ids | split(" ") | map(select(length > 0))) as $want
    | [.reversals | to_entries[] | .value + {_pos: .key}
       | select(.status == "active")
       | select((($want | length) > 0 and (.id as $i | $want | index($i)) != null)
                or ($d != "" and .draftSource == $d)
                or ($p != "" and .planId == $p))]
    | sort_by([.appliedAt, ._pos]) | reverse' "$REGISTRY_FILE")
  if [ -n "$REV_IDS" ]; then
    local id
    for id in $REV_IDS; do
      if [ "$(printf '%s' "$sel" | jq --arg i "$id" '[.[] | select(.id == $i)] | length')" -eq 0 ]; then
        gads_die 1 "Reversal ${id} not found or not active."
      fi
    done
  fi
  [ -n "$REV_IDS$DRAFT_FILTER$PLAN_FILTER" ] || gads_die 2 "Nothing selected. Pass rev ids, --draft <file> or --plan <plan-id>."
  local count
  count=$(printf '%s' "$sel" | jq 'length')
  [ "$count" -gt 0 ] || { echo "No active reversals match. Nothing to undo."; exit 1; }
  local cid
  cid=$(printf '%s' "$sel" | jq -r '[.[].accountId | tostring] | unique | if length == 1 then .[0] else "MIXED" end')
  [ "$cid" != "MIXED" ] || gads_die 2 "Selected reversals span several accounts; undo one account at a time."

  # Drift check with simulation: after planning one undo, later (older) records
  # on the same resource are compared against the state that undo will leave.
  local sim="{}" actions="[]" i=0 rec action key live expected rc
  while [ "$i" -lt "$count" ]; do
    rec=$(printf '%s' "$sel" | jq -c ".[$i]")
    action=$(undo_action_for "$rec" "$cid")
    if [ "$(printf '%s' "$action" | jq -r '.status')" = "valid" ]; then
      key=$(printf '%s' "$action" | jq -c '.state_ref | tojson')
      live=$(printf '%s' "$sim" | jq -c --argjson k "$key" '.[$k] // empty')
      if [ -z "$live" ]; then
        rc=0
        live=$(gads_read_state "$cid" "$(printf '%s' "$action" | jq -c '.state_ref')") || rc=$?
        [ "$rc" -eq 3 ] && exit 3
        [ "$rc" -eq 0 ] || gads_die 1 "Could not read live state for $(printf '%s' "$rec" | jq -r .id); no plan written."
      fi
      expected=$(printf '%s' "$action" | jq -c '.pre_state')
      if gads_state_matches "$expected" "$live"; then
        sim=$(printf '%s' "$sim" | jq -c --argjson k "$key" --argjson s "$(printf '%s' "$action" | jq -c '.post_state')" '.[$k] = $s')
      elif $INCLUDE_DRIFTED; then
        action=$(printf '%s' "$action" | jq -c --argjson l "$live" '. + {drift: {expected: .pre_state, live: $l}, pre_state: ($l | with_entries(select(.key as $k | (["amount_micros","status","negative_exists"] | index($k)) != null))), reason: "drifted (included by --include-drifted)"}')
        sim=$(printf '%s' "$sim" | jq -c --argjson k "$key" --argjson s "$(printf '%s' "$action" | jq -c '.post_state')" '.[$k] = $s')
      else
        action=$(printf '%s' "$action" | jq -c --argjson l "$live" '. + {status: "drifted", code: "drifted",
          reason: "live \($l | tojson) != expected \(.pre_state | tojson)", drift: {expected: .pre_state, live: $l}}')
      fi
    fi
    action=$(printf '%s' "$action" | jq -c --argjson n "$((i + 1))" '. + {index: $n}')
    actions=$(printf '%s' "$actions" | jq -c --argjson a "$action" '. + [$a]')
    i=$((i + 1))
  done

  gads_new_hex "undo:$(printf '%s' "$sel" | jq -r '[.[].id] | join(",")')"
  local plan
  plan=$(jq -n -c --arg id "undo-$(gads_compact_now)-${GADS_LAST_HEX}" --arg op "$(gads_operator)" \
    --arg cid "$cid" --arg ver "$GADS_API_VERSION" --argjson actions "$actions" \
    --arg sel "${REV_IDS}${DRAFT_FILTER:+draft:$DRAFT_FILTER}${PLAN_FILTER:+plan:$PLAN_FILTER}" \
    --argjson inc "$INCLUDE_DRIFTED" '{
      kind: "undo", plan_id: $id, operator: $op, customer_id: $cid, customer_name: "",
      api_version: $ver, draft_sha256: null, selection: $sel, flags: {include_drifted: $inc}, actions: $actions}')
  local vrc=0
  plan=$(plan_validate_only "$plan") || vrc=$?
  [ "$vrc" -eq 3 ] && exit 3
  plan=$(plan_finalize_and_write "$plan")
  audit_paths

  local plan_id code valid
  plan_id=$(printf '%s' "$plan" | jq -r '.plan_id')
  code=$(printf '%s' "$plan" | jq -r '.confirm_code')
  valid=$(printf '%s' "$plan" | jq '[.actions[] | select(.status == "valid")] | length')
  printf '%b\n' "${BOLD}═══ Google Ads Copilot — UNDO PLAN (API ${GADS_API_VERSION}) ═══${NC}"
  echo "Account: ${cid}"
  echo ""
  plan_print_table "$plan"
  echo ""
  echo "Plan ID:  ${plan_id}"
  echo "Plan:     ${PLANS_DIR}/${plan_id}.json"
  echo "Expires:  $(printf '%s' "$plan" | jq -r '.expires_at') (15 minutes)"
  if [ "$valid" -eq 0 ]; then
    echo ""
    echo "No undo actions can run (drifted or invalid). Nothing to commit."
    exit 1
  fi
  echo ""
  echo "This will reverse ${valid} live change(s) on account ${cid} when committed."
  echo "CONFIRM CODE: ${code}"
  echo ""
  echo "To undo, after the human confirms this code in the conversation:"
  echo "  $(basename "$0") commit ${plan_id} --confirm ${code}"
  if [ -n "${_GADS_PLAN_ID_OUT:-}" ]; then printf '%s\n' "$plan_id" > "$_GADS_PLAN_ID_OUT"; fi
}

cmd_commit() {
  gads_refuse_if_read_only
  gads_require_workspace
  local file plan
  file=$(plan_file_for "$TARGET")
  plan=$(plan_check_commit "$file" undo "$CONFIRM_CODE") || exit $?
  plan_update_file "$file" --arg at "$(gads_now_iso)" '.commit_started_at = $at'

  local cid plan_id n i action status result rc idx ok=0 done_n=0 attempted=0 results="[]"
  cid=$(printf '%s' "$plan" | jq -r '.customer_id')
  plan_id=$(printf '%s' "$plan" | jq -r '.plan_id')
  n=$(printf '%s' "$plan" | jq '.actions | length')
  audit_session_start Undo "$(printf '%s' "$plan" | jq -r '.selection')" "$cid" "-" "$n" "$plan_id"
  printf '%b\n' "${BOLD}═══ Google Ads Copilot — UNDO COMMIT ${plan_id} ═══${NC}"

  i=0
  while [ "$i" -lt "$n" ]; do
    action=$(printf '%s' "$plan" | jq -c ".actions[$i]")
    idx=$(printf '%s' "$action" | jq -r '.index')
    local type target detail rev
    type=$(printf '%s' "$action" | jq -r '.type')
    target=$(printf '%s' "$action" | jq -r '.target')
    detail=$(printf '%s' "$action" | jq -r '.detail // ""')
    rev=$(printf '%s' "$action" | jq -r '.rev_id')
    status=$(printf '%s' "$action" | jq -r '.status')
    if [ "$status" != "valid" ]; then
      audit_log_row "$idx" "$type" "$target" "$detail" "skipped (${status})" "$rev"
      echo "  [${idx}] ${type} ${rev}: skipped (${status})"
      i=$((i + 1)); continue
    fi
    attempted=$((attempted + 1))
    rc=0
    result=$(commit_one_action "$cid" "$action") || rc=$?
    [ "$rc" -eq 3 ] && exit 3
    local note
    case "$(printf '%s' "$result" | jq -r '.status')" in
      applied)
        ok=$((ok + 1)); done_n=$((done_n + 1))
        registry_mark_undone "$rev" "$plan_id" || echo "ERROR: could not update registry for ${rev}" >&2
        note="undone + verified"; result=$(printf '%s' "$result" | jq -c '.status = "undone"') ;;
      applied_unverified)
        done_n=$((done_n + 1))
        note="undo_unverified (record stays active)"; result=$(printf '%s' "$result" | jq -c '.status = "undo_unverified"') ;;
      drifted)
        note=$(printf '%s' "$result" | jq -r '"drifted, skipped (expected \(.expected_state | tojson), live \(.live_state | tojson))"') ;;
      *)
        note=$(printf '%s' "$result" | jq -r '"failed: \(.error)"') ;;
    esac
    audit_log_row "$idx" "$type" "$target" "$detail" "$note" "$rev"
    echo "  [${idx}] ${type} ${rev}: ${note}"
    results=$(printf '%s' "$results" | jq -c --arg id "$rev" --argjson r "$result" '. + [$r + {id: $id}]')
    i=$((i + 1))
  done

  audit_session_end "- **Attempted:** ${attempted}
- **Undone + verified:** ${ok}
- **Unverified (still active):** $((done_n - ok))
- **Drifted / failed:** $((attempted - done_n))"
  plan_update_file "$file" --arg at "$(gads_now_iso)" --argjson r "$results" '.committed_at = $at | .results = $r'
  echo ""
  echo "Audit:    ${_SESSION_FILE}"
  if [ "$ok" -eq "$attempted" ]; then echo "Result: all ${attempted} undo action(s) verified."; exit 0
  elif [ "$done_n" -gt 0 ]; then echo "Result: PARTIAL — ${ok}/${attempted} verified."; exit 4
  else echo "Result: nothing undone."; exit 1; fi
}

cmd_legacy() {
  if ! gads_have_tty; then
    gads_die 2 "No interactive terminal: refusing to prompt (stdin is never read). Use:
    $(basename "$0") plan <rev-id>
    $(basename "$0") commit <undo-plan-id> --confirm <code>"
  fi
  echo "NOTE: '$(basename "$0") <rev-id>' is deprecated; it runs 'plan' and then asks on this terminal."
  local idfile pid answer
  idfile=$(mktemp "${TMPDIR:-/tmp}/gads-planid.XXXXXX")
  ( _GADS_PLAN_ID_OUT="$idfile" cmd_plan ) || { rm -f "$idfile"; exit 1; }
  pid=$(cat "$idfile"); rm -f "$idfile"
  [ -n "$pid" ] || exit 1
  answer=$(gads_read_tty "Type the confirm code to undo (anything else cancels): ")
  if [ "$answer" != "$(jq -r '.confirm_code' "$(plan_file_for "$pid")")" ]; then echo "Cancelled."; exit 1; fi
  TARGET="$pid"; CONFIRM_CODE="$answer"; cmd_commit
}

case "$CMD" in
  plan) cmd_plan ;;
  commit) [ -n "$TARGET" ] || { usage >&2; exit 2; }; cmd_commit ;;
  "")
    if [ -n "$REV_IDS$DRAFT_FILTER" ]; then cmd_legacy; else usage >&2; exit 2; fi ;;
esac
