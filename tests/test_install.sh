#!/usr/bin/env bash
# test_install.sh — install.sh / uninstall.sh layout, dry run, codex, agents, bundles.
# shellcheck disable=SC2010
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

INSTALL="$REPO_ROOT/install.sh"
UNINSTALL="$REPO_ROOT/uninstall.sh"

_assert_layout() {
  local t="$1"
  assert_file_exists "$t/google-ads/.kit-home"
  assert_eq "google-ads-copilot $(cat "$REPO_ROOT/VERSION")" "$(cat "$t/google-ads/.kit-home")"
  assert_file_exists "$t/google-ads/SKILL.md"
  [ -x "$t/google-ads/scripts/apply-layer/gads-apply.sh" ] || fail "gads-apply.sh not executable"
  local d
  for d in references data drafts scripts evals examples workspace-template agents; do
    [ -d "$t/google-ads/$d" ] || fail "kit home missing $d/"
  done
  for d in README.md ARCHITECTURE.md APPLY-LAYER.md OPERATOR-PLAYBOOK.md DEMO-WORKFLOW.md CHANGELOG.md LICENSE VERSION; do
    assert_file_exists "$t/google-ads/$d"
  done
  assert_eq 15 "$(ls "$t"/google-ads-*/SKILL.md | wc -l | tr -d ' ')" "15 sub-skills"
  assert_eq 16 "$(ls "$t"/*/SKILL.md | wc -l | tr -d ' ')" "16 SKILL.md"
  assert_no_file "$t/google-ads/workspace"
  assert_no_file "$t/google-ads/PUBLISH-CHECKLIST.md"
  assert_eq "$t/google-ads" "$("$t/google-ads/scripts/gads-home.sh")" "gads-home.sh finds .kit-home"
}

install_dry_run_writes_nothing() {
  t_setup
  local out
  out=$("$INSTALL" --target "$T/skills" --dry-run 2>&1) || fail "dry run failed: $out"
  assert_contains "$out" "[dry-run]"
  assert_no_file "$T/skills"
  assert_no_file "$HOME/.claude"
}

install_layout() {
  t_setup
  "$INSTALL" --target "$T/skills" >/dev/null 2>&1 || fail "install failed"
  _assert_layout "$T/skills"
  assert_no_file "$HOME/.claude/agents" "custom target: agents off by default"
  # Re-install is idempotent and prunes stale files.
  touch "$T/skills/google-ads/data/stale.md"
  "$INSTALL" --target "$T/skills" >/dev/null 2>&1 || fail "reinstall failed"
  assert_no_file "$T/skills/google-ads/data/stale.md"
}

install_default_target_and_agents() {
  t_setup
  "$INSTALL" >/dev/null 2>&1 || fail "default install failed"
  _assert_layout "$HOME/.claude/skills"
  assert_file_exists "$HOME/.claude/agents/google-ads-audit-intent.md"
  assert_eq "name: google-ads-audit-intent" "$(grep '^name:' "$HOME/.claude/agents/google-ads-audit-intent.md")"
  "$UNINSTALL" >/dev/null 2>&1 || fail "default uninstall failed"
  assert_no_file "$HOME/.claude/agents/google-ads-audit-intent.md"
  assert_eq "" "$(ls -A "$HOME/.claude/skills")"
}

install_codex() {
  t_setup
  export CODEX_HOME="$T/codex"
  "$INSTALL" --target "$T/skills" --codex --no-agents >/dev/null 2>&1 || fail "codex install failed"
  _assert_layout "$T/skills"
  _assert_layout "$T/codex/skills"
  "$UNINSTALL" --target "$T/skills" --codex --no-agents >/dev/null 2>&1 || fail "uninstall failed"
  assert_eq "" "$(ls -A "$T/skills")"
  assert_eq "" "$(ls -A "$T/codex/skills")"
}

install_uninstall_exact() {
  t_setup
  mkdir -p "$T/skills/other-skill" "$T/skills/google-ads-custom"
  "$INSTALL" --target "$T/skills" --no-agents >/dev/null 2>&1 || fail "install failed"
  "$UNINSTALL" --target "$T/skills" --no-agents >/dev/null 2>&1 || fail "uninstall failed"
  assert_eq "google-ads-custom other-skill" "$(ls "$T/skills" | tr '\n' ' ' | sed 's/ $//')" "only kit dirs removed"
}

install_uninstall_refuses_workspace() {
  t_setup
  "$INSTALL" --target "$T/skills" --no-agents >/dev/null 2>&1 || fail "install failed"
  mkdir -p "$T/skills/google-ads/workspace/ads/audit-trail"
  echo '{"reversals":[]}' > "$T/skills/google-ads/workspace/ads/audit-trail/reversal-registry.json"
  local out rc=0
  out=$("$UNINSTALL" --target "$T/skills" --no-agents 2>&1) || rc=$?
  assert_exit 1 "$rc"
  assert_contains "$out" "REFUSING"
  assert_file_exists "$T/skills/google-ads/SKILL.md"
  rc=0; "$UNINSTALL" --target "$T/skills" --no-agents --force >/dev/null 2>&1 || rc=$?
  assert_exit 0 "$rc"
  assert_file_exists "$T/skills/google-ads/workspace/ads/audit-trail/reversal-registry.json"
  assert_no_file "$T/skills/google-ads/SKILL.md"
}

install_legacy_warning() {
  t_setup
  local legacy="$HOME/open""claw/skills/local/google-ads-copilot/workspace/ads"
  mkdir -p "$legacy"
  local out
  out=$("$INSTALL" --target "$T/skills" --no-agents 2>&1) || fail "install failed"
  assert_contains "$out" "WARNING: found a workspace from an older install"
  assert_contains "$out" "mv \"${legacy}\""
  assert_file_exists "$legacy" "never moved automatically"
}

install_bad_args() {
  t_setup
  local rc=0
  "$INSTALL" --bogus >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc"
  rc=0; "$UNINSTALL" --bogus >/dev/null 2>&1 || rc=$?
  assert_exit 1 "$rc"
}

install_from_bundle() {
  t_setup
  local out tarball
  out=$(cd "$REPO_ROOT" && OUT_DIR="$T/dist" "$REPO_ROOT/scripts/package/build-release.sh" 2>&1) || { fail "build-release failed: $out"; return; }
  tarball=$(ls "$T"/dist/google-ads-copilot-*.tar.gz | head -1)
  assert_file_exists "$tarball"
  tar -tzf "$tarball" > "$T/listing"
  if grep -Ev '/(tests|examples)/fixtures/' "$T/listing" | grep -Eq 'PUBLISH-CHECKLIST|/workspace/|__pycache__|\.github/'; then fail "bundle ships excluded files"; fi
  grep -q '/tests/run.sh$' "$T/listing" || fail "bundle lacks tests/"
  grep -q '/AGENTS.md$' "$T/listing" || fail "bundle lacks AGENTS.md"
  "$INSTALL" --target "$T/skills" --no-agents "$tarball" >/dev/null 2>&1 || fail "install from tarball failed"
  _assert_layout "$T/skills"
}

run_tests install_dry_run_writes_nothing install_layout install_default_target_and_agents install_codex \
  install_uninstall_exact install_uninstall_refuses_workspace install_legacy_warning install_bad_args install_from_bundle
