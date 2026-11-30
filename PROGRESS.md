# i7zip 0.1.0-alpha — progress

Branch: `release/0.1.0` (main = initial commit only; no tags).

## Done
- [x] I7zipCore (Linux + macOS) with tests; self-test 63 checks pass on Linux with real 7zz 26.06
- [x] SwiftUI app (all v01 screens), Quick Actions, Keychain, --selftest / --selftest-ui
- [x] packaging/build-macos.sh, 7zz.lock (+ update script), Info.plist, icon set, Linux test script
- [x] README, CHANGELOG, docs/ARCHITECTURE.md, LICENSE (MIT), THIRD-PARTY-NOTICES.txt

## Waiting on
- [ ] First Mac build by Grok Bot (SwiftUI code has never been compiled: Linux box has no macOS SDK)
- [ ] Tester gate

## Box notes
- Swift: /workspace/toolchains/swift-6.4.3-RELEASE-debian13/usr/bin
- `./packaging/test-linux.sh` = full Linux check
