# i7zip 0.1.0-alpha — progress

Branch: `release/0.1.0` (main = initial commit only; no tags).

## Done
- [x] I7zipCore (Linux + macOS): slt parser, -bsp1 progress parser, path safety, argument builder, format table, tree, ArchiveService (open/extract/test/create/add/drag), SevenZip runner (stdin passwords, pause/cancel), SelfTest, TarWriter fixtures
- [x] XCTest suite + integration self-test (Linux: 24 tests, self-test 60 checks, real 7zz 26.06)

## Next
- [ ] SwiftUI app (Sources/i7zip): main window, empty/drop, create sheet, progress, password, about, licenses, conflict alert, quick actions URL handling, --selftest / --selftest-ui
- [ ] packaging: 7zz.lock, build-macos.sh, Info.plist, workflows, icon
- [ ] docs: README, CHANGELOG, ARCHITECTURE, THIRD-PARTY-NOTICES
- [ ] gitleaks, create private repo, push release/0.1.0

## Box notes
- Swift: /workspace/toolchains/swift-6.4.3-RELEASE-debian13/usr/bin
- Linux 7zz: /workspace/toolchains/7zl/7zz ; mac 7zz: /workspace/toolchains/7zm/7zz
- Test: `I7ZIP_7ZZ=/workspace/toolchains/7zl/7zz swift test`
