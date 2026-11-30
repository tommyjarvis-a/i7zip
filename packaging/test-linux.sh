#!/bin/bash
# Linux check of the platform-independent core: downloads the locked Linux
# 7zz, verifies its SHA-256, then runs `swift test` and the shared self-test.
#   ./packaging/test-linux.sh            (needs a Swift 5.9+ toolchain on PATH)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
lock() { sed -n "s/^$1=//p" "$ROOT/packaging/7zz.lock" | head -1; }
CACHE="$ROOT/packaging/vendor-cache"; mkdir -p "$CACHE"
ARCHIVE="$(lock SEVENZIP_LINUX_X64_ARCHIVE)"; URL="$(lock SEVENZIP_LINUX_X64_URL)"; SHA="$(lock SEVENZIP_LINUX_X64_SHA256)"
[ -f "$CACHE/$ARCHIVE" ] || curl -fL --retry 3 -o "$CACHE/$ARCHIVE" "$URL"
echo "$SHA  $CACHE/$ARCHIVE" | sha256sum -c -
DIR="$CACHE/linux-x64-$(lock SEVENZIP_VERSION)"; mkdir -p "$DIR"; tar -xJf "$CACHE/$ARCHIVE" -C "$DIR"
cd "$ROOT"
I7ZIP_7ZZ="$DIR/7zz" swift test
swift build --product i7zip-selftest
"$(swift build --show-bin-path)/i7zip-selftest" "$DIR/7zz"
