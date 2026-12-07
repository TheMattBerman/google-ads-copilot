#!/usr/bin/env bash
# build-release.sh — build a public-safe, versioned release bundle.
#
# Usage:
#   ./scripts/package/build-release.sh            # version from VERSION
#   ./scripts/package/build-release.sh 0.5.1      # explicit version
#   OUT_DIR=/tmp/dist ./scripts/package/build-release.sh
#
# Output:
#   $OUT_DIR/google-ads-copilot-<version>.tar.gz   (default OUT_DIR: dist/)
#   $OUT_DIR/SHA256SUMS
#
# Install a bundle with: ./install.sh <bundle.tar.gz>

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
VERSION="${1:-$(cat "${ROOT_DIR}/VERSION")}"

OUT_DIR="${OUT_DIR:-${ROOT_DIR}/dist}"
STAGE_ROOT="${OUT_DIR}/stage"
STAGE_DIR="${STAGE_ROOT}/google-ads-copilot-${VERSION}"
TARBALL="${OUT_DIR}/google-ads-copilot-${VERSION}.tar.gz"
SUMS_FILE="${OUT_DIR}/SHA256SUMS"

echo "Building release bundle: google-ads-copilot-${VERSION}"

rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"

for f in README.md ARCHITECTURE.md APPLY-LAYER.md OPERATOR-PLAYBOOK.md DEMO-WORKFLOW.md CHANGELOG.md \
         CLAUDE.md AGENTS.md VERSION LICENSE install.sh uninstall.sh; do
  cp "${ROOT_DIR}/${f}" "${STAGE_DIR}/${f}"
done
for d in google-ads skills agents scripts drafts evals tests data examples workspace-template; do
  cp -R "${ROOT_DIR}/${d}" "${STAGE_DIR}/${d}"
done
# The repo-root references/ is a symlink to google-ads/references (for git checkouts).
cp -P "${ROOT_DIR}/references" "${STAGE_DIR}/references" 2>/dev/null || true

# Never ship maintainer-only, local, or private material.
rm -rf "${STAGE_DIR}/workspace" "${STAGE_DIR}/examples/internal" "${STAGE_DIR}/reports" \
       "${STAGE_DIR}/evals/.out" "${STAGE_DIR}/.github" "${STAGE_DIR}/dist"
rm -f "${STAGE_DIR}/PUBLISH-CHECKLIST.md" \
      "${STAGE_DIR}/data/google-ads-adc-authorized-user.json" \
      "${STAGE_DIR}/data/google-ads-mcp.test.env.sh"
find "$STAGE_DIR" \( -name '__pycache__' -o -name '*.pyc' -o -name '.DS_Store' -o -name 'requests.log' -o -name '.mock-state' \) \
  -prune -exec rm -rf {} + 2>/dev/null || true

echo "Running secret/client-data scans on staged content..."

SECRET_RE='GOCSPX-|1//0[0-9A-Za-z_-]{20,}|ya29\.[0-9A-Za-z_-]{20,}'
# The two scanners hold the pattern itself; skip them, scan everything else.
SCAN_EXCLUDES="--exclude=build-release.sh --exclude=test_privacy.sh"
# shellcheck disable=SC2086  # SCAN_EXCLUDES is a fixed list of flags
if grep -rnE $SCAN_EXCLUDES "$SECRET_RE" "$STAGE_DIR" >/dev/null 2>&1; then
  echo "ERROR: credential-like pattern found in staged files:"
  # shellcheck disable=SC2086
  grep -rnE $SCAN_EXCLUDES "$SECRET_RE" "$STAGE_DIR" | head -5
  exit 1
fi

# Private client identifiers live in a local, never-committed denylist (one per line).
DENYLIST="${XDG_CONFIG_HOME:-$HOME/.config}/google-ads-copilot/publish-denylist.txt"
if [ -f "$DENYLIST" ]; then
  if grep -v '^[[:space:]]*$' "$DENYLIST" | grep -rnIiF -f - "$STAGE_DIR" >/dev/null 2>&1; then
    echo "ERROR: an entry from ${DENYLIST} was found in staged files."
    exit 1
  fi
else
  echo "NOTE: no private denylist at ${DENYLIST}; skipping the client-identifier scan."
fi

echo "Packaging tarball..."
mkdir -p "$OUT_DIR"
tar -czf "$TARBALL" -C "$STAGE_ROOT" "google-ads-copilot-${VERSION}"
rm -rf "$STAGE_ROOT"

echo "Writing checksums..."
rm -f "$SUMS_FILE"
if command -v sha256sum >/dev/null 2>&1; then
  (cd "$OUT_DIR" && sha256sum "$(basename "$TARBALL")" > "$(basename "$SUMS_FILE")")
else
  (cd "$OUT_DIR" && shasum -a 256 "$(basename "$TARBALL")" > "$(basename "$SUMS_FILE")")
fi

echo "OK:"
echo "  ${TARBALL}"
echo "  ${SUMS_FILE}"
