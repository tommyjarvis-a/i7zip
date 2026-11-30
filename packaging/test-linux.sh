#!/bin/bash
# Linux check of the platform-independent core: downloads the locked Linux
# 7zz, verifies its SHA-256 and the License.txt in THIRD-PARTY-NOTICES.txt, then runs `swift test` and the shared self-test.
#   ./packaging/test-linux.sh            (needs a Swift 5.9+ toolchain on PATH)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
lock() { sed -n "s/^$1=//p" "$ROOT/packaging/7zz.lock" | head -1; }
CACHE="$ROOT/packaging/vendor-cache"; mkdir -p "$CACHE"
ARCHIVE="$(lock SEVENZIP_LINUX_X64_ARCHIVE)"; URL="$(lock SEVENZIP_LINUX_X64_URL)"; SHA="$(lock SEVENZIP_LINUX_X64_SHA256)"
[ -f "$CACHE/$ARCHIVE" ] || curl -fL --retry 3 -o "$CACHE/$ARCHIVE" "$URL"
echo "$SHA  $CACHE/$ARCHIVE" | sha256sum -c -
DIR="$CACHE/linux-x64-$(lock SEVENZIP_VERSION)"; mkdir -p "$DIR"; tar -xJf "$CACHE/$ARCHIVE" -C "$DIR"
# The notices must embed exactly the License.txt shipped with the locked 7zz.
echo "$(lock SEVENZIP_LICENSE_SHA256)  $DIR/License.txt" | sha256sum -c -
"$ROOT/packaging/refresh-notices.sh" --check "$DIR/License.txt" || { echo "THIRD-PARTY-NOTICES.txt is out of date: run packaging/refresh-notices.sh $DIR/License.txt" >&2; exit 1; }
cd "$ROOT"
I7ZIP_7ZZ="$DIR/7zz" swift test
swift build --product i7zip-selftest
"$(swift build --show-bin-path)/i7zip-selftest" "$DIR/7zz"
