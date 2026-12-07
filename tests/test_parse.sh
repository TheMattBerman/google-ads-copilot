#!/usr/bin/env bash
# test_parse.sh — strict manifest validation, legacy parsing, convert.
# shellcheck disable=SC2010  # ls | grep on known, generated file names
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

# Write a manifest draft with the given actions JSON (and optional extra top-level JSON).
_manifest_draft() {
  # _manifest_draft FILE ACTIONS_JSON [CUSTOMER_ID] [EXTRA_JSON]
  local file="$1" actions="$2" cid="${3:-1234567890}" extra="${4:-}"
  [ -n "$extra" ] || extra='{}'
  {
    echo "# Draft: parse test"
    echo "Status: approved"
    echo ""
    echo "## Apply Manifest"
    echo ""
    echo '```json'
    jq -n --argjson a "$actions" --arg cid "$cid" --argjson x "$extra" \
      '{draft_version: "0.3", customer_id: $cid, customer_name: "Acme", approved_by: "T", approved_at: "2026-12-07T11:00:00Z", actions: $a} + $x'
    echo '```'
  } > "$file"
}

_parse() {
  bash -c 'source "$1/scripts/apply-layer/lib/parse-draft.sh"; parse_draft "$2"' _ "$REPO_ROOT" "$1"
}

NEG='{"id":"n1","type":"ADD_NEGATIVE_CAMPAIGN","targets":{"campaign_name":"Brand Search","keyword_text":"jobs","match_type":"phrase"}}'

manifest_rejects_string_micros() {
  t_setup
  _manifest_draft "$T/d.md" '[
    {"id":"b1","type":"SET_CAMPAIGN_DAILY_BUDGET","targets":{"campaign_name":"A","proposed_daily_budget_micros":"50000000"}},
    {"id":"b2","type":"SET_CAMPAIGN_DAILY_BUDGET","targets":{"campaign_name":"B","proposed_daily_budget_micros":40000000}},
    {"id":"b3","type":"SET_CAMPAIGN_DAILY_BUDGET","targets":{"campaign_name":"C","proposed_daily_budget_micros":12.5}}]'
  local out err rc=0
  out=$(_parse "$T/d.md" 2>"$T/err") || rc=$?
  err=$(cat "$T/err")
  assert_exit 1 "$rc"
  assert_eq "" "$out" "no partial output"
  assert_contains "$err" "b1"
  assert_contains "$err" "proposed_daily_budget_micros"
  assert_contains "$err" "b3"
  assert_not_contains "$err" "b2:"
}

manifest_rejects_empty_required() {
  t_setup
  _manifest_draft "$T/d.md" '[{"id":"n1","type":"ADD_NEGATIVE_CAMPAIGN","targets":{"campaign_name":"","keyword_text":"jobs","match_type":"PHRASE"}},
    {"id":"n2","type":"ADD_NEGATIVE_ADGROUP","targets":{"campaign_name":"A","keyword_text":"jobs","match_type":"FUZZY"}}]'
  local rc=0
  _parse "$T/d.md" >/dev/null 2>"$T/err" || rc=$?
  assert_exit 1 "$rc"
  assert_file_contains "$T/err" "n1"
  assert_file_contains "$T/err" "campaign_name"
  assert_file_contains "$T/err" "adgroup_name"
  assert_file_contains "$T/err" "match_type"
}

manifest_max_actions() {
  t_setup
  local acts
  acts=$(jq -n -c --argjson n "$NEG" '[range(0; 51) | . as $i | $n | .id = "n\($i)"]')
  _manifest_draft "$T/d.md" "$acts"
  local rc=0
  _parse "$T/d.md" >/dev/null 2>"$T/err" || rc=$?
  assert_exit 1 "$rc"
  assert_file_contains "$T/err" "50"
  acts=$(jq -n -c --argjson n "$NEG" '[range(0; 50) | . as $i | $n | .id = "n\($i)"]')
  _manifest_draft "$T/d.md" "$acts"
  assert_eq 50 "$(_parse "$T/d.md" | jq .action_count)"
  _manifest_draft "$T/d.md" '[]'
  rc=0; _parse "$T/d.md" >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc"
}

manifest_customer_id() {
  t_setup
  _manifest_draft "$T/d.md" "[$NEG]" "123-456-7890"
  assert_eq 1234567890 "$(_parse "$T/d.md" | jq -r .customer_id)"
  _manifest_draft "$T/d.md" "[$NEG]" "123-456-789"
  local rc=0
  _parse "$T/d.md" >/dev/null 2>"$T/err" || rc=$?
  assert_exit 1 "$rc"
  assert_file_contains "$T/err" "customer_id"
  assert_file_contains "$T/err" "123456789"
}

