#!/usr/bin/env bash
# plan.sh — shared plan → commit machinery for gads-apply.sh and gads-undo.sh.
#
# A plan is a JSON file in $GADS_WORKSPACE/audit-trail/plans/<plan-id>.json.
# Each action carries: id, type, label, resolved ids, state_ref, pre_state,
# post_state, mutation {endpoint, operation}, status (valid|noop|invalid|drifted),
# code, reason, validate_only.
#
# checksum = sha256(jq -S -c {kind, customer_id, api_version, draft_sha256,
#            actions[{id,type,status,resolved,state_ref,pre_state,post_state,mutation}]})
# confirm code = first 8 hex of the checksum. Commit refuses unless the human's
# code matches, the plan is < 15 min old, unchanged, and not yet committed.

if [ -n "${_GADS_PLAN_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_GADS_PLAN_LOADED=1

_gads_plan_lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=api-mutate.sh
source "${_gads_plan_lib}/api-mutate.sh"
# shellcheck source=api-verify.sh
source "${_gads_plan_lib}/api-verify.sh"
# shellcheck source=audit-write.sh
source "${_gads_plan_lib}/audit-write.sh"

plan_checksum() {
  printf '%s' "$1" | jq -S -c '{
      kind, customer_id, api_version, draft_sha256,
      actions: [.actions[] | {id, type, status, resolved, state_ref, pre_state, post_state, mutation}]
    }' | gads_sha256
}

# Finalize (expiry, checksum, confirm code) and write; prints the finalized JSON.
plan_finalize_and_write() {
  local plan="$1" created_epoch checksum file
  created_epoch=$(gads_now_epoch)
  plan=$(printf '%s' "$plan" | jq -c --arg c "$(gads_iso_from_epoch "$created_epoch")" \
    --arg e "$(gads_iso_from_epoch $((created_epoch + GADS_PLAN_TTL_SECONDS)))" \
    '. + {created_at: $c, expires_at: $e, commit_started_at: null, committed_at: null}')
  checksum=$(plan_checksum "$plan")
  plan=$(printf '%s' "$plan" | jq -c --arg s "$checksum" '. + {checksum: $s, confirm_code: ($s[0:8])}')
  audit_init
  file="${PLANS_DIR}/$(printf '%s' "$plan" | jq -r '.plan_id').json"
  printf '%s' "$plan" | jq -S . > "$file"
  printf '%s\n' "$plan"
}

