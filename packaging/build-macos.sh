#!/bin/bash
# Build i7zip.app and i7zip-<version>-arm64.zip on macOS (Xcode Command Line Tools are enough).
#
#   ./packaging/build-macos.sh [--smoke] [--out DIR] [--skip-tests]
#
#   --smoke       run the self-tests on the built app: `i7zip --selftest` (list/extract/create/test,
#                 wrong password, traversal fixtures, cancel) and `i7zip --selftest-ui` (opens the real
#                 windows and sheets for a few seconds; set I7ZIP_SKIP_UI_SELFTEST=1 to skip).
#   --out DIR     where the zip goes (default: <repo>/builds; env OUT works too). Spaces are fine.
#   --skip-tests  don't run the XCTest suite (it is skipped, loudly, only when XCTest isn't installed;
#                 otherwise the build fails if XCTest runs 0 tests or any test fails).
#
# Environment:
#   I7ZIP_SIGN_IDENTITY  codesign identity (default "-" = ad-hoc). A stable identity (e.g. a free
#                        "Apple Development" certificate) keeps macOS privacy grants across rebuilds.
#   SEVENZIP_TARBALL     use this local 7z<ver>-mac.tar.xz instead of downloading (still SHA-checked).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SMOKE=0
SKIP_TESTS=0
OUT="${OUT:-$ROOT/builds}"
while [ $# -gt 0 ]; do
  case "$1" in
    --smoke) SMOKE=1 ;;
    --skip-tests) SKIP_TESTS=1 ;;
    --out) shift; OUT="${1:?--out needs a directory}" ;;
    --out=*) OUT="${1#--out=}" ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

say()  { printf '\n==> %s\n' "$*"; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }

[ "$(uname -s)" = "Darwin" ] || die "build-macos.sh must run on macOS (this is $(uname -s)). On Linux use packaging/test-linux.sh."
command -v swift >/dev/null || die "swift not found. Install the Xcode Command Line Tools: xcode-select --install"

VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
SHORT_VERSION="${VERSION%%-*}"
BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
ARCH=arm64
APP_NAME="i7zip"
ZIP_NAME="$APP_NAME-$VERSION-$ARCH.zip"
WORK="$ROOT/.build/package"
APP="$WORK/$APP_NAME.app"
CACHE="$ROOT/packaging/vendor-cache"
mkdir -p "$OUT" "$CACHE" "$WORK"
OUT="$(cd "$OUT" && pwd)"

lock() { sed -n "s/^$1=//p" "$ROOT/packaging/7zz.lock" | head -1; }
SZ_VERSION="$(lock SEVENZIP_VERSION)"
SZ_ARCHIVE="$(lock SEVENZIP_MAC_ARCHIVE)"
SZ_URL="$(lock SEVENZIP_MAC_URL)"
SZ_SHA="$(lock SEVENZIP_MAC_SHA256)"
SZ_LICENSE_SHA="$(lock SEVENZIP_LICENSE_SHA256)"
[ -n "$SZ_VERSION" ] && [ -n "$SZ_URL" ] && [ -n "$SZ_SHA" ] && [ -n "$SZ_LICENSE_SHA" ] || die "packaging/7zz.lock is incomplete"

say "i7zip $VERSION ($ARCH), 7zz $SZ_VERSION, output: $OUT"

# 1. Compare the lock with the latest version listed on 7-zip.org (informational).
say "Checking the latest 7-Zip on https://www.7-zip.org/download.html"
LATEST="$(curl -fsSL --max-time 20 https://www.7-zip.org/download.html 2>/dev/null \
  | grep -oE 'Download 7-Zip [0-9]+\.[0-9]+ \([0-9-]+\)' | head -1 | awk '{print $3}' || true)"
if [ -z "$LATEST" ]; then
  warn "couldn't read the 7-Zip download page; building with the locked $SZ_VERSION"
