#!/usr/bin/env bash
# parse-draft.sh — read drafts.
#
#   parse_draft DRAFT          → JSON. Manifest drafts are validated strictly (all-or-nothing);
#                                legacy markdown drafts are parsed for review/convert only.
#   parse_manifest DRAFT       → strict manifest JSON, or exit status 1 with every error on stderr.
#   convert_legacy_draft DRAFT → prints a proposed "## Apply Manifest" block.
#
# Only an Apply Manifest can drive a live write (`gads-apply.sh plan`). The legacy
# markdown parser never guesses: an action without an explicit campaign (and ad
# group, for ad-group scope) is reported as unparseable.
#
# Manifest schema: drafts/ACTION-MANIFEST.md (draft_version "0.2" or "0.3";
# "0.3" adds approved_by / approved_at).

if [ -n "${_GADS_PARSE_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_GADS_PARSE_LOADED=1

# shellcheck source=config.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"

_first_quoted_value() {
  printf '%s\n' "$1" | sed -nE 's/^[^"]*"([^"]+)".*/\1/p' | head -1
}

# Print the body of the first "## " section whose heading matches the ERE,
# stopping before the next "## " heading (the last line is kept).
_md_section() {
  awk -v re="$2" '
    found && /^## / { exit }
    found { print; next }
    $0 ~ re { found = 1 }
  ' "$1"
}

draft_has_manifest() {
  grep -q '^## Apply Manifest[[:space:]]*$' "$1"
}

_extract_apply_manifest_json() {
  awk '
    /^## Apply Manifest[[:space:]]*$/ { in_section = 1; next }
    in_section && /^## / { exit }
    in_section && !in_json && /^```json[[:space:]]*$/ { in_json = 1; fence = "```"; next }
    in_section && !in_json && /^~~~json[[:space:]]*$/ { in_json = 1; fence = "~~~"; next }
    in_json && $0 == fence { exit }
    in_json { print }
  ' "$1"
}

parse_draft_header() {
  local draft_file="$1" customer_id customer_name status account_line
  account_line=$(grep -m1 '^Account:' "$draft_file" || true)
  customer_id=$(printf '%s\n' "$account_line" | sed -nE 's/.*\(([0-9]{3}-?[0-9]{3}-?[0-9]{4})\).*/\1/p' | tr -d '-')
  customer_name=$(printf '%s\n' "$account_line" | sed -e 's/^Account:[[:space:]]*//' -e 's/[[:space:]]*(.*//')
  status=$(grep -m1 '^Status:' "$draft_file" | sed -e 's/^Status:[[:space:]]*//' -e 's/[[:space:]]*$//' || true)
  jq -n -c --arg cid "$customer_id" --arg name "$customer_name" --arg status "$status" \
    '{customer_id: $cid, customer_name: $name, status: $status}'
}

# Strict manifest parse. All errors are collected and printed; nothing partial is emitted.
parse_manifest() {
  local draft_file="$1" manifest_json header
  manifest_json=$(_extract_apply_manifest_json "$draft_file")
  if [ -z "$(printf '%s' "$manifest_json" | tr -d '[:space:]')" ]; then
    echo "ERROR: ## Apply Manifest section has no \`\`\`json block: $draft_file" >&2
    return 1
  fi
  if ! printf '%s' "$manifest_json" | jq -e . >/dev/null 2>&1; then
    echo "ERROR: Apply Manifest is not valid JSON: $draft_file" >&2
    return 1
  fi
  header=$(parse_draft_header "$draft_file")

  local errors
  errors=$(printf '%s' "$manifest_json" | jq -r --argjson max "$GADS_MAX_ACTIONS_PER_SESSION" '
    def nes: type == "string" and length > 0;
    def allowed: ["ADD_NEGATIVE_CAMPAIGN","ADD_NEGATIVE_ADGROUP","PAUSE_KEYWORD","PAUSE_ADGROUP","SET_CAMPAIGN_DAILY_BUDGET"];
    def required($t):
      if $t == "ADD_NEGATIVE_CAMPAIGN" then ["campaign_name","keyword_text","match_type"]
      elif $t == "ADD_NEGATIVE_ADGROUP" then ["campaign_name","adgroup_name","keyword_text","match_type"]
      elif $t == "PAUSE_KEYWORD" then ["campaign_name","adgroup_name","keyword_text","match_type"]
      elif $t == "PAUSE_ADGROUP" then ["campaign_name","adgroup_name"]
      elif $t == "SET_CAMPAIGN_DAILY_BUDGET" then ["campaign_name"]
      else [] end;
    def err($id; $f; $p): "\($id): \($f): \($p)";
    if type != "object" then err("manifest"; "(root)"; "must be a JSON object") else
    . as $m
    | [
        (if (["0.2","0.3"] | index($m.draft_version // "")) == null
           then err("manifest"; "draft_version"; "must be \"0.2\" or \"0.3\" (got \($m.draft_version | tojson))") else empty end),
        (if ($m.customer_id | type) != "string" then err("manifest"; "customer_id"; "must be a string")
         elif ($m.customer_id | gsub("-"; "") | test("^[0-9]{10}$") | not)
           then err("manifest"; "customer_id"; "must be 10 digits (dashes allowed), got \($m.customer_id | tojson) (normalized: \($m.customer_id | gsub("-"; "") | tojson))")
         else empty end),
        (if ($m.actions | type) != "array" or ($m.actions | length) == 0 then err("manifest"; "actions"; "must be a non-empty array")
         elif ($m.actions | length) > $max then err("manifest"; "actions"; "\($m.actions | length) actions exceeds the per-session cap of \($max)")
         else empty end),
        (if ($m.meta.budget_policy.max_net_increase_pct? // null) != null then
           ($m.meta.budget_policy.max_net_increase_pct) as $p
           | if ($p | type) != "number" or $p < 0 or $p > 30 then err("manifest"; "meta.budget_policy.max_net_increase_pct"; "must be a number between 0 and 30") else empty end
         else empty end),
        (if ($m.meta.budget_policy.allow_net_increase? // null) != null and ($m.meta.budget_policy.allow_net_increase | type) != "boolean"
           then err("manifest"; "meta.budget_policy.allow_net_increase"; "must be true or false") else empty end),
        (if ($m.actions | type) == "array" then
          ( [$m.actions[] | .id? // empty | select(type == "string")] | group_by(.) | map(select(length > 1) | .[0])[]
            | err(.; "id"; "duplicate action id") ),
          ( $m.actions | to_entries[] | .key as $i | .value as $a
            | (if ($a | type) == "object" and ($a.id | nes) then $a.id else "action[\($i)]" end) as $id
            | if ($a | type) != "object" then err($id; "(action)"; "must be an object") else
              (if ($a.id | nes) | not then err($id; "id"; "required non-empty string") else empty end),
              (if (allowed | index($a.type // "")) == null then err($id; "type"; "must be one of \(allowed | join(", ")), got \($a.type | tojson)") else
                ( required($a.type)[] as $f
                  | if ($a.targets[$f]? | nes) then empty else err($id; "targets.\($f)"; "required non-empty string") end ),
                ( if (["ADD_NEGATIVE_CAMPAIGN","ADD_NEGATIVE_ADGROUP","PAUSE_KEYWORD"] | index($a.type)) != null
                     and ($a.targets.match_type? | nes)
                     and ((["EXACT","PHRASE","BROAD"] | index($a.targets.match_type | ascii_upcase)) == null)
                  then err($id; "targets.match_type"; "must be EXACT, PHRASE or BROAD") else empty end ),
                ( if $a.type == "SET_CAMPAIGN_DAILY_BUDGET" then
                    ($a.targets.proposed_daily_budget_micros?) as $b
                    | if ($b | type) != "number" or ($b | floor) != $b or $b <= 0
                      then err($id; "targets.proposed_daily_budget_micros"; "must be a positive integer JSON number, got \($b | tojson)") else empty end
                  else empty end ),
                ( ($a.guardrails? // {}) as $g
                  | (if ($g.max_pct_change? // null) != null and (($g.max_pct_change | type) != "number" or $g.max_pct_change <= 0)
                       then err($id; "guardrails.max_pct_change"; "must be a positive number") else empty end),
                    (if ($g.cooldown_days? // null) != null and (($g.cooldown_days | type) != "number" or $g.cooldown_days < 0)
                       then err($id; "guardrails.cooldown_days"; "must be a number >= 0") else empty end) )
              end)
            end )
         else empty end)
      ] | .[]
    end')

  if [ -n "$errors" ]; then
    {
      echo "ERROR: Apply Manifest is invalid ($(printf '%s\n' "$errors" | wc -l | tr -d ' ') problem(s)); nothing was accepted:"
      printf '%s\n' "$errors" | sed 's/^/  - /'
    } >&2
    return 1
  fi

  printf '%s' "$manifest_json" | jq -c --arg draft "$draft_file" --argjson header "$header" '
    . as $m
    | ($m.customer_id | gsub("-"; "")) as $cid
    | {
        mode: "manifest",
        draft_file: $draft,
        draft_version: $m.draft_version,
        customer_id: $cid,
        customer_id_input: $m.customer_id,
        customer_name: ($m.customer_name // $header.customer_name // ""),
        status: $header.status,
        approved_by: ($m.approved_by // ""),
        approved_at: ($m.approved_at // ""),
        meta: ($m.meta // {}),
        action_count: ($m.actions | length),
        actions: ($m.actions | to_entries | map(.key as $i | .value as $a | {
          index: ($i + 1),
          manifest_id: $a.id,
          manifest_type: $a.type,
          type: (if ($a.type | startswith("ADD_NEGATIVE")) then "ADD_NEGATIVE" else $a.type end),
          scope: (if $a.type == "ADD_NEGATIVE_ADGROUP" or $a.type == "PAUSE_KEYWORD" or $a.type == "PAUSE_ADGROUP" then "AD_GROUP" else "CAMPAIGN" end),
          campaign: $a.targets.campaign_name,
          adgroup: ($a.targets.adgroup_name // null),
          keyword: (if $a.type == "PAUSE_ADGROUP" then $a.targets.adgroup_name else ($a.targets.keyword_text // "") end),
          match_type: (if $a.targets.match_type then ($a.targets.match_type | ascii_upcase) else "N/A" end),
          proposed_daily_budget_micros: ($a.targets.proposed_daily_budget_micros // null),
          reason: ($a.reason // ""),
          risk: ($a.risk // ""),
          guardrails: ($a.guardrails // {})
        }))
      }'
}

# ── Legacy markdown parsing (review / convert only) ─────────────────────────
# Each emitted action carries "parse_error" (null when parseable).

_legacy_action() {
  # _legacy_action TYPE KEYWORD MATCH SCOPE CAMPAIGN ADGROUP REASON ERROR
  jq -n -c --arg type "$1" --arg kw "$2" --arg mt "$3" --arg scope "$4" \
    --arg campaign "$5" --arg adgroup "$6" --arg reason "$7" --arg err "$8" '{
      type: $type, keyword: $kw, match_type: ($mt | ascii_upcase), scope: $scope,
      campaign: $campaign, adgroup: (if $adgroup == "" then null else $adgroup end),
      reason: $reason, parse_error: (if $err == "" then null else $err end)
    }'
}

_parse_section_a() {
  local draft_file="$1" section
  section=$(_md_section "$draft_file" '^## Section A: Negatives to ADD')
  [ -n "$section" ] || return 0

  local have=0 kw="" mt="" scope="" campaign="" adgroup="" reason="" scope_raw=""
  _emit_neg() {
    [ "$have" -eq 1 ] || return 0
    local err=""
    if [ -z "$mt" ]; then err="missing match type"; fi
    case "$scope" in
      CAMPAIGN) [ -n "$campaign" ] || err="${err:+$err; }no explicit campaign" ;;
      AD_GROUP)
        [ -n "$campaign" ] || err="${err:+$err; }ad-group scope needs an explicit Campaign \"...\" too"
        [ -n "$adgroup" ] || err="${err:+$err; }no explicit ad group" ;;
      *) err="${err:+$err; }unsupported or missing scope (${scope_raw:-none})" ;;
    esac
    _legacy_action ADD_NEGATIVE "$kw" "$mt" "${scope:-UNKNOWN}" "$campaign" "$adgroup" "$reason" "$err"
  }

  while IFS= read -r line; do
    case "$line" in
      '### Negative '[0-9]*':'*)
        _emit_neg
        have=1; kw=$(_first_quoted_value "$line"); mt="" scope="" campaign="" adgroup="" reason="" scope_raw=""
        ;;
      '- **Match type:**'*)
        mt=$(printf '%s' "$line" | sed 's/.*\*\*Match type:\*\* *//' | tr '[:lower:]' '[:upper:]' | tr -d '[:space:]')
        case "$mt" in EXACT|PHRASE|BROAD) ;; *) mt="" ;; esac
        ;;
      '- **Scope:**'*)
        scope_raw=$(printf '%s' "$line" | sed 's/.*\*\*Scope:\*\* *//')
        case "$scope_raw" in
          *'Ad Group "'*)
            scope="AD_GROUP"
            adgroup=$(printf '%s\n' "$scope_raw" | sed -nE 's/.*Ad Group "([^"]+)".*/\1/p')
            campaign=$(printf '%s\n' "$scope_raw" | sed -nE 's/.*Campaign "([^"]+)".*/\1/p')
            ;;
          *'Campaign "'*)
            scope="CAMPAIGN"
            campaign=$(printf '%s\n' "$scope_raw" | sed -nE 's/.*Campaign "([^"]+)".*/\1/p')
            ;;
          *) scope="" ;;
        esac
        ;;
      '- **Reason:**'*)
        reason=$(printf '%s' "$line" | sed 's/.*\*\*Reason:\*\* *//' | cut -c1-200)
        ;;
    esac
  done <<EOF
$section
EOF
  _emit_neg
}

_parse_section_d() {
  local draft_file="$1" section
  section=$(_md_section "$draft_file" '^## Section D:')
  if [ -z "$section" ]; then
    section=$(_md_section "$draft_file" '^## .*CRITICAL.*KEYWORD.*RECOMMENDATION')
  fi
  [ -n "$section" ] || return 0

  local kw="" mt="" campaign="" adgroup="" lower upper
  while IFS= read -r line; do
    lower=$(printf '%s' "$line" | tr '[:upper:]' '[:lower:]')
    upper=$(printf '%s' "$line" | tr '[:lower:]' '[:upper:]')
    case "$line" in
      '#'*)
        case "$lower" in
          *pause*'"'*'"'*|*'"'*'"'*pause*)
            kw=$(_first_quoted_value "$line")
            mt=$(printf '%s\n' "$upper" | sed -nE 's/.*\[(EXACT|PHRASE|BROAD).*/\1/p' | head -1)
            campaign="" adgroup=""
            ;;
        esac
        ;;
    esac
    case "$line" in
      '- **Current state:**'*) adgroup=$(printf '%s\n' "$line" | sed -nE 's/.*in "([^"]+)".*/\1/p') ;;
      '- **Ad group:**'*) adgroup=$(_first_quoted_value "$line") ;;
      '- **Campaign:**'*) campaign=$(_first_quoted_value "$line") ;;
    esac
    case "$line" in
      '- **Recommendation:**'*)
        case "$upper" in
          *PAUSE*)
            if [ -n "$kw" ]; then
              local err=""
              [ -n "$campaign" ] || err="no explicit campaign (add '- **Campaign:** \"...\"'; campaigns are never inferred)"
              [ -n "$adgroup" ] || err="${err:+$err; }no explicit ad group"
              [ -n "$mt" ] || err="${err:+$err; }no explicit match type"
              _legacy_action PAUSE_KEYWORD "$kw" "$mt" AD_GROUP "$campaign" "$adgroup" "Recommended for pause in draft Section D" "$err"
              kw=""
            fi
            ;;
        esac
        ;;
    esac
  done <<EOF
$section
EOF
}

_parse_pause_sections() {
  local draft_file="$1" section

  section=$(_md_section "$draft_file" '^## Section A: Keywords to PAUSE')
  if [ -n "$section" ]; then
    local have=0 kw="" mt="" campaign="" adgroup="" reason="" status=""
    _emit_kw() {
      [ "$have" -eq 1 ] || return 0
      [ "$status" = "ENABLED" ] || return 0
      local err=""
      [ -n "$campaign" ] || err="no explicit campaign"
      [ -n "$adgroup" ] || err="${err:+$err; }no explicit ad group"
      [ -n "$mt" ] || err="${err:+$err; }no explicit match type"
      _legacy_action PAUSE_KEYWORD "$kw" "$mt" AD_GROUP "$campaign" "$adgroup" "$reason" "$err"
    }
    while IFS= read -r line; do
      case "$line" in
        '### Keyword Pause '[0-9]*':'*)
          _emit_kw
          have=1; kw=$(_first_quoted_value "$line")
          mt=$(printf '%s\n' "$line" | tr '[:lower:]' '[:upper:]' | sed -nE 's/.*\[(EXACT|PHRASE|BROAD).*/\1/p' | head -1)
          campaign="" adgroup="" reason="" status=""
          ;;
        '- **Campaign:**'*) campaign=$(_first_quoted_value "$line") ;;
        '- **Ad group:**'*) adgroup=$(_first_quoted_value "$line") ;;
        '- **Match type:**'*) mt=$(printf '%s' "$line" | sed 's/.*\*\*Match type:\*\* *//' | tr '[:lower:]' '[:upper:]' | tr -d '[:space:]') ;;
        '- **Current status:**'*) status=$(printf '%s' "$line" | sed 's/.*\*\*Current status:\*\* *//' | tr '[:lower:]' '[:upper:]' | tr -d '[:space:]') ;;
        '- **Problem:**'*) reason=$(printf '%s' "$line" | sed 's/.*\*\*Problem:\*\* *//' | cut -c1-200) ;;
      esac
    done <<EOF
