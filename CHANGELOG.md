# Changelog

## 0.1.0-alpha — unreleased (alpha)

First alpha of i7zip, an unofficial macOS interface for 7-Zip.

- Browse archives in a folder view with path bar, sorting and search; drag out
  to Finder; double-click to open a file.
- Extract all or selected items through a verified staging folder; Keep Both /
  Replace / Skip with Apply to all.
- Open by dropping on the window or Dock icon; document types for 7z, zip, rar,
  tar, gz, xz, bz2, iso, dmg and more; `.tar.gz`-style archives browse as tar.
- Create 7z, zip, tar, gz, xz with level, AES-256 password, encrypted names
  (7z), split volumes and destination; add files to an open 7z/zip/tar.
- Test archives; progress sheet with Pause and Cancel (partial output removed).
- Password prompt with wrong-password state and optional Keychain storage.
- Path-traversal, absolute-path and symlink-escape protection.
- Finder Quick Actions: Compress with i7zip, Extract with i7zip.
- About window and Licenses / Acknowledgements panel.
- Bundles the official 7-Zip 26.06 `7zz` (downloaded and SHA-256-verified at
  build time).
- `--selftest` and `--selftest-ui` for build smoke tests.
- Packaging: the 7-Zip License.txt check is deterministic (SHA-256 in
  `packaging/7zz.lock` plus an exact compare with THIRD-PARTY-NOTICES.txt), and
  the Mac build fails if the XCTest suite runs 0 tests or any test fails.
- Security: files extracted, dragged out or opened from a quarantined
  (downloaded) archive keep its `com.apple.quarantine` flag, so Gatekeeper
  still checks them. Symlink chains are resolved before and after extraction.
- `.tar.xz`, `.txz`, `.tar.bz2` and `.tbz2` browse the tar inside, like
  `.tar.gz`; plain `.xz`/`.bz2` files list their one file.
- Duplicate names inside an archive are kept as `name_1` with a warning
  instead of overwriting; compressing a folder into itself no longer adds the
  temporary folder; gz/xz keep the file's extension in the default name;
  clearer messages for damaged or truncated archives; About shows
  "Version 0.1.0 (alpha)".
- Extracting a downloaded archive to a disk that can't keep macOS's
  downloaded-file safety tag (SMB shares, FAT, exFAT) asks first, with Cancel
  as the default, instead of failing.
