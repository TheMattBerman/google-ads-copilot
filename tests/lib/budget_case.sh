#!/usr/bin/env bash
# budget_case.sh — run one budget-guardrail case through the REAL
# `gads-apply.sh plan` (mocked HTTP, temp workspace) and print
#   {"allowed":bool,"reason":"<gate or code>|ok","net_delta_micros":N}
#
# Input (stdin): the "input" object of an evals/apply_cases.json budget case:
#   {"tracking_confidence":"high","pending_tracking_drafts":false,
#    "meta":{"budget_policy":{...}}, "force":false,
#    "actions":[{"current_micros":N,"proposed_micros":N,"max_pct_change":30,
#                "cooldown_days":7,"days_since_last_change":30}, ...]}
#
# Used by tests/test_apply_plan.sh (plan_budget_*) and evals/run.py, so the
# eval suite exercises the bash guardrails instead of a re-implementation.
set -euo pipefail

# shellcheck source=assert.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/assert.sh"

INPUT=$(cat)
t_setup
trap 'rm -rf "$T"' EXIT

CID=1234567890
tc=$(printf '%s' "$INPUT" | jq -r '.tracking_confidence // "high"')
pending=$(printf '%s' "$INPUT" | jq -r '.pending_tracking_drafts // false')

cat > "$GADS_WORKSPACE/account.md" <<EOF
# Account Profile
- Customer ID: 123-456-7890
- Tracking confidence: ${tc}
EOF
{
  echo "# Draft Queue"
  echo ""
  echo "## Proposed"
  [ "$pending" = "true" ] && echo "- [ ] 2026-12-06-tracking-fix.md — P0 | fix duplicate conversion tracking"
  echo ""
  echo "## Approved"
  echo ""
  echo "## Applied"
} > "$GADS_WORKSPACE/drafts/_index.md"

# Mock: one campaign per action ("Campaign 1" → id 501, budget 9501, ...).
printf '%s' "$INPUT" | jq --arg cid "$CID" '{
  routes: [ .actions | to_entries[] | (.key + 1) as $n | {
    match: ["FROM campaign WHERE campaign.name = '\''Campaign \($n)'\''"],
    response: {http_code: 200, body: [{results: [{
      campaign: {resourceName: "customers/\($cid)/campaigns/\(500 + $n)", id: "\(500 + $n)", name: "Campaign \($n)", status: "ENABLED"},
      campaignBudget: {resourceName: "customers/\($cid)/campaignBudgets/\(9500 + $n)", amountMicros: (.value.current_micros | tostring), explicitlyShared: false}
    }]}]}
  } ]
}' > "$GADS_HTTP_MOCK_DIR/POST__customers_${CID}_googleAds:searchStream.json"
printf '%s\n' '{"http_code":200,"body":{}}' > "$GADS_HTTP_MOCK_DIR/POST__customers_${CID}_campaignBudgets:mutate.json"

# Registry: a prior budget change N days ago (only when the case says so).
mkdir -p "$GADS_WORKSPACE/audit-trail"
# shellcheck source=../../scripts/lib/env.sh
source "$REPO_ROOT/scripts/lib/env.sh"
now=$(gads_now_epoch)
printf '%s' "$INPUT" | jq --arg cid "$CID" --argjson now "$now" '{version: 2, reversals: [
  .actions | to_entries[] | select((.value.days_since_last_change // 999) < 999) | (.key + 1) as $n | {
    id: "rev-20261101-00000\($n)", action: "SET_CAMPAIGN_DAILY_BUDGET", accountId: $cid,
    campaignId: "\(500 + $n)", campaignName: "Campaign \($n)", status: "active",
    appliedAt: (($now - (.value.days_since_last_change * 86400)) | todate)
  } ]}' > "$GADS_WORKSPACE/audit-trail/reversal-registry.json"

DRAFT="$GADS_WORKSPACE/drafts/budget-case.md"
printf '%s' "$INPUT" | jq '{
  draft_version: "0.3", customer_id: "1234567890", customer_name: "Acme Equipment Co.",
  approved_by: "Test Approver", approved_at: "2026-12-07T11:55:00Z",
  meta: (.meta // {}),
  actions: [ .actions | to_entries[] | (.key + 1) as $n | {
    id: "b\($n)", type: "SET_CAMPAIGN_DAILY_BUDGET", reason: "eval case",
    targets: {campaign_name: "Campaign \($n)", proposed_daily_budget_micros: .value.proposed_micros},
    guardrails: {max_pct_change: (.value.max_pct_change // 30), cooldown_days: (.value.cooldown_days // 7)}
  } ]
}' > "$T/manifest.json"
{
  echo "# Draft: budget eval case"
  echo "Status: approved"
  echo ""
  echo "## Apply Manifest"
  echo ""
  echo '```json'
  cat "$T/manifest.json"
  echo '```'
} > "$DRAFT"

extra=""
[ "$(printf '%s' "$INPUT" | jq -r '.force // false')" = "true" ] && extra="--override-cooldown"
rc=0
# shellcheck disable=SC2086
out=$("$APPLY" plan "$DRAFT" $extra 2>&1) || rc=$?

gate=$(printf '%s\n' "$out" | sed -n 's/^BLOCKED (gate: \([a-z_]*\)).*/\1/p' | head -1)
if [ -n "$gate" ]; then
  jq -n -c --arg r "$gate" '{allowed: false, reason: $r}'
  exit 0
fi
plan_id=$(plan_id_from "$out")
if [ -z "$plan_id" ]; then
  printf '%s\n' "$out" >&2
  jq -n -c --argjson rc "$rc" '{allowed: false, reason: "error", rc: $rc}'
  exit 0
fi
jq -c '
  ([.actions[] | select(.status == "invalid") | select(.code != "budget_set_blocked") | .code] | first) as $code
  | if $code then {allowed: false, reason: $code}
    else {allowed: true, reason: "ok", net_delta_micros: ([.actions[] | .budget.delta_micros] | add)} end
' "$GADS_WORKSPACE/audit-trail/plans/${plan_id}.json"