$section
EOF
    _emit_kw
  fi

  section=$(_md_section "$draft_file" '^## Section B: Ad Groups to PAUSE')
  if [ -n "$section" ]; then
    local ghave=0 ag="" gcampaign="" greason="" gstatus=""
    _emit_ag() {
      [ "$ghave" -eq 1 ] || return 0
      [ "$gstatus" = "ENABLED" ] || return 0
      local err=""
      [ -n "$gcampaign" ] || err="no explicit campaign"
      _legacy_action PAUSE_ADGROUP "$ag" "N/A" AD_GROUP "$gcampaign" "$ag" "$greason" "$err"
    }
    while IFS= read -r line; do
      case "$line" in
        '### Ad Group Pause '[0-9]*':'*)
          _emit_ag
          ghave=1; ag=$(_first_quoted_value "$line"); gcampaign="" greason="" gstatus=""
          ;;
        '- **Campaign:**'*) gcampaign=$(_first_quoted_value "$line") ;;
        '- **Current status:**'*) gstatus=$(printf '%s' "$line" | sed 's/.*\*\*Current status:\*\* *//' | tr '[:lower:]' '[:upper:]' | tr -d '[:space:]') ;;
        '- **Problem:**'*) greason=$(printf '%s' "$line" | sed 's/.*\*\*Problem:\*\* *//' | cut -c1-200) ;;
      esac
    done <<EOF
