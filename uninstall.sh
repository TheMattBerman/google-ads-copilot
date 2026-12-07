#!/usr/bin/env bash
# uninstall.sh — remove what install.sh installed. Symmetric flags.
#
# Removes <target>/google-ads/, the <target>/google-ads-* dirs named after this
# repo's skills/, and the google-ads-* subagents. Never touches your workspace
# (workspace/ads/ in your projects), ~/.config/google-ads-copilot,
# ~/.local/state/google-ads-copilot, or the token cache.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET_BASE="${HOME}/.claude/skills"
TARGET_SET=0
CODEX=0
AGENTS=""
DRY_RUN=0
FORCE=0

usage() {
  cat <<USAGE
Usage: $0 [--target PATH] [--codex] [--agents|--no-agents] [--dry-run] [--force] [--help]

Options:
  --target PATH   Skills directory to remove from (default: ~/.claude/skills)
  --codex         Also remove from \${CODEX_HOME:-~/.codex}/skills
  --agents        Remove the google-ads-* subagents from ~/.claude/agents
  --no-agents     Leave the subagents (default: removed only when the target is ~/.claude/skills)
  --dry-run       Print what would be removed; change nothing
  --force         Remove a kit home that contains a workspace/ (an old install).
                  The workspace/ directory itself is always left in place.
  --help          Show this help
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --target) [ $# -ge 2 ] || { usage >&2; exit 1; }; TARGET_BASE="$2"; TARGET_SET=1; shift 2 ;;
    --codex) CODEX=1; shift ;;
    --agents) AGENTS=1; shift ;;
    --no-agents) AGENTS=0; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --force) FORCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; usage >&2; exit 1 ;;
  esac
done

TARGETS="${TARGET_BASE%/}"
if [ "$CODEX" -eq 1 ]; then
  TARGETS="${TARGETS}
${CODEX_HOME:-${HOME}/.codex}/skills"
fi
if [ -z "$AGENTS" ]; then
  if [ "$TARGET_SET" -eq 0 ] || [ "${TARGET_BASE%/}" = "${HOME}/.claude/skills" ]; then AGENTS=1; else AGENTS=0; fi
fi
AGENTS_DIR="${HOME}/.claude/agents"

remove() {
  if [ "$DRY_RUN" -eq 1 ]; then echo "[dry-run] rm -rf $1"; else rm -rf "$1"; echo "  removed $1"; fi
}

status=0
while IFS= read -r base; do
  [ -n "$base" ] || continue
  echo "Removing Google Ads Copilot from ${base}"
  kit="$base/google-ads"
  if [ -d "$kit" ]; then
    if [ -d "$kit/workspace" ]; then
      if [ "$FORCE" -eq 0 ]; then
        echo "REFUSING: ${kit} contains a workspace/ directory (reversal registry, audit trail):"
        echo "  ${kit}/workspace"
        echo "  Move it into your project (mv \"${kit}/workspace/ads\" /path/to/project/workspace/ads),"
        echo "  or re-run with --force to remove everything else and leave workspace/ in place."
        status=1
      else
        for entry in "$kit"/* "$kit"/.[!.]*; do
          [ -e "$entry" ] || continue
          [ "$(basename "$entry")" = "workspace" ] && continue
          remove "$entry"
        done
        echo "  kept ${kit}/workspace"
      fi
    else
      remove "$kit"
    fi
  fi
  for skill_dir in "$ROOT_DIR"/skills/*/; do
    name="$(basename "${skill_dir%/}")"
    [ -d "$base/$name" ] && remove "$base/$name"
  done
done <<EOF_TARGETS
$TARGETS
EOF_TARGETS

if [ "$AGENTS" -eq 1 ] && [ -d "$ROOT_DIR/agents" ]; then
  for src in "$ROOT_DIR"/agents/*.md; do
    [ -f "$src" ] || continue
    dest="$AGENTS_DIR/google-ads-$(basename "$src")"
    [ -f "$dest" ] && remove "$dest"
  done
fi

[ "$DRY_RUN" -eq 1 ] && echo "Dry run complete. Nothing was changed."
[ "$status" -eq 0 ] && echo "Done."
exit "$status"
