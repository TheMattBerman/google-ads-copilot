#!/usr/bin/env bash
# gads-apply.sh — apply an approved draft to Google Ads in two phases.
#
#   gads-apply.sh plan <draft> [--workspace DIR] [--override-cooldown] [--account-mismatch-ok]
#       Validate the manifest, require approval, resolve ids, read live pre-state,
#       apply guardrails, send every mutation with validateOnly, write a plan file,
#       print the dry-run table and a CONFIRM CODE. Changes nothing.
#   gads-apply.sh commit <plan-id> --confirm <code> [--confirm-budgets] [--workspace DIR]
#       Re-check live state per action (skip on drift), mutate, verify, log each
#       action immediately, write reversal records, mark the draft applied.
#   gads-apply.sh convert <legacy-draft>     print a proposed ## Apply Manifest block
#   gads-apply.sh review <draft>             local review (no API calls)
#   gads-apply.sh --parse-only <draft>       print parsed draft JSON
#   gads-apply.sh --dry-run <draft>          alias for plan
#   gads-apply.sh <draft>                    deprecated: plan, then prompt on the terminal
#                                            (interactive TTY only; never reads stdin)
#
# Exit codes: 0 ok · 1 failed / blocked / nothing applied · 2 refused (approval,
# account, workspace, confirm code, expiry, read-only…) · 3 offline guard ·
# 4 partial commit.
#
# Environment: GOOGLE_APPLICATION_CREDENTIALS, GOOGLE_ADS_LOGIN_CUSTOMER_ID (optional),
# GOOGLE_ADS_DEVELOPER_TOKEN (optional; sunset by Google), GADS_WORKSPACE, GADS_OPERATOR,
# GADS_API_VERSION, GADS_READ_ONLY=1 (refuse every commit).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/plan.sh
source "$SCRIPT_DIR/lib/plan.sh"
# shellcheck source=lib/parse-draft.sh
source "$SCRIPT_DIR/lib/parse-draft.sh"

usage() {
  sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
}

CMD=""
TARGET=""
CONFIRM_CODE=""
CONFIRM_BUDGETS=false
OVERRIDE_COOLDOWN=false
ACCOUNT_MISMATCH_OK=false

while [ $# -gt 0 ]; do
  case "$1" in
    plan|commit|convert|review)
      if [ -z "$CMD" ]; then CMD="$1"; else TARGET="$1"; fi; shift ;;
    --dry-run) CMD="plan"; shift ;;
    --parse-only) CMD="parse"; shift ;;
    --workspace) GADS_WORKSPACE="${2:?--workspace needs a directory}"; shift 2 ;;
    --confirm) CONFIRM_CODE="${2:-}"; shift 2 ;;
    --confirm-budgets) CONFIRM_BUDGETS=true; shift ;;
    --override-cooldown) OVERRIDE_COOLDOWN=true; shift ;;
    --account-mismatch-ok) ACCOUNT_MISMATCH_OK=true; shift ;;
    --force) gads_die 2 "--force was removed. Use --override-cooldown (budget cooldown only; recorded in the plan)." ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    *) TARGET="$1"; shift ;;
  esac
done
[ -n "$CMD" ] || CMD="legacy"
[ -n "$TARGET" ] || { usage >&2; exit 2; }

resolve_draft_path() {
  local d="$1"
  if [ -f "$d" ]; then
    (cd "$(dirname "$d")" && printf '%s/%s\n' "$(pwd)" "$(basename "$d")")
    return 0
  fi
  gads_resolve_workspace
  if [ -f "$GADS_WORKSPACE/drafts/$(basename "$d")" ]; then
    printf '%s\n' "$GADS_WORKSPACE/drafts/$(basename "$d")"
    return 0
  fi
  gads_die 1 "Draft file not found: $d"
}

# ═════════════════════════════════════════════════════════════════════════
# Guardrail helpers
# ═════════════════════════════════════════════════════════════════════════
_tracking_confidence_ok_for_budgets() {
  local account_file="$GADS_WORKSPACE/account.md" tc
  [ -f "$account_file" ] || return 1
  tc=$(gads_markdown_field "$account_file" "Tracking confidence" 2>/dev/null || true)
  tc=$(printf '%s' "$tc" | tr '[:upper:]' '[:lower:]' | sed -e 's/^[[:space:]]*\[\{0,1\}//' -e 's/\]\{0,1\}[[:space:]]*$//')
  # The template placeholder "[High | Medium | Low | Broken]" must never count as High.
  case "$tc" in
    *'|'*) return 1 ;;
  esac
  tc=$(printf '%s' "$tc" | awk '{print $1}')
  case "$tc" in
    high|medium) return 0 ;;
    *) return 1 ;;
  esac
}

_has_pending_tracking_drafts() {
  local index_file="$GADS_WORKSPACE/drafts/_index.md"
  # Fail closed: if we cannot tell, assume tracking work is pending.
  [ -f "$index_file" ] || return 0
  awk '
    $0 == "## Proposed" { sec = "p"; next }
    $0 == "## Approved" { sec = "a"; next }
    /^## / { sec = ""; next }
    /^[[:space:]]*<!--/ { next }
    (sec == "p" || sec == "a") && tolower($0) ~ /tracking/ { found = 1 }
    END { exit(found ? 0 : 1) }
  ' "$index_file"
}

