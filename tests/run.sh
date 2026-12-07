#!/usr/bin/env bash
# tests/run.sh — run the offline test suite. Never touches the network:
# GADS_OFFLINE=1 is exported and every HTTP call goes through mock fixtures.
#
#   tests/run.sh                 run everything
#   tests/run.sh http parse      run tests/test_http.sh and tests/test_parse.sh
set -u
export GADS_OFFLINE=1
unset GADS_HTTP_MOCK_DIR GADS_WORKSPACE GADS_READ_ONLY GOOGLE_ADS_DEVELOPER_TOKEN 2>/dev/null || true
DIR="$(cd "$(dirname "$0")" && pwd)"
BASH_BIN="${BASH:-bash}"

if [ $# -gt 0 ]; then
  files=""
  for n in "$@"; do files="$files $DIR/test_${n}.sh"; done
else
  files=$(ls "$DIR"/test_*.sh)
fi

echo "# bash: $("$BASH_BIN" -c 'echo $BASH_VERSION')"
failed=0 total_pass=0 total_fail=0
for f in $files; do
  echo "## $(basename "$f")"
  out=$("$BASH_BIN" "$f" 2>&1)
  rc=$?
  printf '%s\n' "$out"
  p=$(printf '%s\n' "$out" | grep -c '^PASS ' || true)
  q=$(printf '%s\n' "$out" | grep -c '^FAIL ' || true)
  total_pass=$((total_pass + p)); total_fail=$((total_fail + q))
  if [ "$rc" -ne 0 ]; then failed=$((failed + 1)); [ "$q" -eq 0 ] && total_fail=$((total_fail + 1)); fi
done
echo ""
echo "TOTAL: ${total_pass} passed, ${total_fail} failed"
[ -e /tmp/gads-copilot-token.json ] && { echo "FAIL: /tmp/gads-copilot-token.json exists"; failed=$((failed + 1)); }
[ "$failed" -eq 0 ]
