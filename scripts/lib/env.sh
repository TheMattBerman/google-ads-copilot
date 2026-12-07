#!/usr/bin/env bash
# env.sh — shared environment for every Google Ads Copilot script.
#
# Source it; it defines no side effects beyond variables and functions.
# Compatible with bash 3.2 (macOS /bin/bash).
#
#   GADS_KIT_HOME    the kit (repo root or installed ~/.claude/skills/google-ads)
#   GADS_WORKSPACE   --workspace DIR > $GADS_WORKSPACE > $PWD/workspace/ads
#   GADS_STATE_DIR   ${XDG_STATE_HOME:-~/.local/state}/google-ads-copilot   (umask 077)
#   GADS_CACHE_DIR   ${XDG_CACHE_HOME:-~/.cache}/google-ads-copilot        (umask 077, token cache)
#   GADS_CONFIG_DIR  ${XDG_CONFIG_HOME:-~/.config}/google-ads-copilot      (credentials.json, env.sh)
#   GADS_OPERATOR    $GADS_OPERATOR > git config user.name > $USER
#   GADS_NOW         optional fixed ISO-8601 UTC timestamp (tests/examples only)
#   GADS_ID_SEED     test-only: with GADS_NOW set, ids come from a seeded counter
#                    instead of /dev/urandom so output is reproducible.