$section
EOF
    _emit_ag
  fi
}

parse_legacy_draft() {
  local draft_file="$1" header all
  header=$(parse_draft_header "$draft_file")
  all=$( { _parse_section_a "$draft_file"; _parse_section_d "$draft_file"; _parse_pause_sections "$draft_file"; } | jq -s -c '
    unique_by([.type, .keyword, .match_type, .scope, .campaign, (.adgroup // "")] | tostring)')
  jq -n -c --argjson header "$header" --argjson all "$all" --arg draft "$draft_file" '
    ($all | map(select(.parse_error == null)) | to_entries | map(.value + {index: (.key + 1)})) as $ok
    | {
        mode: "legacy",
        draft_file: $draft,
        customer_id: $header.customer_id,
        customer_name: $header.customer_name,
        status: $header.status,
        action_count: ($ok | length),
        actions: $ok,
        unparseable: ($all | map(select(.parse_error != null)))
      }'
}

parse_draft() {
  local draft_file="$1"
  if [ ! -f "$draft_file" ]; then
    echo "ERROR: Draft file not found: $draft_file" >&2
    return 1
  fi
  if draft_has_manifest "$draft_file"; then
    parse_manifest "$draft_file"
  else
    parse_legacy_draft "$draft_file"
  fi
}

convert_legacy_draft() {
  local draft_file="$1" parsed
  parsed=$(parse_legacy_draft "$draft_file") || return 1
  local manifest
  manifest=$(printf '%s' "$parsed" | jq '
    def mid($t; $n): ({"ADD_NEGATIVE": "n", "PAUSE_KEYWORD": "k", "PAUSE_ADGROUP": "g"}[$t] // "a") + ($n | tostring);
    {
      draft_version: "0.3",
      customer_id: (.customer_id // ""),
      customer_name: (.customer_name // ""),
      approved_by: "",
      approved_at: "",
      actions: (.actions | to_entries | map(.value as $a | {
        id: mid($a.type; .key + 1),
        type: (if $a.type == "ADD_NEGATIVE" then (if $a.scope == "AD_GROUP" then "ADD_NEGATIVE_ADGROUP" else "ADD_NEGATIVE_CAMPAIGN" end) else $a.type end),
        reason: ($a.reason // ""),
        targets: (
          {campaign_name: $a.campaign}
          + (if $a.adgroup then {adgroup_name: $a.adgroup} else {} end)
          + (if $a.type == "PAUSE_ADGROUP" then {} else {keyword_text: $a.keyword, match_type: $a.match_type} end)
        )
      }))
    }')
  echo "## Apply Manifest"
  echo ""
  echo '```json'
  printf '%s\n' "$manifest"
  echo '```'
  local bad
  bad=$(printf '%s' "$parsed" | jq -r '.unparseable[] | "- UNPARSEABLE \(.type) \"\(.keyword)\": \(.parse_error)"')
  if [ -n "$bad" ]; then
    echo ""
    echo "> Not included (unparseable — fix the draft or add these to the manifest by hand):"
    printf '%s\n' "$bad" | sed 's/^/> /'
  fi
  echo ""
  echo "> Fill in approved_by / approved_at only after a human approves this draft."
}