elif [ "$LATEST" = "$SZ_VERSION" ]; then
  echo "7-zip.org lists $LATEST, same as packaging/7zz.lock"
else
  NEWER="$(printf '%s\n%s\n' "$LATEST" "$SZ_VERSION" | sort -t. -k1,1n -k2,2n | tail -1)"
  if [ "$NEWER" = "$LATEST" ]; then
    warn "7-zip.org lists $LATEST but packaging/7zz.lock pins $SZ_VERSION. Building $SZ_VERSION; run packaging/update-7zz-lock.sh to move up."
  else
    echo "7-zip.org lists $LATEST; lock pins $SZ_VERSION"
  fi
fi

# 2. Fetch and verify 7zz.
TARBALL="${SEVENZIP_TARBALL:-$CACHE/$SZ_ARCHIVE}"
if [ ! -f "$TARBALL" ]; then
  say "Downloading $SZ_URL"
  curl -fL --retry 3 --max-time 300 -o "$TARBALL.part" "$SZ_URL"
  mv "$TARBALL.part" "$TARBALL"
fi
GOT_SHA="$(shasum -a 256 "$TARBALL" | awk '{print $1}')"
if [ "$GOT_SHA" != "$SZ_SHA" ]; then
  rm -f "$CACHE/$SZ_ARCHIVE"
  die "SHA-256 mismatch for $SZ_ARCHIVE: got $GOT_SHA, expected $SZ_SHA (packaging/7zz.lock). Refusing to build."
fi
echo "SHA-256 OK: $GOT_SHA"
SZ_DIR="$WORK/7zz-$SZ_VERSION"
rm -rf "$SZ_DIR"; mkdir -p "$SZ_DIR"
tar -xJf "$TARBALL" -C "$SZ_DIR"
[ -x "$SZ_DIR/7zz" ] || die "7zz not found in $SZ_ARCHIVE"
lipo -archs "$SZ_DIR/7zz" | grep -qw arm64 || die "7zz in $SZ_ARCHIVE has no arm64 slice"
BANNER="$("$SZ_DIR/7zz" | grep -m1 '^7-Zip' || true)"
echo "$BANNER" | grep -q " $SZ_VERSION " || die "7zz reports '$BANNER', expected version $SZ_VERSION"
echo "$BANNER"

# 3. Build.
say "swift build (release)"
cd "$ROOT"
SWIFT_ARCH_FLAGS=()
[ "$(uname -m)" = "arm64" ] || SWIFT_ARCH_FLAGS=(--arch arm64)
swift build -c release --product i7zip ${SWIFT_ARCH_FLAGS[@]+"${SWIFT_ARCH_FLAGS[@]}"}
BIN_DIR="$(swift build -c release --show-bin-path ${SWIFT_ARCH_FLAGS[@]+"${SWIFT_ARCH_FLAGS[@]}"})"
[ -x "$BIN_DIR/i7zip" ] || die "build produced no i7zip binary in $BIN_DIR"

