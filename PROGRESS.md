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

## Waiting on
- [ ] Tester gate
- [ ] Mac rebuild of the follow-up commit (build script changes only; app code unchanged)

## Box notes
- Swift: /workspace/toolchains/swift-6.4.3-RELEASE-debian13/usr/bin
- `./packaging/test-linux.sh` = full Linux check