_pct_change_int() {
  awk -v c="$1" -v p="$2" 'BEGIN {
    pct = ((p - c) / c) * 100.0
    if (pct >= 0) { print int(pct + 0.5) } else { print int(pct - 0.5) }
  }'
}

_abs_int() { local n="$1"; [ "$n" -lt 0 ] && n=$((-n)); printf '%s\n' "$n"; }

# Last budget change (epoch) for account + campaign id; cooldown counts every
# applied change, including ones that were later undone (the budget did move).
_last_budget_change_epoch() {
  local cid="$1" campaign_id="$2" last
  audit_paths
  [ -f "$REGISTRY_FILE" ] || return 0
  last=$(jq -r --arg a "$cid" --arg c "$campaign_id" '
    [.reversals[]? | select(.action == "SET_CAMPAIGN_DAILY_BUDGET" and ((.accountId // "") | tostring) == $a
       and ((.campaignId // "") | tostring) == $c) | .appliedAt] | sort | last // empty' "$REGISTRY_FILE")
  [ -n "$last" ] || return 0
  # Unparseable timestamps fail closed (treated as "just now").
  gads_epoch_from_iso "$last" || gads_now_epoch
}

# ═════════════════════════════════════════════════════════════════════════
# Resolve one manifest action into a plan action
# ═════════════════════════════════════════════════════════════════════════
# Prints the plan action JSON. Returns 1 on a lookup *error* (aborts the plan).
_invalid() {
  # _invalid ACTION CODE REASON
  printf '%s' "$1" | jq -c --arg c "$2" --arg r "$3" '. + {status: "invalid", code: $c, reason: $r}'
}

_one_match() {
  # _one_match LOOKUP_JSON WHAT NAME → prints "ok" | "none" | "ambiguous:N"
  local n
  n=$(printf '%s' "$1" | jq -r '.count')
  if [ "$n" -eq 1 ]; then echo ok
  elif [ "$n" -eq 0 ]; then echo none
  else echo "ambiguous:$n"; fi
}

resolve_action() {
  local cid="$1" a="$2"
  local mtype campaign adgroup keyword match base
  mtype=$(printf '%s' "$a" | jq -r '.manifest_type')
  campaign=$(printf '%s' "$a" | jq -r '.campaign')
  adgroup=$(printf '%s' "$a" | jq -r '.adgroup // ""')
  keyword=$(printf '%s' "$a" | jq -r '.keyword // ""')
  match=$(printf '%s' "$a" | jq -r '.match_type')

  base=$(printf '%s' "$a" | jq -c --arg t "$mtype" '{
      index, id: .manifest_id, type: $t, reason_text: .reason,
      targets: {campaign, adgroup, keyword, match_type, proposed_daily_budget_micros},
      guardrails, resolved: {}, state_ref: null, pre_state: null, post_state: null, mutation: null,
      target: (if $t == "SET_CAMPAIGN_DAILY_BUDGET" or $t == "ADD_NEGATIVE_CAMPAIGN" then "Campaign: " + .campaign
               elif $t == "PAUSE_ADGROUP" then "Campaign: " + .campaign
               else "AG: " + .adgroup + " (" + .campaign + ")" end),
      detail: (if $t == "SET_CAMPAIGN_DAILY_BUDGET" then "" elif $t == "PAUSE_ADGROUP" then .adgroup
               else "\"" + .keyword + "\" [" + .match_type + "]" end),
      status: "valid", code: "ok", reason: ""
    }')

  local lc m campaign_id
  lc=$(lookup_campaign "$cid" "$campaign") || return $?
  m=$(_one_match "$lc")
  case "$m" in
    none) _invalid "$base" not_found "campaign not found: \"$campaign\""; return 0 ;;
    ambiguous:*) _invalid "$base" ambiguous "ambiguous: ${m#ambiguous:} matches (campaigns named \"$campaign\")"; return 0 ;;
  esac
  campaign_id=$(printf '%s' "$lc" | jq -r '.rows[0].campaign_id')
  base=$(printf '%s' "$base" | jq -c --argjson r "$(printf '%s' "$lc" | jq -c '.rows[0]')" \
    '.resolved += {campaign_id: $r.campaign_id, campaign_resource_name: $r.campaign_resource_name}')

  local la adgroup_id adgroup_rn adgroup_status
  case "$mtype" in
    ADD_NEGATIVE_ADGROUP|PAUSE_KEYWORD|PAUSE_ADGROUP)
      la=$(lookup_adgroup "$cid" "$campaign_id" "$adgroup") || return $?
      m=$(_one_match "$la")
      case "$m" in
        none) _invalid "$base" not_found "ad group not found in \"$campaign\": \"$adgroup\""; return 0 ;;
        ambiguous:*) _invalid "$base" ambiguous "ambiguous: ${m#ambiguous:} matches (ad groups named \"$adgroup\")"; return 0 ;;
      esac
      adgroup_id=$(printf '%s' "$la" | jq -r '.rows[0].adgroup_id')
      adgroup_rn=$(printf '%s' "$la" | jq -r '.rows[0].adgroup_resource_name')
      adgroup_status=$(printf '%s' "$la" | jq -r '.rows[0].status')
      base=$(printf '%s' "$base" | jq -c --arg id "$adgroup_id" --arg rn "$adgroup_rn" \
        '.resolved += {adgroup_id: $id, adgroup_resource_name: $rn}')
      ;;
  esac

  local ref state op
  case "$mtype" in
    ADD_NEGATIVE_CAMPAIGN|ADD_NEGATIVE_ADGROUP)
      if [ "$mtype" = "ADD_NEGATIVE_CAMPAIGN" ]; then
        ref=$(jq -n -c --arg c "$campaign_id" --arg t "$keyword" --arg m "$match" '{kind: "negative_campaign", campaign_id: $c, text: $t, match_type: $m}')
        op=$(gads_op_add_negative_campaign "$cid" "$campaign_id" "$keyword" "$match")
      else
        ref=$(jq -n -c --arg a "$adgroup_id" --arg t "$keyword" --arg m "$match" '{kind: "negative_adgroup", adgroup_id: $a, text: $t, match_type: $m}')
        op=$(gads_op_add_negative_adgroup "$cid" "$adgroup_id" "$keyword" "$match")
      fi
      state=$(gads_read_state "$cid" "$ref") || return $?
      base=$(printf '%s' "$base" | jq -c --argjson ref "$ref" --argjson op "$op" \
        '. + {state_ref: $ref, pre_state: {negative_exists: false}, post_state: {negative_exists: true}, mutation: $op}')
      if [ "$(printf '%s' "$state" | jq -r '.negative_exists')" = "true" ]; then
        printf '%s' "$base" | jq -c --arg rn "$(printf '%s' "$state" | jq -r '.resource_name')" \
          '. + {status: "noop", code: "already_exists", reason: "already exists", resolved: (.resolved + {existing_resource_name: $rn})}'
      else
        printf '%s\n' "$base"
      fi
      ;;
    PAUSE_KEYWORD)
      local lk kw_rn kw_status
      lk=$(lookup_keyword "$cid" "$adgroup_id" "$keyword" "$match") || return $?
      m=$(_one_match "$lk")
      case "$m" in
        none) _invalid "$base" not_found "keyword not found: \"$keyword\" [$match] in \"$adgroup\""; return 0 ;;
        ambiguous:*) _invalid "$base" ambiguous "ambiguous: ${m#ambiguous:} matches (keyword \"$keyword\" [$match])"; return 0 ;;
      esac
      kw_rn=$(printf '%s' "$lk" | jq -r '.rows[0].resource_name')
      kw_status=$(printf '%s' "$lk" | jq -r '.rows[0].status')
      ref=$(jq -n -c --arg rn "$kw_rn" '{kind: "keyword", resource_name: $rn}')
      op=$(gads_op_set_status "adGroupCriteria:mutate" "$kw_rn" PAUSED)
      base=$(printf '%s' "$base" | jq -c --argjson ref "$ref" --argjson op "$op" --arg rn "$kw_rn" \
        '. + {state_ref: $ref, pre_state: {status: "ENABLED"}, post_state: {status: "PAUSED"}, mutation: $op}
         | .resolved += {criterion_resource_name: $rn}')
      case "$kw_status" in
        ENABLED) printf '%s\n' "$base" ;;
        PAUSED) printf '%s' "$base" | jq -c '. + {status: "noop", code: "already_paused", reason: "already paused"}' ;;
        *) _invalid "$base" bad_status "keyword status is ${kw_status}, expected ENABLED" ;;
      esac
      ;;
    PAUSE_ADGROUP)
      ref=$(jq -n -c --arg rn "$adgroup_rn" '{kind: "adgroup", resource_name: $rn}')
      op=$(gads_op_set_status "adGroups:mutate" "$adgroup_rn" PAUSED)
      base=$(printf '%s' "$base" | jq -c --argjson ref "$ref" --argjson op "$op" \
        '. + {state_ref: $ref, pre_state: {status: "ENABLED"}, post_state: {status: "PAUSED"}, mutation: $op}')
      case "$adgroup_status" in
        ENABLED) printf '%s\n' "$base" ;;
        PAUSED) printf '%s' "$base" | jq -c '. + {status: "noop", code: "already_paused", reason: "already paused"}' ;;
        *) _invalid "$base" bad_status "ad group status is ${adgroup_status}, expected ENABLED" ;;
      esac
      ;;
    SET_CAMPAIGN_DAILY_BUDGET)
      local row budget_rn current shared proposed
      row=$(printf '%s' "$lc" | jq -c '.rows[0]')
      budget_rn=$(printf '%s' "$row" | jq -r '.budget_resource_name')
      current=$(printf '%s' "$row" | jq -r '.amount_micros')
      shared=$(printf '%s' "$row" | jq -r '.explicitly_shared')
      proposed=$(printf '%s' "$a" | jq -r '.proposed_daily_budget_micros')
      if [ -z "$budget_rn" ]; then _invalid "$base" not_found "campaign budget not found"; return 0; fi
      ref=$(jq -n -c --arg rn "$budget_rn" '{kind: "budget", resource_name: $rn}')
      op=$(gads_op_set_budget "$budget_rn" "$proposed")
      base=$(printf '%s' "$base" | jq -c --argjson ref "$ref" --argjson op "$op" --arg rn "$budget_rn" \
        --argjson cur "$current" --argjson prop "$proposed" '
        . + {state_ref: $ref, pre_state: {amount_micros: $cur, explicitly_shared: false},
             post_state: {amount_micros: $prop, explicitly_shared: false}, mutation: $op,
             budget: {current_micros: $cur, proposed_micros: $prop, delta_micros: ($prop - $cur)},
             detail: "\($cur) -> \($prop) micros"}
        | .resolved += {budget_resource_name: $rn}')
      if [ "$shared" = "true" ]; then _invalid "$base" shared_budget "shared campaign budgets are out of scope"; return 0; fi
      if [ "$current" -le 0 ]; then _invalid "$base" budget_unknown "current budget is 0/unknown"; return 0; fi

      local pct max_pct cooldown_days delta min_abs last_epoch age_days
      pct=$(_pct_change_int "$current" "$proposed")
      max_pct=$(printf '%s' "$a" | jq -r '.guardrails.max_pct_change // 30')
      cooldown_days=$(printf '%s' "$a" | jq -r '.guardrails.cooldown_days // 7')
      base=$(printf '%s' "$base" | jq -c --argjson p "$pct" '.budget.pct_change = $p | .detail += " (\($p)%)"')
      if [ "$(_abs_int "$pct")" -gt "${max_pct%.*}" ]; then
        _invalid "$base" max_pct_change "change of ${pct}% exceeds the ${max_pct}% cap"; return 0
      fi
      delta=$((proposed - current))
      min_abs=$(( (current * 5 + 99) / 100 ))
      [ "$min_abs" -lt 5000000 ] && min_abs=5000000
      if [ "$(_abs_int "$delta")" -lt "$min_abs" ]; then
        _invalid "$base" noop_delta "change below the minimum meaningful delta (${min_abs} micros)"; return 0
      fi
      last_epoch=$(_last_budget_change_epoch "$cid" "$campaign_id")
      if [ -n "$last_epoch" ]; then
        age_days=$(( ($(gads_now_epoch) - last_epoch) / 86400 ))
        if [ "$age_days" -lt "${cooldown_days%.*}" ]; then
          if $OVERRIDE_COOLDOWN; then
            base=$(printf '%s' "$base" | jq -c --argjson d "$age_days" '. + {cooldown_overridden: true, reason: "cooldown overridden (last change \($d)d ago)"}')
          else
            _invalid "$base" cooldown "last budget change ${age_days}d ago (cooldown ${cooldown_days}d)"; return 0
          fi
        fi
      fi
      printf '%s\n' "$base"
      ;;
  esac
}

