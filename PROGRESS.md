# i7zip 0.1.0-alpha — progress

Branch: `release/0.1.0` (main = initial commit only; no tags).

## Done
- [x] I7zipCore (Linux + macOS) with tests; self-test 63 checks pass on Linux with real 7zz 26.06
- [x] SwiftUI app (all v01 screens), Quick Actions, Keychain, --selftest / --selftest-ui
- [x] packaging/build-macos.sh, 7zz.lock (+ update script), Info.plist, icon set, Linux test script
- [x] README, CHANGELOG, docs/ARCHITECTURE.md, LICENSE (MIT), THIRD-PARTY-NOTICES.txt

- [x] First Mac build (01de6c0): Xcode, Swift 6.4.2, macOS 26 SDK; XCTest 24/24, self-test 63/63, codesign OK
- [x] Follow-up: License.txt check now SHA-256 + exact block compare (was a CRLF false positive);
      Mac build gates on XCTest "Executed N tests" (fails on 0 tests / failures), swift-testing disabled

- [x] Gate 01de6c0 NO-GO fixes: H1 quarantine propagation (selftest),
      M1 .tar.xz/.txz/.tar.bz2/.tbz2/.tgz browse, L1 link chains, L2 xz keeps extension, L3 error text,
      L4 CRLF license compare, L5 About "0.1.0 (alpha)", L6 duplicates never overwrite (-aou + warning),
      L7 partial folder excluded from archive, failed drag leaves no temp folder, I7ZIP_7ZZ debug-only.
      Linux: XCTest 38/38, self-test 85/85.

- [x] Gate 3d415d8 fixes: N1 LSFileQuarantineEnabled removed; N2 untagged-volume prompt
      (probe before extracting, ask once, Cancel default, fail closed on other errno)

## Waiting on
- [ ] Tester gate
- [ ] Mac rebuild + tester re-gate of the gate-fix commit (app code changed; macOS UI compiled only on the Mac)

## Box notes
- Swift: /workspace/toolchains/swift-6.4.3-RELEASE-debian13/usr/bin
- `./packaging/test-linux.sh` = full Linux check
