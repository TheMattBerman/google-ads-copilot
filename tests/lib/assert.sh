#!/usr/bin/env bash
# assert.sh — tiny test harness (bash 3.2 compatible). Every test runs in a
# subshell with its own sandbox: temp HOME / XDG dirs, fake credentials, a
# copied mock-HTTP directory, a temp workspace and a fixed clock.

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/.." && pwd)"
FIXTURES="$TESTS_DIR/fixtures"
# shellcheck disable=SC2034  # used by the test files
APPLY="$REPO_ROOT/scripts/apply-layer/gads-apply.sh"
# shellcheck disable=SC2034
UNDO="$REPO_ROOT/scripts/apply-layer/gads-undo.sh"
export GADS_OFFLINE=1

_T_FAILS=0

fail() {
  printf '    assertion failed: %s\n' "$*" >&2
  _T_FAILS=$((_T_FAILS + 1))
  return 1
}

assert_eq() {
  # assert_eq EXPECTED ACTUAL [MSG]
  [ "$1" = "$2" ] || fail "${3:-values differ}: expected [$1] got [$2]"
}

assert_ne() {
  [ "$1" != "$2" ] || fail "${3:-values equal}: both [$1]"
}

assert_contains() {
  # assert_contains HAYSTACK NEEDLE [MSG]
  case "$1" in
    *"$2"*) return 0 ;;
  esac
  fail "${3:-missing text}: [$2] not found in output:
$(printf '%s\n' "$1" | head -40)"
}

assert_not_contains() {
  case "$1" in
    *"$2"*) fail "${3:-unexpected text}: [$2] found" ; return 1 ;;
  esac
  return 0
}

assert_file_contains() {
  [ -f "$1" ] || { fail "file missing: $1"; return 1; }
  grep -Fq -- "$2" "$1" || fail "${3:-file text missing}: [$2] not in $1"
}

assert_file_exists() { [ -e "$1" ] || fail "${2:-missing file}: $1"; }
assert_no_file() { [ ! -e "$1" ] || fail "${2:-unexpected file}: $1"; }