if [ "$SKIP_TESTS" = 0 ]; then
  say "XCTest suite (I7zipCoreTests, with the bundled 7zz)"
  # XCTest ships with Xcode and with recent Command Line Tools. Look for it explicitly.
  DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
  XCTEST_BIN="$(xcrun --find xctest 2>/dev/null || true)"
  XCTEST_FW=""
  for fw in "$DEV_DIR/Platforms/MacOSX.platform/Developer/Library/Frameworks/XCTest.framework" \
            "$DEV_DIR/Library/Frameworks/XCTest.framework"; do
    [ -d "$fw" ] && { XCTEST_FW="$fw"; break; }
  done
  if [ -z "$XCTEST_BIN" ] && [ -z "$XCTEST_FW" ]; then
    printf '\n*** SKIPPED: XCTest is not available (developer dir: %s; no xctest via xcrun, no XCTest.framework).\n' "${DEV_DIR:-none}"
    printf '*** Install Xcode (or newer Command Line Tools) to run the unit tests; the app --selftest still runs.\n'
  else
    echo "XCTest: ${XCTEST_BIN:-$XCTEST_FW} (developer dir $DEV_DIR)"
    TEST_FLAGS=()
    # Only XCTest is used; turn swift-testing off where supported so its "0 tests" line can't confuse anyone.
    TEST_HELP="$(swift test --help 2>/dev/null || true)"
    case "$TEST_HELP" in *--disable-swift-testing*) TEST_FLAGS+=(--disable-swift-testing) ;; esac
    TEST_LOG="$WORK/swift-test.log"
    set +e
    I7ZIP_7ZZ="$SZ_DIR/7zz" swift test ${TEST_FLAGS[@]+"${TEST_FLAGS[@]}"} 2>&1 | tee "$TEST_LOG"
    TEST_RC=${PIPESTATUS[0]}
    set -e
    # XCTest prints "Test Suite 'All tests' passed/failed …" then "Executed N tests, with M failures …".
    SUMMARY="$(grep -A1 "^Test Suite 'All tests'" "$TEST_LOG" | grep -E 'Executed [0-9]+ tests?, with [0-9]+ failures?' | tail -1 || true)"
    [ -n "$SUMMARY" ] || die "no XCTest summary line in the swift test output (exit $TEST_RC, log: $TEST_LOG)"
    N_TESTS="$(echo "$SUMMARY" | sed -E 's/.*Executed ([0-9]+) tests?.*/\1/')"
    N_FAIL="$(echo "$SUMMARY" | sed -E 's/.*with ([0-9]+) failures?.*/\1/')"
    echo "XCTest summary: $N_TESTS tests, $N_FAIL failures (swift test exit $TEST_RC)"
    [ "$N_TESTS" -gt 0 ] || die "XCTest ran 0 tests (log: $TEST_LOG)"
    [ "$N_FAIL" = 0 ] && [ "$TEST_RC" = 0 ] || die "XCTest failed: $N_FAIL failures, exit $TEST_RC (log: $TEST_LOG)"
    grep -q '^SELFTEST OK' "$TEST_LOG" || die "the integration test didn't run the self-test (log: $TEST_LOG)"
  fi
fi

# 4. Assemble the bundle.
say "Assembling $APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/i7zip" "$APP/Contents/MacOS/i7zip"
cp "$SZ_DIR/7zz" "$APP/Contents/MacOS/7zz"
chmod 755 "$APP/Contents/MacOS/i7zip" "$APP/Contents/MacOS/7zz"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@SHORT_VERSION@/$SHORT_VERSION/g" \
    -e "s/@BUILD_NUMBER@/$BUILD_NUMBER/g" -e "s/@SEVENZIP_VERSION@/$SZ_VERSION/g" \
    "$ROOT/packaging/Info.plist" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
iconutil -c icns "$ROOT/packaging/icon/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/Resources/ArchiveGlyph.png" "$APP/Contents/Resources/"
cp "$ROOT/THIRD-PARTY-NOTICES.txt" "$ROOT/LICENSE" "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/7-Zip"
cp "$SZ_DIR/License.txt" "$SZ_DIR/readme.txt" "$SZ_DIR/History.txt" "$APP/Contents/Resources/7-Zip/"
cp -R "$ROOT/packaging/QuickActions" "$APP/Contents/Resources/QuickActions"
# 7-Zip's License.txt must be the one the lock and THIRD-PARTY-NOTICES.txt were made from.
LIC_SHA="$(shasum -a 256 "$SZ_DIR/License.txt" | awk '{print $1}')"
[ "$LIC_SHA" = "$SZ_LICENSE_SHA" ] || die "7-Zip License.txt SHA-256 is $LIC_SHA, lock says $SZ_LICENSE_SHA. Run packaging/refresh-notices.sh on it and update SEVENZIP_LICENSE_SHA256."
"$ROOT/packaging/refresh-notices.sh" --check "$SZ_DIR/License.txt" \
  || die "THIRD-PARTY-NOTICES.txt doesn't embed this License.txt; run packaging/refresh-notices.sh \"$SZ_DIR/License.txt\""
