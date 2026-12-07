#!/usr/bin/env bash
# install.sh — install Google Ads Copilot as SKILL.md skills.
#
# Layout (per target):
#   <target>/google-ads/          kit home: orchestrator SKILL.md + references, data, drafts,
#                                 scripts, evals, examples, workspace-template, agents, docs, .kit-home
#   <target>/google-ads-<name>/   one directory per sub-skill (15)
# Never installs or deletes workspace/, credentials, or the token cache.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET_BASE="${HOME}/.claude/skills"
TARGET_SET=0
CODEX=0
AGENTS=""        # "" = auto (on for ~/.claude/skills), 1 = on, 0 = off
DRY_RUN=0
BUNDLE=""
TEMP_SOURCE_DIR=""

usage() {
  cat <<USAGE
Usage: $0 [--target PATH] [--codex] [--agents|--no-agents] [--dry-run] [--help] [BUNDLE]

Install Google Ads Copilot into an agent skills directory (any agent that reads
SKILL.md folders: Claude Code, Codex, ...).

Options:
  --target PATH   Skills directory to install into (default: ~/.claude/skills)
  --codex         Also install into \${CODEX_HOME:-~/.codex}/skills
  --agents        Install the Claude Code subagents (agents/*.md → ~/.claude/agents/google-ads-*.md)
  --no-agents     Skip the subagents (default: on only when the target is ~/.claude/skills)
  --dry-run       Print what would happen; change nothing
  --help          Show this help
  BUNDLE          Install from a release .tar.gz or an unpacked directory instead of this checkout

Your workspace lives in your project folder (workspace/ads/), not in the install dir.
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --target) [ $# -ge 2 ] || { usage >&2; exit 1; }; TARGET_BASE="$2"; TARGET_SET=1; shift 2 ;;
    --codex) CODEX=1; shift ;;
    --agents) AGENTS=1; shift ;;
    --no-agents) AGENTS=0; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "Unknown arg: $1" >&2; usage >&2; exit 1 ;;
    *)
      if [ -z "$BUNDLE" ] && [ -e "$1" ]; then BUNDLE="$1"; shift
      else echo "Unknown arg: $1" >&2; usage >&2; exit 1; fi ;;
  esac
done

cleanup() {
  if [ -n "$TEMP_SOURCE_DIR" ] && [ -d "$TEMP_SOURCE_DIR" ]; then rm -rf "$TEMP_SOURCE_DIR"; fi
}
trap cleanup EXIT

# A bundle is a release .tar.gz (scripts/package/build-release.sh) or an unpacked dir.
SOURCE_ROOT="$ROOT_DIR"
if [ -n "$BUNDLE" ]; then
  if [ -d "$BUNDLE" ]; then
    SOURCE_ROOT="$(cd "$BUNDLE" && pwd)"
  else
    TEMP_SOURCE_DIR="$(mktemp -d)"
    tar -xzf "$BUNDLE" -C "$TEMP_SOURCE_DIR"
    SOURCE_ROOT=$(find "$TEMP_SOURCE_DIR" -mindepth 1 -maxdepth 1 -type d | head -1)
    [ -n "$SOURCE_ROOT" ] || { echo "Failed to locate the bundle root in $BUNDLE" >&2; exit 1; }
  fi
fi
for need in google-ads/SKILL.md skills scripts/apply-layer/gads-apply.sh; do
  [ -e "$SOURCE_ROOT/$need" ] || { echo "Not a Google Ads Copilot source tree (missing $need): $SOURCE_ROOT" >&2; exit 1; }
done
VERSION="$(cat "$SOURCE_ROOT/VERSION" 2>/dev/null || echo "unknown")"

TARGETS="${TARGET_BASE%/}"
if [ "$CODEX" -eq 1 ]; then
  TARGETS="${TARGETS}
${CODEX_HOME:-${HOME}/.codex}/skills"
fi
if [ -z "$AGENTS" ]; then
  if [ "$TARGET_SET" -eq 0 ] || [ "${TARGET_BASE%/}" = "${HOME}/.claude/skills" ]; then AGENTS=1; else AGENTS=0; fi
fi
AGENTS_DIR="${HOME}/.claude/agents"

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] $*"
  else
    "$@"
  fi
}

# sync_dir SRC DEST — mirror SRC into DEST (rsync --delete when available).
sync_dir() {
  local src="$1" dest="$2"
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] sync '${src}/' -> '${dest}/'"
    return 0
  fi
  mkdir -p "$dest"
  if command -v rsync >/dev/null 2>&1; then
    rsync -a --delete --exclude '__pycache__/' --exclude '*.pyc' --exclude '.DS_Store' "$src/" "$dest/"
  else
    rm -rf "$dest"
    mkdir -p "$dest"
    cp -R "$src"/. "$dest"/
    find "$dest" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
  fi
}

# Build the kit home in a staging directory, then mirror it into place.
stage_kit_home() {
  local stage="$1" d f
  mkdir -p "$stage"
  cp "$SOURCE_ROOT/google-ads/SKILL.md" "$stage/SKILL.md"
  cp -R "$SOURCE_ROOT/google-ads/references" "$stage/references"
  for d in data drafts scripts evals examples workspace-template agents; do
    [ -d "$SOURCE_ROOT/$d" ] && cp -R "$SOURCE_ROOT/$d" "$stage/$d"
  done
  for f in README.md ARCHITECTURE.md APPLY-LAYER.md OPERATOR-PLAYBOOK.md DEMO-WORKFLOW.md CHANGELOG.md LICENSE VERSION; do
    [ -f "$SOURCE_ROOT/$f" ] && cp "$SOURCE_ROOT/$f" "$stage/$f"
  done
  # Never ship local/private material.
  rm -rf "$stage/examples/internal" "$stage/evals/.out" "$stage/workspace"
  rm -f "$stage/data/google-ads-adc-authorized-user.json" "$stage/data/google-ads-mcp.test.env.sh"
  find "$stage" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
  printf 'google-ads-copilot %s\n' "$VERSION" > "$stage/.kit-home"
}

install_agents() {
  local src name base dest
  [ -d "$SOURCE_ROOT/agents" ] || return 0
  run mkdir -p "$AGENTS_DIR"
  for src in "$SOURCE_ROOT"/agents/*.md; do
    [ -f "$src" ] || continue
    base="$(basename "$src" .md)"
    name="google-ads-${base}"
    dest="$AGENTS_DIR/${name}.md"
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "[dry-run] install agent ${dest} (name: ${name})"
      continue
    fi
    awk -v n="$name" 'NR == 1 && $0 == "---" { fm = 1; print; next }
      fm && /^name:/ { print "name: " n; next }
      fm && $0 == "---" { fm = 0 }
      { print }' "$src" > "$dest"
    echo "  agent: ${dest}"
  done
}

legacy_workspace_warning() {
  # Older releases installed into these (now unsupported) hosts. Their workspace
  # holds the reversal registry, so point the user at it; never move it ourselves.
  local legacy
  for legacy in "$HOME/open""claw/skills/local/google-ads-copilot/workspace" \
                "$HOME/cl""awd/skills/local/google-ads-copilot/workspace"; do
    [ -d "$legacy" ] || continue
    echo ""
    echo "WARNING: found a workspace from an older install: ${legacy}"
    echo "  It contains your reversal registry and audit trail (undo needs them)."
    echo "  Move it into the project you run your agent from, for example:"
    echo "    mkdir -p \"/path/to/your-project/workspace\" && mv \"${legacy}/ads\" \"/path/to/your-project/workspace/ads\""
    echo "  This installer does not move it for you."
  done
}

KIT_PATHS=""
while IFS= read -r base; do
  [ -n "$base" ] || continue
  echo "Installing Google Ads Copilot ${VERSION} into ${base}"
  run mkdir -p "$base"
  stage=""
  if [ "$DRY_RUN" -eq 0 ]; then
    stage="$(mktemp -d)"
    stage_kit_home "$stage/google-ads"
    sync_dir "$stage/google-ads" "$base/google-ads"
    rm -rf "$stage"
  else
    echo "[dry-run] assemble kit home -> ${base}/google-ads (SKILL.md, references, data, drafts, scripts, evals, examples, workspace-template, agents, docs, .kit-home)"
  fi
  for skill_dir in "$SOURCE_ROOT"/skills/*/; do
    skill_dir="${skill_dir%/}"
    [ -f "$skill_dir/SKILL.md" ] || continue
    sync_dir "$skill_dir" "$base/$(basename "$skill_dir")"
  done
  KIT_PATHS="${KIT_PATHS}  ${base}/google-ads
"
done <<EOF_TARGETS
$TARGETS
EOF_TARGETS

if [ "$AGENTS" -eq 1 ]; then
  echo "Installing Claude Code subagents into ${AGENTS_DIR}"
  install_agents
fi

legacy_workspace_warning

echo ""
if [ "$DRY_RUN" -eq 1 ]; then
  echo "Dry run complete. Nothing was changed."
  exit 0
fi
echo "Install complete. Kit home:"
printf '%s' "$KIT_PATHS"
first_kit=$(printf '%s' "$KIT_PATHS" | head -1 | sed 's/^ *//')
echo ""
echo "Next steps:"
echo "  ${first_kit}/scripts/apply-layer/gads-auth.sh --init   # only for connected mode"
echo "  ${first_kit}/scripts/gads-doctor.sh"
echo "Your workspace lives in your project folder (workspace/ads/), not in the install dir."
