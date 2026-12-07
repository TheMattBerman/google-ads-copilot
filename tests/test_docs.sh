#!/usr/bin/env bash
# test_docs.sh — docs/skills hygiene: no legacy host or sunset API references,
# SKILL.md frontmatter + Kit files block, <kit>/ paths resolve, links resolve,
# invariants present verbatim, StealAds reference stays read-only.
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

KIT_BLOCK='> **Kit files.** `<kit>` is the `google-ads` skill directory: `~/.claude/skills/google-ads` (Claude Code), `~/.codex/skills/google-ads` (Codex), or the repo root in a git checkout. Find it with `<kit>/scripts/gads-home.sh` if unsure. **Workspace** (`workspace/ads/`) is always relative to the user'"'"'s current project directory, never inside `<kit>`.'

_files() { (cd "$REPO_ROOT" && git ls-files --cached --others --exclude-standard | while IFS= read -r f; do [ -f "$f" ] && printf '%s\n' "$f"; done); }

# Split so this file doesn't match its own pattern.
LEGACY_RE="open""claw|cl""awd|mcp""orter"

docs_no_legacy_host() {
  local hits
  hits=$(cd "$REPO_ROOT" && grep -RIniE "$LEGACY_RE" --exclude-dir=.git --exclude=CHANGELOG.md . || true)
  assert_eq "" "$hits" "legacy host references"
}

docs_no_sunset_api_versions() {
  local hits
  hits=$(cd "$REPO_ROOT" && grep -RInE '\bv(18|19|20|21|22)\b' --exclude-dir=.git --exclude=CHANGELOG.md --exclude=api-versions.json . || true)
  assert_eq "" "$hits" "sunset API versions"
  grep -q 'GADS_API_VERSION:-v26' "$REPO_ROOT/scripts/apply-layer/lib/config.sh" || fail "config.sh default is not v26"
}

docs_api_versions_match_config() {
  local pinned def
  pinned=$(jq -r .pinned "$REPO_ROOT/data/api-versions.json")
  def=$(sed -n 's/.*GADS_API_VERSION:-\(v[0-9]*\)}.*/\1/p' "$REPO_ROOT/scripts/apply-layer/lib/config.sh" | head -1)
  assert_eq "$pinned" "$def" "api-versions.json pinned == config default"
}

docs_old_mcp_tool_names_gone() {
  local hits
  hits=$(cd "$REPO_ROOT" && grep -RInE '(^|[^_])list_accessible_customers|MCP `search` tool' google-ads skills data || true)
  assert_eq "" "$hits" "old MCP tool names"
}

docs_skill_frontmatter() {
  local f dir name desc n=0
  for f in "$REPO_ROOT"/google-ads/SKILL.md "$REPO_ROOT"/skills/*/SKILL.md; do
    n=$((n + 1))
    dir=$(basename "$(dirname "$f")")
    name=$(awk 'NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit } /^name:/ { sub(/^name:[[:space:]]*/, ""); print; exit }' "$f")
    assert_eq "$dir" "$name" "name in $f"
    desc=$(awk 'NR > 1 && $0 == "---" { exit } f && /^[[:space:]]+[^[:space:]]/ { print; next } /^description:/ { f = 1; sub(/^description:[[:space:]]*>?[[:space:]]*/, ""); if (length($0)) print; next } /^[a-z-]+:/ { f = 0 }' "$f" | tr -d '[:space:]')
    [ -n "$desc" ] || fail "empty description in $f"
    grep -qF -- "$KIT_BLOCK" "$f" || fail "Kit files block missing in $f"
    if grep -niE "${LEGACY_RE}|claude\\.ai only|in claude code only" "$f" | grep -q .; then fail "host-specific wording in $f"; fi
  done
  assert_eq 16 "$n" "16 SKILL.md files"
}

