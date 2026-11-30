#!/bin/bash
# Rewrite the 7-Zip License.txt block in THIRD-PARTY-NOTICES.txt from a
# License.txt (normally the one inside the pinned 7z<ver>-*.tar.xz), and
# print its SHA-256 for SEVENZIP_LICENSE_SHA256 in packaging/7zz.lock.
#   ./packaging/refresh-notices.sh path/to/License.txt
#   ./packaging/refresh-notices.sh --check path/to/License.txt   (exit 1 if out of date)
# The block is stored with LF line endings (7-Zip ships CRLF); comparisons
# strip CR so the check is byte-exact and platform independent.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NOTICES="$ROOT/THIRD-PARTY-NOTICES.txt"
BEGIN="===== BEGIN 7-Zip License.txt (verbatim, LF line endings) ====="
END="===== END 7-Zip License.txt ====="
CHECK=0
[ "${1:-}" = "--check" ] && { CHECK=1; shift; }
LICENSE="${1:?usage: refresh-notices.sh [--check] License.txt}"
grep -qxF "$BEGIN" "$NOTICES" && grep -qxF "$END" "$NOTICES" || { echo "markers missing in THIRD-PARTY-NOTICES.txt" >&2; exit 2; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
tr -d '\r' < "$LICENSE" > "$TMP/license"
awk -v b="$BEGIN" -v e="$END" '$0==e{inb=0} inb{print} $0==b{inb=1}' "$NOTICES" > "$TMP/current"
if [ "$CHECK" = 1 ]; then
  cmp -s "$TMP/license" "$TMP/current"
  exit $?
fi
awk -v b="$BEGIN" -v e="$END" -v lic="$TMP/license" '
  $0==b {print; while ((getline line < lic) > 0) print line; skip=1; next}
  $0==e {skip=0}
  !skip {print}' "$NOTICES" > "$TMP/new"
mv "$TMP/new" "$NOTICES"
if command -v shasum >/dev/null; then shasum -a 256 "$LICENSE"; else sha256sum "$LICENSE"; fi | awk '{print "SEVENZIP_LICENSE_SHA256=" $1}'