manifest_duplicate_ids() {
  t_setup
  _manifest_draft "$T/d.md" "[$NEG, $NEG]"
  local rc=0
  _parse "$T/d.md" >/dev/null 2>"$T/err" || rc=$?
  assert_exit 1 "$rc"
  assert_file_contains "$T/err" "n1"
  grep -qi "duplicate\|unique" "$T/err" || fail "duplicate id not reported: $(cat "$T/err")"
}

manifest_bad_type_and_policy() {
  t_setup
  _manifest_draft "$T/d.md" '[{"id":"x1","type":"DELETE_CAMPAIGN","targets":{"campaign_name":"A"}}]' 1234567890 \
    '{"meta":{"budget_policy":{"max_net_increase_pct":45}}}'
  local rc=0
  _parse "$T/d.md" >/dev/null 2>"$T/err" || rc=$?
  assert_exit 1 "$rc"
  assert_file_contains "$T/err" "x1"
  assert_file_contains "$T/err" "max_net_increase_pct"
}

manifest_valid_normalizes() {
  t_setup
  _manifest_draft "$T/d.md" "[$NEG]"
  local out
  out=$(_parse "$T/d.md")
  assert_eq manifest "$(printf '%s' "$out" | jq -r .mode)"
  assert_eq PHRASE "$(printf '%s' "$out" | jq -r '.actions[0].match_type')"
  assert_eq "Brand Search" "$(printf '%s' "$out" | jq -r '.actions[0].campaign')"
}

legacy_last_line_kept() {
  t_setup
  cat > "$T/d.md" <<'MD'
# Draft: legacy
Status: proposed

## Section A: Negatives to ADD

### Negative 1: "jobs"
- **Match type:** PHRASE
- **Scope:** Campaign "Brand"
MD
  local out
  out=$(_parse "$T/d.md")
  assert_eq legacy "$(printf '%s' "$out" | jq -r .mode)"
  assert_eq Brand "$(printf '%s' "$out" | jq -r '.actions[0].campaign')"
}

legacy_no_campaign_inference() {
  t_setup
  cp "$FIXTURES/drafts/legacy-negatives.md" "$T/d.md"
  local out
  out=$(_parse "$T/d.md")
  # The negative has a scope; the pause names no campaign and must not borrow "Brand Search".
  assert_eq 1 "$(printf '%s' "$out" | jq '.actions | length')"
  assert_eq ADD_NEGATIVE "$(printf '%s' "$out" | jq -r '.actions[0].type')"
  assert_eq 1 "$(printf '%s' "$out" | jq '.unparseable | length')"
  assert_contains "$(printf '%s' "$out" | jq -c '.unparseable[0]')" "cheap widgets"
  assert_not_contains "$(printf '%s' "$out" | jq -c '.unparseable[0]')" "Brand Search"
}

legacy_convert() {
  t_setup
  local out json
  out=$("$APPLY" convert "$FIXTURES/drafts/legacy-negatives.md")
  assert_contains "$out" "## Apply Manifest"
  json=$(printf '%s\n' "$out" | awk '/^```json/{f=1; next} /^```/{f=0} f')
  printf '%s' "$json" | jq -e . >/dev/null || fail "convert did not emit valid JSON"
  assert_eq ADD_NEGATIVE_CAMPAIGN "$(printf '%s' "$json" | jq -r '.actions[0].type')"
  assert_eq "1234567890" "$(printf '%s' "$json" | jq -r '.customer_id')"
  assert_eq "" "$(printf '%s' "$json" | jq -r '.approved_by')" "convert never approves"
  assert_contains "$out" "cheap widgets"
  # The converted block parses once filled in (and is strict).
  { echo "# Draft"; echo; printf '%s\n' "$out"; } > "$T/converted.md"
  assert_eq 1 "$(_parse "$T/converted.md" | jq .action_count)"
}

legacy_plan_refused() {
  t_setup apply_basic
  local d out rc=0
  d=$(t_draft legacy-negatives.md)
  out=$("$APPLY" plan "$d" 2>&1) || rc=$?
  assert_exit 2 "$rc"
  assert_contains "$out" "gads-apply.sh convert"
  assert_eq 0 "$(mock_count 'true')" "no API calls for a legacy draft"
}

parse_bash32_syntax() {
  # Bash-4-only constructs must not appear in shipped scripts (macOS /bin/bash is 3.2).
  local hits
  hits=$(cd "$REPO_ROOT" && git ls-files '*.sh' | xargs grep -nE '\$\{[A-Za-z_][A-Za-z0-9_]*(,,|\^\^)\}|\bmapfile\b|\breadarray\b|declare -A|&>>|\[-[0-9]+\]' 2>/dev/null | grep -v 'tests/test_parse.sh' || true)
  assert_eq "" "$hits" "bash-4-only syntax"
}

run_tests manifest_rejects_string_micros manifest_rejects_empty_required manifest_max_actions manifest_customer_id \
  manifest_duplicate_ids manifest_bad_type_and_policy manifest_valid_normalizes legacy_last_line_kept \
  legacy_no_campaign_inference legacy_convert legacy_plan_refused parse_bash32_syntax