docs_kit_paths_resolve() {
  t_setup
  "$REPO_ROOT/install.sh" --target "$T/skills" --no-agents >/dev/null 2>&1 || { fail "install failed"; return; }
  local kit="$T/skills/google-ads" missing="" p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$p" in *'*'*|*'['*|*'<'*) continue ;; esac
    [ -e "$kit/${p%/}" ] || missing="${missing} ${p}"
  done <<EOF2
$(cat "$REPO_ROOT"/google-ads/SKILL.md "$REPO_ROOT"/skills/*/SKILL.md | grep -oE '<kit>/[A-Za-z0-9_./*<>[-]+' | sed -e 's#^<kit>/##' -e 's/[.,:;)]*$//' | sort -u)
EOF2
  assert_eq "" "$missing" "<kit>/ paths missing from the installed kit"
}

docs_relative_links_resolve() {
  local f link target missing="" dir
  while IFS= read -r f; do
    case "$f" in *.md) ;; *) continue ;; esac
    case "$f" in tests/fixtures/*|evals/fixtures/*) continue ;; esac
    dir=$(dirname "$f")
    while IFS= read -r link; do
      [ -n "$link" ] || continue
      target="${link%%#*}"
      [ -n "$target" ] || continue
      case "$target" in http://*|https://*|mailto:*|/*|*'<'*) continue ;; esac
      [ -e "$REPO_ROOT/$dir/$target" ] || missing="${missing}
${f}: ${link}"
    done <<EOF2
$(grep -oE '\]\([^)[:space:]]+\)' "$REPO_ROOT/$f" | sed -e 's/^](//' -e 's/)$//')
EOF2
  done <<EOF3
$(_files)
EOF3
  assert_eq "" "$missing" "broken relative links"
}

docs_invariants_verbatim() {
  local f line
  for f in CLAUDE.md AGENTS.md APPLY-LAYER.md skills/google-ads-apply/SKILL.md; do
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      grep -qF -- "$line" "$REPO_ROOT/$f" || fail "$f is missing invariant: $line"
    done <<'EOF2'
1. Nothing changes a live account except `gads-apply.sh commit` and `gads-undo.sh commit`.
2. Every commit needs a plan that was created from an **approved** draft, made in the last 15 minutes, whose checksum the human confirmed.
3. Before every mutation, read the target's live state and check it against the plan. If anything drifted, stop.
4. Every mutation is validated server-side (`validateOnly`) at plan time, verified after commit, and logged (attempts and failures included).
5. Every applied change has a reversal record with its before-state, and undo follows the same plan → commit flow.
6. Agents never type or pass a confirmation the human didn't give in this conversation.
EOF2
  done
}

docs_apply_skill_agent_rules() {
  local f="$REPO_ROOT/skills/google-ads-apply/SKILL.md"
  assert_file_contains "$f" "gads-apply.sh plan"
  assert_file_contains "$f" "commit <plan-id> --confirm <code>"
  assert_file_contains "$f" "Never pipe input into these scripts"
  assert_file_contains "$f" "gads-smoke-test.sh --live"
}

docs_templates_have_manifest() {
  local t
  for t in negative-draft.md pause-draft.md budget-draft.md; do
    assert_file_contains "$REPO_ROOT/drafts/templates/$t" "## Apply Manifest"
    assert_file_contains "$REPO_ROOT/drafts/templates/$t" '"approved_by"'
    assert_file_contains "$REPO_ROOT/drafts/templates/$t" '"approved_at"'
  done
}

docs_stealads_read_only() {
  local f="$REPO_ROOT/google-ads/references/competitor-messaging-stealads.md"
  assert_file_exists "$f"
  # Write/spend tools may only appear in the "Never call" section.
  local outside
  outside=$(awk '/^## /{ never = ($0 ~ /[Nn]ever call/) } !never' "$f" | grep -noE 'quote_[a-z_]+|pull_brand_ads|steal_ad|create_campaign|create_brand|save_ad|start_tracking|apply_copy_revision|revise_copy|update_[a-z_]+|upload_[a-z_]+|add_competitor' || true)
  assert_eq "" "$outside" "StealAds write/spend tools outside the never-call list"
  assert_file_contains "$f" "search_advertisers"
  assert_file_contains "$f" "Competitor messaging (Meta, via StealAds)"
  assert_file_contains "$REPO_ROOT/skills/google-ads-rsas/SKILL.md" "competitor-messaging-stealads.md"
  assert_file_contains "$REPO_ROOT/skills/google-ads-intent-map/SKILL.md" "competitor-messaging-stealads.md"
  assert_file_contains "$REPO_ROOT/drafts/templates/rsa-draft.md" "### Competitor Messaging Inputs (optional)"
}

run_tests docs_no_legacy_host docs_no_sunset_api_versions docs_api_versions_match_config docs_old_mcp_tool_names_gone \
  docs_skill_frontmatter docs_kit_paths_resolve docs_relative_links_resolve docs_invariants_verbatim \
  docs_apply_skill_agent_rules docs_templates_have_manifest docs_stealads_read_only
