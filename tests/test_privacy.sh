#!/usr/bin/env bash
# test_privacy.sh — no real customer IDs, secrets, or private client identifiers
# in the tree. Optional private denylist: ~/.config/google-ads-copilot/publish-denylist.txt
# (one identifier per line; never committed).
set -uo pipefail
# shellcheck source=lib/assert.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/assert.sh"

# Real HOME (assert.sh does not change it until t_setup).
REAL_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}"
ALLOW='^(1234567890|0000000000|1112223333|123-456-7890|000-000-0000|111-222-3333)$'

_files() {
  (cd "$REPO_ROOT" && git ls-files --cached --others --exclude-standard | while IFS= read -r f; do
    [ -f "$f" ] || continue
    case "$f" in tests/fixtures/*|evals/fixtures/*|examples/*) continue ;; esac
    printf '%s\n' "$f"
  done)
}

privacy_no_customer_ids() {
  local hits="" f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    hits="${hits}$(cd "$REPO_ROOT" && grep -noE '(^|[^0-9A-Za-z_-])([0-9]{10}|[0-9]{3}-[0-9]{3}-[0-9]{4})([^0-9A-Za-z_-]|$)' "$f" 2>/dev/null \
      | sed -E 's/^([0-9]+):[^0-9]*([0-9-]{10,12}).*/\1 \2/' \
      | while read -r ln id; do printf '%s\n' "$id" | grep -Eq "$ALLOW" || printf '%s:%s: %s\n' "$f" "$ln" "$id"; done)
"
  done <<EOF2
$(_files)
EOF2
  hits=$(printf '%s' "$hits" | grep -v '^$' || true)
  assert_eq "" "$hits" "10-digit ids outside the allowlist (file:line: id)"
}

privacy_no_secret_values() {
  local hits
  hits=$(cd "$REPO_ROOT" && _files | while IFS= read -r f; do
      grep -nE '"(client_secret|refresh_token)"[[:space:]]*:[[:space:]]*"[^"]+"|(client_secret|refresh_token)=[A-Za-z0-9/_-]{8,}' "$f" 2>/dev/null \
        | grep -vE 'YOUR_[A-Z_]+|DO-NOT-LEAK|<redacted>|\$\{|\$[a-z]' | sed "s#^#${f}:#"
    done)
  assert_eq "" "$hits" "secret values"
  hits=$(cd "$REPO_ROOT" && _files | xargs grep -nE 'GOCSPX-[A-Za-z0-9_-]{10,}|ya29\.[A-Za-z0-9_-]{20,}|1//0[A-Za-z0-9_-]{20,}' 2>/dev/null | grep -v 'build-release.sh' || true)
  assert_eq "" "$hits" "credential-shaped strings"
}

privacy_private_denylist() {
  local list="$REAL_CONFIG/google-ads-copilot/publish-denylist.txt" hits
  if [ ! -f "$list" ]; then
    echo "    (no private denylist at $list; skipped)"
    return 0
  fi
  hits=$(cd "$REPO_ROOT" && grep -v '^[[:space:]]*$' "$list" | grep -RInIiF -f - --exclude-dir=.git . | cut -d: -f1,2 || true)
  assert_eq "" "$hits" "private denylist entries (file:line)"
}

privacy_publish_checklist_clean() {
  local f="$REPO_ROOT/PUBLISH-CHECKLIST.md"
  [ -f "$f" ] || return 0
  assert_file_contains "$f" "tests/test_privacy.sh"
  assert_file_contains "$f" "publish-denylist.txt"
}

run_tests privacy_no_customer_ids privacy_no_secret_values privacy_private_denylist privacy_publish_checklist_clean