echo "7-Zip License.txt matches the lock and THIRD-PARTY-NOTICES.txt"

plutil -lint "$APP/Contents/Info.plist" >/dev/null
for w in "$APP/Contents/Resources/QuickActions/"*.workflow; do
  plutil -lint "$w/Contents/Info.plist" "$w/Contents/document.wflow" >/dev/null
done
xattr -cr "$APP" 2>/dev/null || true

# 5. Sign (7zz first, then the app).
IDENTITY="${I7ZIP_SIGN_IDENTITY:--}"
say "codesign (identity: $IDENTITY)"
SIGN_FLAGS=(--force --sign "$IDENTITY" --timestamp=none)
[ "$IDENTITY" = "-" ] || SIGN_FLAGS+=(--options runtime)
# (7zz arrives linker-signed, so codesign reports "replacing existing signature"; that's expected.)
sign() {
  local out rc=0
  out="$(codesign "${SIGN_FLAGS[@]}" "$@" 2>&1)" || rc=$?
  [ -z "$out" ] || printf '%s\n' "$out" | grep -v 'replacing existing signature' || true
  [ "$rc" = 0 ] || die "codesign failed ($rc): $*"
}
sign --identifier org.7-zip.7zz "$APP/Contents/MacOS/7zz"
sign "$APP"
codesign --verify --deep --strict "$APP"
echo "signature OK"

# 6. Smoke tests.
if [ "$SMOKE" = 1 ]; then
  say "Smoke: --version"
  "$APP/Contents/MacOS/i7zip" --version | grep -q "$VERSION" || die "--version didn't report $VERSION"
  say "Smoke: --selftest (bundled 7zz on generated fixtures)"
  "$APP/Contents/MacOS/i7zip" --selftest | tee "$WORK/selftest.log" || true
  grep -q '^SELFTEST OK' "$WORK/selftest.log" || die "--selftest failed (log: $WORK/selftest.log)"
  if [ "${I7ZIP_SKIP_UI_SELFTEST:-0}" = 1 ]; then
    warn "I7ZIP_SKIP_UI_SELFTEST=1: skipped --selftest-ui"
  else
    say "Smoke: --selftest-ui (opens i7zip windows for ~15 s)"
    "$APP/Contents/MacOS/i7zip" --selftest-ui > "$WORK/selftest-ui.log" 2>&1 &
    UI_PID=$!
    for _ in $(seq 1 120); do kill -0 "$UI_PID" 2>/dev/null || break; sleep 1; done
    if kill -0 "$UI_PID" 2>/dev/null; then kill "$UI_PID" 2>/dev/null || true; cat "$WORK/selftest-ui.log"; die "--selftest-ui timed out"; fi
    set +e; wait "$UI_PID"; UI_RC=$?; set -e
    grep -E '^(PASS|FAIL|SELFTEST)' "$WORK/selftest-ui.log" || true
    [ "$UI_RC" = 0 ] && grep -q '^SELFTEST-UI OK' "$WORK/selftest-ui.log" || die "--selftest-ui failed (exit $UI_RC, log: $WORK/selftest-ui.log)"
  fi
fi

# 7. Zip.
say "Packaging $ZIP_NAME"
rm -f "$OUT/$ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$ZIP_NAME"
ZIP_SHA="$(shasum -a 256 "$OUT/$ZIP_NAME" | awk '{print $1}')"
say "Done"
echo "app:    $APP"
echo "zip:    $OUT/$ZIP_NAME"
echo "sha256: $ZIP_SHA"
echo "7zz:    $SZ_VERSION ($SZ_SHA)"
