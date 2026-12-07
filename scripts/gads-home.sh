#!/usr/bin/env bash
# gads-home.sh — print the kit home (<kit>): the directory that holds data/,
# drafts/, scripts/ and the orchestrator SKILL.md.
#   1. $GADS_HOME if set
#   2. the nearest parent of this script containing .kit-home (installed kit)
#   3. the repository root (git checkout)
set -eu
if [ -n "${GADS_HOME:-}" ]; then
  (cd "$GADS_HOME" && pwd)
  exit 0
fi
dir="$(cd "$(dirname "$0")" && pwd)"
while [ "$dir" != "/" ]; do
  if [ -f "$dir/.kit-home" ]; then
    echo "$dir"
    exit 0
  fi
  dir="$(dirname "$dir")"
done
cd "$(dirname "$0")/.." && pwd