# ═════════════════════════════════════════════════════════════════════════
# plan
# ═════════════════════════════════════════════════════════════════════════
blocked() {
  # blocked GATE MESSAGE
  echo "BLOCKED (gate: $1): $2" >&2
  echo "No plan was written. Nothing was changed." >&2
  exit 1
}

cmd_plan() {
  local draft
  draft=$(resolve_draft_path "$TARGET")
  gads_require_workspace

  if ! draft_has_manifest "$draft"; then
    gads_die 2 "Draft has no ## Apply Manifest: $(basename "$draft")
  Live writes need a manifest. Run: gads-apply.sh convert $draft
  then add the printed block to the draft and have a human approve it."
  fi
  local parsed
  parsed=$(parse_manifest "$draft") || exit 1

  # Approval: manifest approved_by/approved_at (schema 0.3) or "Status: approved".
  local approved_via=""
  if printf '%s' "$parsed" | jq -e '
      (.approved_by | type == "string" and length > 0 and (test("^\\s*<.*>\\s*$") | not) and (test("^\\[.*\\]$") | not))
      and (.approved_at | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T"))' >/dev/null; then
    approved_via="manifest"
  elif [ "$(printf '%s' "$parsed" | jq -r '.status' | tr '[:upper:]' '[:lower:]')" = "approved" ]; then
    approved_via="status"
  fi
  if [ -z "$approved_via" ]; then
    gads_die 2 "Draft is not approved: $(basename "$draft")
  A human must approve it first: set \"approved_by\": \"<name>\" and \"approved_at\": \"<ISO time>\"
  in the Apply Manifest (draft_version \"0.3\"), or change the header to 'Status: approved'.
  Agents: never fill these in unless the user explicitly approves this draft."
  fi

  local cid account_cid
  cid=$(printf '%s' "$parsed" | jq -r '.customer_id')
  if [ -f "$GADS_WORKSPACE/account.md" ]; then
    account_cid=$(gads_normalize_cid "$(gads_markdown_field "$GADS_WORKSPACE/account.md" "Customer ID")")
  else
    account_cid=""
  fi
  if [ "$account_cid" != "$cid" ]; then
    if $ACCOUNT_MISMATCH_OK; then
      gads_warn "draft customer ${cid} does not match workspace account '${account_cid:-missing}' (--account-mismatch-ok)"
    else
      gads_die 2 "Account mismatch: draft customer_id ${cid}, workspace/ads/account.md Customer ID '${account_cid:-missing}'.
  One account per workspace. Pass --account-mismatch-ok only if this is intentional (it is recorded in the plan)."
    fi
  fi

  local budget_count
  budget_count=$(printf '%s' "$parsed" | jq '[.actions[] | select(.type == "SET_CAMPAIGN_DAILY_BUDGET")] | length')
  if [ "$budget_count" -gt 0 ]; then
    _tracking_confidence_ok_for_budgets || blocked tracking_confidence "budget changes need Tracking confidence High or Medium in workspace/ads/account.md"
    if _has_pending_tracking_drafts; then
      blocked pending_tracking_drafts "a tracking draft is still Proposed/Approved in workspace/ads/drafts/_index.md (or the index is missing)"
    fi
  fi

  printf '%b\n' "${BOLD}═══ Google Ads Copilot — PLAN (API ${GADS_API_VERSION}) ═══${NC}"
  echo "Draft:    $(basename "$draft")"
  echo "Account:  $(printf '%s' "$parsed" | jq -r '.customer_name') (${cid})"
  echo "Approved: $( [ "$approved_via" = "manifest" ] && printf '%s' "$parsed" | jq -r '"by \(.approved_by) at \(.approved_at)"' || echo "Status: approved")"
  echo ""

  local n i actions="[]" a resolved rc
  n=$(printf '%s' "$parsed" | jq '.actions | length')
  i=0
  while [ "$i" -lt "$n" ]; do
    a=$(printf '%s' "$parsed" | jq -c ".actions[$i]")
    rc=0
    resolved=$(resolve_action "$cid" "$a") || rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "ERROR: lookup failed for action $(printf '%s' "$a" | jq -r .manifest_id); aborting. No plan was written." >&2
      [ "$rc" -eq 3 ] && exit 3
      exit 1
    fi
    actions=$(printf '%s' "$actions" | jq -c --argjson x "$resolved" '. + [$x]')
    i=$((i + 1))
  done

  # Budget actions are all-or-nothing: one invalid budget action blocks the set,
  # so a "neutral" reallocation can never become a net change.
  if [ "$budget_count" -gt 0 ]; then
    local bad_budget
    bad_budget=$(printf '%s' "$actions" | jq -r '[.[] | select(.type == "SET_CAMPAIGN_DAILY_BUDGET" and .status != "valid")] | length')
    if [ "$bad_budget" -gt 0 ]; then
      actions=$(printf '%s' "$actions" | jq -c '
        ([.[] | select(.type == "SET_CAMPAIGN_DAILY_BUDGET" and .status != "valid") | .id] | join(", ")) as $bad
        | map(if .type == "SET_CAMPAIGN_DAILY_BUDGET" and .status == "valid"
              then . + {status: "invalid", code: "budget_set_blocked", reason: "budget actions are all-or-nothing; blocked by \($bad)"}
              else . end)')
    else
      local sum_cur sum_prop net allow max_net net_pct
      sum_cur=$(printf '%s' "$actions" | jq '[.[] | select(.type == "SET_CAMPAIGN_DAILY_BUDGET") | .budget.current_micros] | add')
      sum_prop=$(printf '%s' "$actions" | jq '[.[] | select(.type == "SET_CAMPAIGN_DAILY_BUDGET") | .budget.proposed_micros] | add')
      net=$((sum_prop - sum_cur))
      allow=$(printf '%s' "$parsed" | jq -r '.meta.budget_policy.allow_net_increase // false')
      max_net=$(printf '%s' "$parsed" | jq -r '.meta.budget_policy.max_net_increase_pct // 10')
      if [ "$net" -ne 0 ]; then
        if [ "$net" -gt 0 ] && [ "$allow" = "true" ]; then
          net_pct=$(_pct_change_int "$sum_cur" "$sum_prop")
          if [ "$net_pct" -gt "${max_net%.*}" ]; then
            blocked net_increase_cap "net budget increase +${net_pct}% exceeds max_net_increase_pct ${max_net}% (current ${sum_cur}, proposed ${sum_prop} micros)"
          fi
        else
          blocked budget_neutrality "budget draft is not budget-neutral (current ${sum_cur}, proposed ${sum_prop} micros). Set meta.budget_policy.allow_net_increase=true only for an intentional, bounded increase."
        fi
      fi
    fi
  fi

  local draft_sha plan_salt plan
  draft_sha=$(gads_sha256_file "$draft")
  plan_salt="apply:${draft_sha}"
  gads_new_hex "$plan_salt"
  plan=$(jq -n -c \
    --arg id "plan-$(gads_compact_now)-${GADS_LAST_HEX}" \
    --arg op "$(gads_operator)" --arg draft "$draft" --arg dname "$(basename "$draft")" \
    --arg sha "$draft_sha" --arg cid "$cid" --arg cname "$(printf '%s' "$parsed" | jq -r '.customer_name')" \
    --arg ver "$GADS_API_VERSION" --arg via "$approved_via" \
    --argjson approval "$(printf '%s' "$parsed" | jq -c '{approved_by, approved_at, header_status: .status}')" \
    --argjson oc "$OVERRIDE_COOLDOWN" --argjson amo "$ACCOUNT_MISMATCH_OK" \
    --argjson meta "$(printf '%s' "$parsed" | jq -c '.meta')" \
    --argjson actions "$actions" '{
      kind: "apply", plan_id: $id, operator: $op, draft_path: $draft, draft_name: $dname,
      draft_sha256: $sha, customer_id: $cid, customer_name: $cname, api_version: $ver,
      approval: ($approval + {via: $via}),
      flags: {override_cooldown: $oc, account_mismatch_ok: $amo},
      budget_policy: ($meta.budget_policy // {}),
      actions: $actions
    }')

  local vrc=0
  plan=$(plan_validate_only "$plan") || vrc=$?
  [ "$vrc" -eq 3 ] && exit 3
  [ "$vrc" -eq 0 ] || gads_die 1 "validateOnly pass failed; no plan written."

  plan=$(plan_finalize_and_write "$plan")
  audit_paths
  local plan_id code valid noop budgets
  plan_id=$(printf '%s' "$plan" | jq -r '.plan_id')
  code=$(printf '%s' "$plan" | jq -r '.confirm_code')
  valid=$(printf '%s' "$plan" | jq '[.actions[] | select(.status == "valid")] | length')
  noop=$(printf '%s' "$plan" | jq '[.actions[] | select(.status == "noop")] | length')
  budgets=$(printf '%s' "$plan" | jq '[.actions[] | select(.status == "valid" and .type == "SET_CAMPAIGN_DAILY_BUDGET")] | length')

  plan_print_table "$plan"
  echo ""
  local vo_note="server-side validateOnly: passed for every valid action"
  [ "$valid" -gt 0 ] || vo_note="nothing sent to validateOnly"
  echo "Valid: ${valid}  No-op: ${noop}  Invalid: $(printf '%s' "$plan" | jq '[.actions[] | select(.status == "invalid")] | length')  (${vo_note})"
  if [ "$budgets" -gt 0 ]; then
    printf '%s' "$plan" | jq -r '[.actions[] | select(.type == "SET_CAMPAIGN_DAILY_BUDGET" and .status == "valid") | .budget] |
      "Budget: current \(map(.current_micros) | add) -> proposed \(map(.proposed_micros) | add) micros (net \(map(.delta_micros) | add))"'
  fi
  $OVERRIDE_COOLDOWN && echo "NOTE: --override-cooldown is recorded in this plan."
  echo ""
  echo "Plan ID:  ${plan_id}"
  echo "Plan:     ${PLANS_DIR}/${plan_id}.json"
  echo "Expires:  $(printf '%s' "$plan" | jq -r '.expires_at') (15 minutes)"

  if [ "$valid" -eq 0 ]; then
    echo ""
    if [ "$noop" -gt 0 ] && [ "$(printf '%s' "$plan" | jq '[.actions[] | select(.status == "invalid")] | length')" -eq 0 ]; then
      echo "Nothing to commit: every action is already in the requested state."
      exit 0
    fi
    echo "No valid actions. Nothing to commit."
    exit 1
  fi

  echo ""
  echo "This will make REAL changes to Google Ads account ${cid} when committed."
  echo "CONFIRM CODE: ${code}"
  echo ""
  local budget_flag=""
  [ "$budgets" -gt 0 ] && budget_flag=" --confirm-budgets"
  echo "To apply, after the human confirms this code in the conversation:"
  echo "  $(basename "$0") commit ${plan_id} --confirm ${code}${budget_flag}"
  if [ -n "${_GADS_PLAN_ID_OUT:-}" ]; then
    printf '%s\n' "$plan_id" > "$_GADS_PLAN_ID_OUT"
  fi
}

# ═════════════════════════════════════════════════════════════════════════
# commit
# ═════════════════════════════════════════════════════════════════════════
_mark_draft_applied() {
  local draft="$1" plan_id="$2" revs="$3" now day name index tmp
  now=$(gads_now_iso)
  day=$(printf '%s' "$now" | cut -c1-10)
  name=$(basename "$draft")
  if [ -f "$draft" ]; then
    printf '\nApplied: %s via plan %s (%s)\n' "$now" "$plan_id" "${revs:-no reversal records}" >> "$draft"
  fi
  index="$GADS_WORKSPACE/drafts/_index.md"
  [ -f "$index" ] || return 0
  tmp=$(mktemp "${index}.XXXXXX")
  awk -v name="$name" -v day="$day" -v plan="$plan_id" '
    BEGIN { moved = "" }
    $0 == "## Applied" { sec = "applied" }
    /^## / && $0 != "## Applied" { sec = "" }
    sec != "applied" && index($0, name) > 0 && /^[[:space:]]*- / {
      line = $0
      sub(/- \[ \]/, "- [x]", line)
      moved = line " (applied " day " via " plan ")"
      next
    }
    { lines[++n] = $0 }
    END {
      inserted = 0
      for (i = 1; i <= n; i++) {
        print lines[i]
        if (!inserted && moved != "" && lines[i] == "## Applied") {
          # keep an HTML comment line directly under the heading
          if (i + 1 <= n && lines[i + 1] ~ /^<!--/) { i++; print lines[i] }
          print moved; inserted = 1
        }
      }
      if (!inserted && moved != "") { print ""; print "## Applied"; print moved }
    }' "$index" > "$tmp" && mv -f "$tmp" "$index"
}

cmd_commit() {
  gads_refuse_if_read_only
  gads_require_workspace
  local file plan
  file=$(plan_file_for "$TARGET")
  plan=$(plan_check_commit "$file" apply "$CONFIRM_CODE") || exit $?

  local draft draft_sha
  draft=$(printf '%s' "$plan" | jq -r '.draft_path')
  [ -f "$draft" ] || gads_die 2 "Draft file is gone: ${draft}"
  draft_sha=$(gads_sha256_file "$draft")
  if [ "$draft_sha" != "$(printf '%s' "$plan" | jq -r '.draft_sha256')" ]; then
    gads_die 2 "Draft changed since the plan was made ($(basename "$draft")). Run plan again."
  fi
  local budgets
  budgets=$(printf '%s' "$plan" | jq '[.actions[] | select(.status == "valid" and .type == "SET_CAMPAIGN_DAILY_BUDGET")] | length')
  if [ "$budgets" -gt 0 ] && ! $CONFIRM_BUDGETS; then
    gads_die 2 "This plan changes ${budgets} budget(s). Add --confirm-budgets after the human confirms the budget change."
  fi

  plan_update_file "$file" --arg at "$(gads_now_iso)" '.commit_started_at = $at'

  local cid cname plan_id n i action idx type target detail result status revs="" applied=0 ok=0 attempted=0
  cid=$(printf '%s' "$plan" | jq -r '.customer_id')
  cname=$(printf '%s' "$plan" | jq -r '.customer_name')
  plan_id=$(printf '%s' "$plan" | jq -r '.plan_id')
  n=$(printf '%s' "$plan" | jq '.actions | length')

  audit_session_start Apply "$(basename "$draft")" "$cid" "$cname" "$n" "$plan_id"
  printf '%b\n' "${BOLD}═══ Google Ads Copilot — COMMIT ${plan_id} ═══${NC}"

  local results="[]"
  i=0
  while [ "$i" -lt "$n" ]; do
    action=$(printf '%s' "$plan" | jq -c ".actions[$i]")
    idx=$(printf '%s' "$action" | jq -r '.index')
    type=$(printf '%s' "$action" | jq -r '.type')
    target=$(printf '%s' "$action" | jq -r '.target')
    detail=$(printf '%s' "$action" | jq -r '.detail')
    status=$(printf '%s' "$action" | jq -r '.status')
    if [ "$status" != "valid" ]; then
      audit_log_row "$idx" "$type" "$target" "$detail" "skipped (${status}: $(printf '%s' "$action" | jq -r '.reason'))" "-"
      echo "  [${idx}] ${type} ${detail}: skipped (${status})"
      i=$((i + 1))
      continue
    fi
    attempted=$((attempted + 1))
    local rc=0
    result=$(commit_one_action "$cid" "$action") || rc=$?
    if [ "$rc" -eq 3 ]; then
      audit_log_row "$idx" "$type" "$target" "$detail" "failed: offline guard" "-"
      exit 3
    fi
    status=$(printf '%s' "$result" | jq -r '.status')
    local rev="-"
    case "$status" in
      applied|applied_unverified)
        applied=$((applied + 1))
        [ "$status" = "applied" ] && ok=$((ok + 1))
        next_reversal_id "${plan_id}:$(printf '%s' "$action" | jq -r '.id')"
        rev="$GADS_LAST_ID"
        local record
        record=$(jq -n -c --argjson a "$action" --argjson r "$result" --arg id "$rev" --arg cid "$cid" \
          --arg at "$(gads_now_iso)" --arg by "$(gads_operator)" --arg draft "$(basename "$draft")" --arg plan "$plan_id" '
          ($a.type) as $t
          | ({ADD_NEGATIVE_CAMPAIGN: "ADD_NEGATIVE", ADD_NEGATIVE_ADGROUP: "ADD_NEGATIVE"}[$t] // $t) as $legacy
          | {
              id: $id, action: $legacy, manifestType: $t, manifestId: $a.id,
              keyword: (if $t == "SET_CAMPAIGN_DAILY_BUDGET" then "-" else ($a.targets.keyword // "") end),
              matchType: ($a.targets.match_type // "N/A"),
              scope: (if $t == "ADD_NEGATIVE_CAMPAIGN" or $t == "SET_CAMPAIGN_DAILY_BUDGET" then "CAMPAIGN" else "AD_GROUP" end),
              campaignName: $a.targets.campaign, campaignId: $a.resolved.campaign_id,
              adgroupName: $a.targets.adgroup, adgroupId: ($a.resolved.adgroup_id // null),
              accountId: $cid, appliedAt: $at, appliedBy: $by, draftSource: $draft, planId: $plan,
              reversalAction: ({ADD_NEGATIVE_CAMPAIGN: "REMOVE_NEGATIVE_CAMPAIGN", ADD_NEGATIVE_ADGROUP: "REMOVE_NEGATIVE_ADGROUP",
                                PAUSE_KEYWORD: "ENABLE_KEYWORD", PAUSE_ADGROUP: "ENABLE_ADGROUP",
                                SET_CAMPAIGN_DAILY_BUDGET: "RESTORE_CAMPAIGN_DAILY_BUDGET"}[$t]),
              resourceName: (if ($r.resource_name // "") != "" then $r.resource_name else ($a.state_ref.resource_name // "") end),
              reversalResourceName: (if ($t | startswith("ADD_NEGATIVE")) then $r.resource_name else ($a.state_ref.resource_name // "") end),
              budgetResourceName: ($a.resolved.budget_resource_name // null),
              beforeMicros: ($a.pre_state.amount_micros // null), afterMicros: ($a.post_state.amount_micros // null),
              beforeState: $a.pre_state, afterState: $a.post_state,
              stateRef: (if ($t | startswith("ADD_NEGATIVE")) then $r.verify_ref else $a.state_ref end),
              verified: ($r.status == "applied"),
              status: "active", undoneAt: null, undoPlanId: null
            }')
        registry_add_record "$record" || echo "ERROR: could not write reversal record ${rev}" >&2
        revs="${revs:+$revs, }$rev"
        ;;
      already_exists) ok=$((ok + 1)) ;;
    esac
    local note
    note=$(printf '%s' "$result" | jq -r '
      if .status == "applied" then "applied + verified"
      elif .status == "applied_unverified" then "applied, NOT verified: \(.error)"
      elif .status == "drifted" then "drifted, skipped (expected \(.expected_state | tojson), live \(.live_state | tojson))"
      elif .status == "already_exists" then "already exists"
      else "failed: \(.error)" end')
    audit_log_row "$idx" "$type" "$target" "$detail" "$note" "$rev"
    echo "  [${idx}] ${type} ${detail}: ${note}${rev:+ }$( [ "$rev" != "-" ] && echo "($rev)")"
    results=$(printf '%s' "$results" | jq -c --arg id "$(printf '%s' "$action" | jq -r .id)" --argjson r "$result" --arg rev "$rev" \
      '. + [$r + {id: $id, reversal_id: $rev}]')
    i=$((i + 1))
  done

  local drifted failed unverified
  unverified=$(printf '%s' "$results" | jq '[.[] | select(.status == "applied_unverified")] | length')
  drifted=$(printf '%s' "$results" | jq '[.[] | select(.status == "drifted")] | length')
  failed=$(printf '%s' "$results" | jq '[.[] | select(.status == "failed")] | length')
  audit_session_end "- **Attempted:** ${attempted}
- **Applied + verified:** ${ok}
- **Applied, unverified:** ${unverified}
- **Drifted (skipped):** ${drifted}
- **Failed:** ${failed}
- **Reversal IDs:** ${revs:-none}"

  plan_update_file "$file" --arg at "$(gads_now_iso)" --argjson r "$results" '.committed_at = $at | .results = $r'
  if [ "$applied" -gt 0 ]; then
    _mark_draft_applied "$draft" "$plan_id" "$revs"
  fi

  echo ""
  echo "Audit:    ${_SESSION_FILE}"
  echo "Registry: ${REGISTRY_FILE}"
  if [ -n "$revs" ]; then
    echo "Undo:     gads-undo.sh plan --plan ${plan_id}   (then commit with its confirm code)"
  fi
  if [ "$ok" -eq "$attempted" ]; then
    echo "Result: all ${attempted} action(s) applied and verified."
    exit 0
  elif [ "$applied" -gt 0 ]; then
    echo "Result: PARTIAL — ${ok}/${attempted} applied and verified. See the session log."
    exit 4
  else
    echo "Result: nothing applied (${drifted} drifted, ${failed} failed)."
    exit 1
  fi
}

# ═════════════════════════════════════════════════════════════════════════
# Deprecated interactive mode: plan, then prompt on /dev/tty (never stdin)
# ═════════════════════════════════════════════════════════════════════════
cmd_legacy() {
  if ! gads_have_tty; then
    gads_die 2 "No interactive terminal: refusing to prompt for confirmation (stdin is never read).
  Use the two-step flow instead:
    $(basename "$0") plan <draft>
    $(basename "$0") commit <plan-id> --confirm <code>"
  fi
  echo "NOTE: '$(basename "$0") <draft>' is deprecated; it runs 'plan' and then asks on this terminal."
  local idfile newest
  idfile=$(mktemp "${TMPDIR:-/tmp}/gads-planid.XXXXXX")
  ( _GADS_PLAN_ID_OUT="$idfile" cmd_plan ) || { rm -f "$idfile"; exit 1; }
  newest=""
  if [ -s "$idfile" ]; then newest=$(plan_file_for "$(cat "$idfile")"); fi
  rm -f "$idfile"
  [ -n "$newest" ] || exit 0
  local code budgets answer
  code=$(jq -r '.confirm_code' "$newest")
  budgets=$(jq '[.actions[] | select(.status == "valid" and .type == "SET_CAMPAIGN_DAILY_BUDGET")] | length' "$newest")
  answer=$(gads_read_tty "Type the confirm code to apply (anything else cancels): ")
  if [ "$answer" != "$code" ]; then
    echo "Cancelled. No changes made."
    exit 1
  fi
  if [ "$budgets" -gt 0 ]; then
    answer=$(gads_read_tty "This changes budgets. Type 'confirm budgets' to proceed: ")
    [ "$answer" = "confirm budgets" ] || { echo "Cancelled. No changes made."; exit 1; }
    CONFIRM_BUDGETS=true
  fi
  TARGET=$(jq -r '.plan_id' "$newest")
  CONFIRM_CODE="$code"
  cmd_commit
}

case "$CMD" in
  plan) cmd_plan ;;
  commit) cmd_commit ;;
  convert) convert_legacy_draft "$(resolve_draft_path "$TARGET")" ;;
  review) exec "$SCRIPT_DIR/gads-review.sh" "$TARGET" ;;
  parse) parse_draft "$(resolve_draft_path "$TARGET")" | jq . ;;
  legacy) cmd_legacy ;;
esac