assert_file_mode() {
  # assert_file_mode FILE 600
  local mode
  mode=$(stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1")
  assert_eq "$2" "$mode" "mode of $1"
}

assert_exit() {
  # assert_exit EXPECTED ACTUAL
  [ "$1" = "$2" ] || fail "exit code: expected $1 got $2"
}

assert_no_secret_in() {
  # assert_no_secret_in FILE...
  local f
  for f in "$@"; do
    [ -f "$f" ] || continue
    if grep -q 'DO-NOT-LEAK' "$f"; then
      fail "secret marker found in $f: $(grep -o '[A-Z]*-DO-NOT-LEAK' "$f" | sort -u | tr '\n' ' ')"
    fi
  done
}

# Number of requests in the mock log matching a jq predicate.
mock_count() {
  local pred="$1"
  [ -f "$GADS_HTTP_MOCK_DIR/requests.log" ] || { echo 0; return 0; }
  jq -s "[.[] | select($pred)] | length" "$GADS_HTTP_MOCK_DIR/requests.log"
}

# Count real (non-validateOnly) mutate calls.
mutate_count() {
  mock_count '(.path | test(":mutate$")) and ((.body.validateOnly // false) | not)'
}

# ── Sandbox ────────────────────────────────────────────────────────────────
# t_setup [MOCK_FIXTURE_DIR]  (relative to tests/fixtures/http)
t_setup() {
  # macOS TMPDIR ends in "/"; build T without "//" so it matches paths the scripts resolve.
  local _tmp="${TMPDIR:-/tmp}"; _tmp="${_tmp%/}"
  T=$(mktemp -d "$_tmp/gads-test.XXXXXX")
  # Each test runs in its own subshell; clean up when it exits (GADS_TEST_KEEP=1 keeps it).
  [ "${GADS_TEST_KEEP:-0}" = "1" ] || trap 'cd /; rm -rf "$T"' EXIT
  export HOME="$T/home"
  export XDG_STATE_HOME="$T/state" XDG_CACHE_HOME="$T/cache" XDG_CONFIG_HOME="$T/config"
  mkdir -p "$HOME" "$T/tmp" "$T/mock"
  export TMPDIR="$T/tmp"
  export GADS_NOW="2026-12-07T12:00:00Z"
  export GADS_ID_SEED=0
  export GADS_OPERATOR="test-operator"
  export NO_COLOR=1
  unset GOOGLE_ADS_DEVELOPER_TOKEN GOOGLE_ADS_LOGIN_CUSTOMER_ID GADS_READ_ONLY GADS_API_VERSION GADS_API_BASE GADS_KIT_HOME || true
  export GOOGLE_APPLICATION_CREDENTIALS="$T/creds.json"
  printf '%s\n' '{"type":"authorized_user","client_id":"cid.apps.googleusercontent.com","client_secret":"SECRET-DO-NOT-LEAK","refresh_token":"REFRESH-DO-NOT-LEAK"}' > "$GOOGLE_APPLICATION_CREDENTIALS"
  export GADS_HTTP_MOCK_DIR="$T/mock"
  if [ -n "${1:-}" ]; then
    cp -R "$FIXTURES/http/$1/." "$T/mock/"
    rm -f "$T/mock/requests.log"; rm -rf "$T/mock/.mock-state"
  fi
  mock_token
  export GADS_WORKSPACE="$T/ws"
  mkdir -p "$GADS_WORKSPACE"
  cp -R "$REPO_ROOT/workspace-template/ads/." "$GADS_WORKSPACE/"
  if [ -d "$FIXTURES/workspace" ]; then
    cp -R "$FIXTURES/workspace/." "$GADS_WORKSPACE/"
  fi
  cd "$T" || return 1
}

mock_token() {
  [ -f "$GADS_HTTP_MOCK_DIR/POST__oauth2.googleapis.com_token.json" ] && return 0
  printf '%s\n' '{"http_code":200,"body":{"access_token":"ACCESS-DO-NOT-LEAK","expires_in":3600}}' \
    > "$GADS_HTTP_MOCK_DIR/POST__oauth2.googleapis.com_token.json"
}

# Copy a draft fixture into the workspace drafts dir; prints its path.
t_draft() {
  local src="$FIXTURES/drafts/$1"
  mkdir -p "$GADS_WORKSPACE/drafts"
  cp "$src" "$GADS_WORKSPACE/drafts/$1"
  printf '%s\n' "$GADS_WORKSPACE/drafts/$1"
}

# Run a command with a pseudo-terminal (so /dev/tty exists) feeding INPUT.
run_with_tty() {
  local input="$1"
  shift
  printf '%s' "$input" | python3 -c '
import os, pty, sys
status = pty.spawn(sys.argv[1:])
sys.exit(os.waitstatus_to_exitcode(status) if hasattr(os, "waitstatus_to_exitcode") else (status >> 8))
' "$@"
}

# Run without a controlling terminal where possible (setsid on Linux;
# CI runners have no tty on macOS either).
run_without_tty() {
  if command -v setsid >/dev/null 2>&1; then
    setsid "$@"
  else
    "$@"
  fi
}

# Extract plan id / confirm code from plan output.
plan_id_from() { printf '%s\n' "$1" | sed -n 's/^Plan ID: *//p' | head -1; }
code_from() { printf '%s\n' "$1" | sed -n 's/^CONFIRM CODE: *//p' | head -1; }

# ── Runner ─────────────────────────────────────────────────────────────────
run_tests() {
  local name pass=0 failn=0 out rc
  for name in "$@"; do
    # GADS_TEST_FILTER=<substring> runs only matching tests (local debugging).
    case "$name" in *"${GADS_TEST_FILTER:-}"*) ;; *) continue ;; esac
    rc=0
    out=$( ( set -u; _T_FAILS=0; "$name"; [ "$_T_FAILS" -eq 0 ] ) 2>&1 ) || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo "PASS $name"
      pass=$((pass + 1))
    else
      echo "FAIL $name"
      printf '%s\n' "$out" | sed 's/^/    | /' | tail -60
      failn=$((failn + 1))
    fi
  done
  echo "# $(basename "$0"): ${pass} passed, ${failn} failed"
  [ "$failn" -eq 0 ]
}