plan_file_for() {
  audit_paths
  case "$1" in
    */*) printf '%s\n' "$1" ;;
    *.json) printf '%s/%s\n' "$PLANS_DIR" "$1" ;;
    *) printf '%s/%s.json\n' "$PLANS_DIR" "$1" ;;
  esac
}

# Rewrite a plan file atomically with a jq filter.
plan_update_file() {
  local file="$1" tmp
  shift
  tmp=$(mktemp "${file}.XXXXXX")
  jq -S "$@" "$file" > "$tmp" && mv -f "$tmp" "$file"
}

# plan_check_commit FILE KIND CODE → validates; prints plan JSON or exits 2.
plan_check_commit() {
  local file="$1" kind="$2" code="$3" plan
  [ -f "$file" ] || gads_die 2 "Plan not found: ${file}. Run the plan step first."
  plan=$(jq -c . "$file") || gads_die 2 "Plan file is not valid JSON: ${file}"
  [ "$(printf '%s' "$plan" | jq -r '.kind')" = "$kind" ] || gads_die 2 "Plan ${file} is not a ${kind} plan."
  if [ "$(printf '%s' "$plan" | jq -r '(.committed_at // .commit_started_at) != null')" = "true" ]; then
    gads_die 2 "Plan $(printf '%s' "$plan" | jq -r .plan_id) was already committed. Make a new plan."
  fi
  local expires now
  expires=$(gads_epoch_from_iso "$(printf '%s' "$plan" | jq -r '.expires_at')") || gads_die 2 "Plan has no valid expires_at."
  now=$(gads_now_epoch)
  if [ "$now" -gt "$expires" ]; then
    gads_die 2 "Plan expired at $(printf '%s' "$plan" | jq -r .expires_at) (plans live 15 minutes). Run the plan step again."
  fi
  [ -n "$code" ] || gads_die 2 "Missing --confirm <code>. Show the plan to the human and use the code they confirm."
  local stored actual
  stored=$(printf '%s' "$plan" | jq -r '.checksum')
  actual=$(plan_checksum "$plan")
  [ "$stored" = "$actual" ] || gads_die 2 "Plan file was modified after it was created (checksum mismatch). Make a new plan."
  [ "$(gads_lower "$code")" = "$(printf '%s' "$stored" | cut -c1-8)" ] || gads_die 2 "Confirm code does not match this plan. Nothing was changed."
  printf '%s\n' "$plan"
}

plan_print_table() {
  local plan="$1"
  printf '%-4s %-26s %-34s %-34s %s\n' "#" "Action" "Target" "Detail" "Status"
  printf '%-4s %-26s %-34s %-34s %s\n' "---" "--------------------------" "----------------------------------" "----------------------------------" "------"
  printf '%s' "$plan" | jq -r '.actions[] | [(.index|tostring), .type, (.target // ""), (.detail // ""),
      (.status + (if .status == "valid" then "" else ": " + (.reason // .code // "") end))] | @tsv' |
  while IFS="$(printf '\t')" read -r idx type target detail status; do
    printf '%-4s %-26s %-34s %-34s %s\n' "$idx" "$type" "$(printf '%s' "$target" | cut -c1-34)" "$(printf '%s' "$detail" | cut -c1-34)" "$status"
  done
}

# Run validateOnly for every valid action; failures become invalid (duplicates → noop).
plan_validate_only() {
  local plan="$1" cid n i action result
  cid=$(printf '%s' "$plan" | jq -r '.customer_id')
  n=$(printf '%s' "$plan" | jq '.actions | length')
  i=0
  while [ "$i" -lt "$n" ]; do
    action=$(printf '%s' "$plan" | jq -c ".actions[$i]")
    if [ "$(printf '%s' "$action" | jq -r '.status')" = "valid" ]; then
      result=$(gads_mutate "$cid" "$(printf '%s' "$action" | jq -c '.mutation')" 1) || return $?
      plan=$(printf '%s' "$plan" | jq -c --argjson i "$i" --argjson r "$result" '
        .actions[$i] |= (
          if $r.success then . + {validate_only: {ok: true}}
          elif $r.already_exists then . + {status: "noop", code: "already_exists", reason: "already exists (server)", validate_only: {ok: false, error: $r.error}}
          else . + {status: "invalid", code: "validate_only_failed", reason: ("server rejected: " + $r.error), validate_only: {ok: false, error: $r.error}} end)')
    fi
    i=$((i + 1))
  done
  printf '%s\n' "$plan"
}

# Execute one planned action: drift check → mutate → verify.
# Prints {"status":applied|applied_unverified|drifted|failed|already_exists,
#         "resource_name","live_state","verify_state","verify_ref","error"}.
commit_one_action() {
  local cid="$1" action="$2"
  local ref pre post live rc=0
  ref=$(printf '%s' "$action" | jq -c '.state_ref')
  pre=$(printf '%s' "$action" | jq -c '.pre_state')
  post=$(printf '%s' "$action" | jq -c '.post_state')

  live=$(gads_read_state "$cid" "$ref") || rc=$?
  [ "$rc" -eq 3 ] && return 3
  if [ "$rc" -ne 0 ]; then
    jq -n -c '{status: "failed", error: "could not read live state before mutating (see stderr)"}'
    return 0
  fi
  if ! gads_state_matches "$pre" "$live"; then
    jq -n -c --argjson l "$live" --argjson p "$pre" '{status: "drifted", live_state: $l, expected_state: $p, error: "live state differs from the plan"}'
    return 0
  fi

  local result
  result=$(gads_mutate "$cid" "$(printf '%s' "$action" | jq -c '.mutation')" 0) || return $?
  if [ -z "${GADS_HTTP_MOCK_DIR:-}" ]; then
    sleep "$GADS_MUTATION_DELAY_SECONDS"
  fi
  if [ "$(printf '%s' "$result" | jq -r '.success')" != "true" ]; then
    if [ "$(printf '%s' "$result" | jq -r '.already_exists')" = "true" ]; then
      printf '%s' "$result" | jq -c '{status: "already_exists", error: .error}'
    else
      printf '%s' "$result" | jq -c '{status: "failed", error: .error, request_id: .request_id}'
    fi
    return 0
  fi

  local rn verify_ref verify vrc=0
  rn=$(printf '%s' "$result" | jq -r '.resource_name')
  verify_ref=$(printf '%s' "$action" | jq -c --arg rn "$rn" '
    if (.type == "ADD_NEGATIVE_CAMPAIGN") and $rn != "" then {kind: "criterion", resource: "campaign_criterion", resource_name: $rn}
    elif (.type == "ADD_NEGATIVE_ADGROUP") and $rn != "" then {kind: "criterion", resource: "ad_group_criterion", resource_name: $rn}
    else .state_ref end')
  verify=$(gads_read_state "$cid" "$verify_ref") || vrc=$?
  [ "$vrc" -eq 3 ] && return 3
  if [ "$vrc" -eq 0 ] && gads_state_matches "$post" "$verify"; then
    jq -n -c --arg rn "$rn" --argjson v "$verify" --argjson vr "$verify_ref" \
      '{status: "applied", resource_name: $rn, verify_state: $v, verify_ref: $vr}'
  else
    [ -n "$verify" ] || verify='null'
    jq -n -c --arg rn "$rn" --argjson v "$verify" --argjson vr "$verify_ref" \
      '{status: "applied_unverified", resource_name: $rn, verify_state: $v, verify_ref: $vr, error: "post-mutation state did not match the plan"}'
  fi
}