if [ -n "${_GADS_ENV_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_GADS_ENV_LOADED=1

_gads_env_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GADS_KIT_HOME="${GADS_KIT_HOME:-$(cd "${_gads_env_dir}/../.." && pwd)}"

# shellcheck disable=SC2034  # used by scripts that source this file
GADS_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/google-ads-copilot"
# shellcheck disable=SC2034
GADS_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/google-ads-copilot"
# shellcheck disable=SC2034
GADS_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/google-ads-copilot"

# ── Output helpers ──────────────────────────────────────────────────────────
# Colors are dropped when NO_COLOR is set or stdout is not a terminal.
gads_setup_colors() {
  if [ -n "${NO_COLOR:-}" ] || [ ! -t 1 ]; then
    RED='' GREEN='' YELLOW='' BLUE='' CYAN='' BOLD='' DIM='' NC=''
  else
    RED='\033[0;31m' GREEN='\033[0;32m' YELLOW='\033[1;33m' BLUE='\033[0;34m'
    CYAN='\033[0;36m' BOLD='\033[1m' DIM='\033[2m' NC='\033[0m'
  fi
  # shellcheck disable=SC2034
  : "$RED$GREEN$YELLOW$BLUE$CYAN$BOLD$DIM$NC"
}
gads_setup_colors

gads_die() {
  # gads_die <exit-code> <message...>
  local code="$1"
  shift
  printf '%s\n' "ERROR: $*" >&2
  exit "$code"
}

gads_warn() {
  printf '%s\n' "WARNING: $*" >&2
}

# ── Private directories ─────────────────────────────────────────────────────
gads_ensure_private_dir() {
  local dir="$1"
  if [ ! -d "$dir" ]; then
    (umask 077 && mkdir -p "$dir")
  fi
  chmod 700 "$dir" 2>/dev/null || true
}

# ── Workspace resolution ────────────────────────────────────────────────────
# Call after flag parsing (scripts set GADS_WORKSPACE from --workspace).
gads_resolve_workspace() {
  local ws="${GADS_WORKSPACE:-$PWD/workspace/ads}"
  case "$ws" in
    /*) ;;
    *) ws="$PWD/$ws" ;;
  esac
  GADS_WORKSPACE="${ws%/}"
  export GADS_WORKSPACE
}

# Mutating commands fail closed when the workspace is missing (exit 2).
gads_require_workspace() {
  gads_resolve_workspace
  if [ ! -d "$GADS_WORKSPACE" ]; then
    gads_die 2 "Workspace not found: ${GADS_WORKSPACE}
  Run from your project directory (the one containing workspace/ads/),
  or pass --workspace DIR / set GADS_WORKSPACE. Nothing was changed."
  fi
  case "$GADS_WORKSPACE" in
    "$GADS_KIT_HOME"/*)
      if [ -f "$GADS_KIT_HOME/.kit-home" ]; then
        gads_die 2 "Workspace ${GADS_WORKSPACE} is inside the installed kit. Keep workspace/ads/ in your project directory."
      fi
      ;;
  esac
}

# Read-only commands: report a missing workspace and stop cleanly (exit 0).
gads_workspace_or_exit0() {
  gads_resolve_workspace
  if [ ! -d "$GADS_WORKSPACE" ]; then
    echo "No workspace at ${GADS_WORKSPACE} (run from your project directory, or pass --workspace DIR)."
    exit 0
  fi
}

# ── Operator ────────────────────────────────────────────────────────────────
gads_operator() {
  if [ -n "${GADS_OPERATOR:-}" ]; then
    printf '%s\n' "$GADS_OPERATOR"
    return 0
  fi
  local name=""
  if command -v git >/dev/null 2>&1; then
    name=$(git config user.name 2>/dev/null || true)
  fi
  if [ -z "$name" ]; then
    name="${USER:-unknown}"
  fi
  printf '%s\n' "$name"
}

# ── Hashing ─────────────────────────────────────────────────────────────────
gads_sha256() {
  # sha256 of stdin, hex only
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  else
    shasum -a 256 | awk '{print $1}'
  fi
}

gads_sha256_file() {
  gads_sha256 < "$1"
}

# ── Time (portable, honours GADS_NOW) ───────────────────────────────────────
# ISO-8601 → epoch seconds, pure awk (no GNU/BSD date differences).
# Accepts YYYY-MM-DDTHH:MM:SS with optional fraction and Z / ±HH:MM / ±HHMM.
gads_epoch_from_iso() {
  printf '%s\n' "$1" | awk '
    function days_from_civil(y, m, d,   era, yoe, doy, doe) {
      y -= (m <= 2)
      era = int((y >= 0 ? y : y - 399) / 400)
      yoe = y - era * 400
      doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
      doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
      return era * 146097 + doe - 719468
    }
    {
      s = $0
      if (s !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]([T ][0-9][0-9]:[0-9][0-9](:[0-9][0-9])?)?/) { exit 1 }
      y = substr(s, 1, 4) + 0; mo = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
      h = 0; mi = 0; se = 0; off = 0
      if (length(s) >= 16) { h = substr(s, 12, 2) + 0; mi = substr(s, 15, 2) + 0 }
      if (length(s) >= 19 && substr(s, 17, 1) == ":") { se = substr(s, 18, 2) + 0 }
      rest = substr(s, 20)
      sub(/^\.[0-9]+/, "", rest)
      if (rest ~ /^[+-][0-9][0-9]:?[0-9][0-9]$/) {
        sign = (substr(rest, 1, 1) == "-") ? -1 : 1
        gsub(":", "", rest)
        off = sign * ((substr(rest, 2, 2) + 0) * 3600 + (substr(rest, 4, 2) + 0) * 60)
      }
      print days_from_civil(y, mo, d) * 86400 + h * 3600 + mi * 60 + se - off
    }'
}

# epoch → ISO-8601 UTC (YYYY-MM-DDTHH:MM:SSZ), pure awk.
gads_iso_from_epoch() {
  awk -v t="$1" 'BEGIN {
    t = int(t); days = int(t / 86400); secs = t - days * 86400
    if (secs < 0) { secs += 86400; days -= 1 }
    z = days + 719468
    era = int((z >= 0 ? z : z - 146096) / 146097)
    doe = z - era * 146097
    yoe = int((doe - int(doe / 1460) + int(doe / 36524) - int(doe / 146096)) / 365)
    y = yoe + era * 400
    doy = doe - (365 * yoe + int(yoe / 4) - int(yoe / 100))
    mp = int((5 * doy + 2) / 153)
    d = doy - int((153 * mp + 2) / 5) + 1
    m = mp + (mp < 10 ? 3 : -9)
    y += (m <= 2)
    printf "%04d-%02d-%02dT%02d:%02d:%02dZ\n", y, m, d, int(secs / 3600), int((secs % 3600) / 60), secs % 60
  }'
}

gads_now_epoch() {
  if [ -n "${GADS_NOW:-}" ]; then
    gads_epoch_from_iso "$GADS_NOW"
  else
    date -u +%s
  fi
}

gads_now_iso() {
  gads_iso_from_epoch "$(gads_now_epoch)"
}

# YYYY-MM-DD for "today" or for N days before today.
gads_today() {
  gads_now_iso | cut -c1-10
}

gads_date_days_ago() {
  local n="$1"
  gads_iso_from_epoch $(( $(gads_now_epoch) - n * 86400 )) | cut -c1-10
}

# ── Ids ─────────────────────────────────────────────────────────────────────
# gads_new_hex <salt>  → 6 hex chars in GADS_LAST_HEX (no subshell, so the
# deterministic counter advances). With GADS_NOW set the value is derived from
# GADS_ID_SEED + salt + counter (test-only); otherwise from /dev/urandom.
_GADS_ID_COUNTER=0
gads_new_hex() {
  local salt="${1:-}"
  _GADS_ID_COUNTER=$((_GADS_ID_COUNTER + 1))
  if [ -n "${GADS_NOW:-}" ]; then
    # shellcheck disable=SC2034  # read by callers
    GADS_LAST_HEX=$(printf '%s:%s:%s' "${GADS_ID_SEED:-0}" "$salt" "$_GADS_ID_COUNTER" | gads_sha256 | cut -c1-6)
  else
    # shellcheck disable=SC2034
    GADS_LAST_HEX=$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')
  fi
}

gads_compact_now() {
  # YYYYMMDD-HHMMSS (UTC)
  gads_now_iso | sed -E 's/^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2}).*/\1\2\3-\4\5\6/'
}

# ── Misc ────────────────────────────────────────────────────────────────────
gads_normalize_cid() {
  printf '%s' "$1" | tr -d '-' | tr -d '[:space:]'
}

gads_upper() { printf '%s' "$1" | tr '[:lower:]' '[:upper:]'; }
gads_lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# Escape a string for a GAQL single-quoted literal (backslash, then quote).
gads_gaql_escape() {
  local s="$1"
  s=$(printf '%s' "$s" | sed -e 's/\\/\\\\/g' -e "s/'/\\\\'/g")
  printf '%s' "$s"
}

# GADS_READ_ONLY=1 is a global kill switch for every write path.
gads_refuse_if_read_only() {
  if [ "${GADS_READ_ONLY:-0}" = "1" ]; then
    gads_die 2 "GADS_READ_ONLY=1 is set: live writes are disabled. Nothing was changed."
  fi
}

# Is there an interactive terminal we can prompt on (never stdin)?
gads_have_tty() {
  ( exec 3</dev/tty ) 2>/dev/null
}

# Read one line from the controlling terminal. Never reads stdin.
gads_read_tty() {
  local prompt="$1" answer=""
  printf '%s' "$prompt" > /dev/tty
  IFS= read -r answer < /dev/tty || true
  printf '%s\n' "$answer"
}
