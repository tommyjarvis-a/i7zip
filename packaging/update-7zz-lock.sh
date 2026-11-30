#!/bin/bash
# Look up the latest stable 7-Zip on https://www.7-zip.org/download.html,
# download the macOS and Linux x64 console builds, and rewrite
# packaging/7zz.lock with their SHA-256 and the SHA-256 of 7-Zip's License.txt,
# and refresh the License.txt block in THIRD-PARTY-NOTICES.txt. Review the diff
# before committing.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PAGE="$(curl -fsSL https://www.7-zip.org/download.html)"
LINE="$(printf '%s' "$PAGE" | grep -oE 'Download 7-Zip [0-9]+\.[0-9]+ \([0-9-]+\)' | head -1)"
VER="$(echo "$LINE" | awk '{print $3}')"; DATE="$(echo "$LINE" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}')"
[ -n "$VER" ] || { echo "couldn't find the latest version" >&2; exit 1; }
NODOT="${VER/./}"
url_for() { printf '%s' "$PAGE" | grep -oE "href=\"[^\"]*7z${NODOT}-$1\.tar\.xz\"" | head -1 | sed -e 's/^href="//' -e 's/"$//' -e 's#^a/#https://www.7-zip.org/a/#'; }
MAC_URL="$(url_for mac)"; LIN_URL="$(url_for linux-x64)"
[ -n "$MAC_URL" ] && [ -n "$LIN_URL" ] || { echo "download links for $VER not found" >&2; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
curl -fL -o "$TMP/mac.tar.xz" "$MAC_URL"; curl -fL -o "$TMP/linux.tar.xz" "$LIN_URL"
sha() { if command -v shasum >/dev/null; then shasum -a 256 "$1"; else sha256sum "$1"; fi | awk '{print $1}'; }
MAC_SHA="$(sha "$TMP/mac.tar.xz")"; LIN_SHA="$(sha "$TMP/linux.tar.xz")"
mkdir "$TMP/mac"; tar -xJf "$TMP/mac.tar.xz" -C "$TMP/mac" License.txt
LIC_SHA="$(sha "$TMP/mac/License.txt")"
"$ROOT/packaging/refresh-notices.sh" "$TMP/mac/License.txt" >/dev/null
{
  sed -n '1,/^SEVENZIP_VERSION=/p' "$ROOT/packaging/7zz.lock" | sed '$d'
  echo "SEVENZIP_VERSION=$VER"
  echo "SEVENZIP_RELEASE_DATE=$DATE"
  echo "SEVENZIP_MAC_ARCHIVE=$(basename "$MAC_URL")"
  echo "SEVENZIP_MAC_URL=$MAC_URL"
  echo "SEVENZIP_MAC_SHA256=$MAC_SHA"
  echo "# SHA-256 of License.txt inside the tarballs (same file in mac and linux); THIRD-PARTY-NOTICES.txt embeds it."
  echo "SEVENZIP_LICENSE_SHA256=$LIC_SHA"
  echo "# Linux x64 build, used only for the Linux unit/integration tests (packaging/test-linux.sh)."
  echo "SEVENZIP_LINUX_X64_ARCHIVE=$(basename "$LIN_URL")"
  echo "SEVENZIP_LINUX_X64_URL=$LIN_URL"
  echo "SEVENZIP_LINUX_X64_SHA256=$LIN_SHA"
} > "$TMP/lock"
mv "$TMP/lock" "$ROOT/packaging/7zz.lock"
echo "7zz.lock -> $VER ($DATE)"; git -C "$ROOT" diff --stat -- packaging/7zz.lock THIRD-PARTY-NOTICES.txt || true
