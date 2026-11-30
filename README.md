# i7zip

**An unofficial native macOS interface for 7-Zip.** i7zip is a SwiftUI app that
bundles the official 7-Zip console program (`7zz`) and drives it for you:
browse, extract, create and test archives.

> i7zip is **not affiliated with, endorsed by, or a substitute for 7-Zip or
> Igor Pavlov**. "Powered by 7-Zip" means it runs the official, unmodified `7zz`
> binary from [7-zip.org](https://www.7-zip.org). The i7zip name and icon are
> original.

Status: **0.1.0-alpha** — first test build. Expect rough edges.

## Features (0.1.0-alpha)

- Open and browse archives folder by folder (path bar, sortable Name / Size /
  Packed / Modified columns, search across the whole archive).
- Drag files out of the archive to Finder; double-click a file to open it.
- Extract everything or just the selection; extraction is staged and checked
  before anything lands in the destination folder.
- Drop an archive on the window or the Dock icon to open it; drop other files to
  start a new archive.
- Formats: everything `7zz` reads — 7z, zip, rar (extract only), tar, gz, xz,
  bz2, iso, dmg, cab, wim, cpio, rpm, deb, zst, … — and `.tar.gz` / `.tgz` /
  `.tar.xz` / `.tar.bz2` browse as the tar inside.
- Create 7z, zip, tar, gz or xz with compression level (Store … Ultra, default
  Normal), AES-256 password, encrypted file names (7z, on by default with a
  password), split volumes (100 MB, 700 MB, 4 GB FAT32, custom) and destination.
- Add files to an open 7z / zip / tar.
- Test archive integrity.
- Progress with Pause and Cancel (cancel stops 7zz and removes partial output).
- Password prompt with a wrong-password state; optional "Remember in Keychain".
- Finder Quick Actions: **Compress with i7zip** and **Extract with i7zip**.
- About window and Licenses / Acknowledgements panel with the full notices.

## Requirements

- macOS 14 Sonoma or later, Apple silicon (arm64).
- To build: Xcode Command Line Tools 16 or later (Swift 6 toolchain, macOS 15 SDK; `xcode-select --install`). Full Xcode isn't
  needed. No Homebrew.

## Build

```sh
git clone https://github.com/tommyjarvis-a/i7zip.git src
cd src
./packaging/build-macos.sh --smoke                    # zip goes to ./builds/
./packaging/build-macos.sh --smoke --out "$HOME/Dev/_GrokBot Projects/i7zip/builds"
```

The script:

1. Reads `packaging/7zz.lock` and checks the latest version listed on
   <https://www.7-zip.org/download.html> (it warns if a newer 7-Zip exists, but
   always builds the locked version).
2. Downloads `7z<ver>-mac.tar.xz` from the link 7-zip.org publishes (the 7-Zip
   GitHub release), **verifies its SHA-256 against the lock** and refuses to
   build on a mismatch. The download is cached in `packaging/vendor-cache/`
   (git-ignored). The `7zz` binary is never committed.
3. Builds the app with `swift build -c release`, runs `swift test` (skipped if
   the Command Line Tools have no XCTest), assembles `i7zip.app` (with `7zz` in
   `Contents/MacOS/`), and signs it ad-hoc (or with `I7ZIP_SIGN_IDENTITY`).
4. With `--smoke`: runs `i7zip --selftest` (list, extract, create and test on
   generated fixtures with the bundled 7zz, wrong passwords, hostile traversal
   archives that must be refused, cancel/cleanup) and `i7zip --selftest-ui`
   (opens the real windows and sheets for ~15 s). Set
   `I7ZIP_SKIP_UI_SELFTEST=1` to skip the UI part.
5. Writes `i7zip-0.1.0-alpha-arm64.zip` and prints its SHA-256.

Install: unzip, move `i7zip.app` to `/Applications`, open it once.

### Updating 7-Zip

`./packaging/update-7zz-lock.sh` looks up the latest stable 7-Zip on
7-zip.org, downloads the macOS and Linux builds and rewrites
`packaging/7zz.lock` with their SHA-256 and the SHA-256 of 7-Zip's
`License.txt`, and refreshes the License.txt block in `THIRD-PARTY-NOTICES.txt`
(`packaging/refresh-notices.sh`). Review the diff and commit. The Mac build and
`packaging/test-linux.sh` fail if the shipped License.txt doesn't match.

Current lock: 7-Zip **26.06** (2026-11-06),
`7z2606-mac.tar.xz` SHA-256
`b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd`.

## Finder Quick Actions

i7zip ships two Automator Quick Actions inside the app
(`i7zip.app/Contents/Resources/QuickActions/`).

- **Install from the app:** File › Install Finder Quick Actions… copies them to
  `~/Library/Services/`.
- **Or by hand:** copy both `.workflow` bundles from that folder into
  `~/Library/Services/` (Finder › Go › Go to Folder… › `~/Library/Services`).

Then right-click files in Finder › Quick Actions (or Services) ›
**Compress with i7zip** / **Extract with i7zip**. If they don't show up, enable
them in System Settings › General › Login Items & Extensions › Finder (or
Keyboard › Keyboard Shortcuts › Services › Files and Folders).

Compress opens the Create Archive sheet with the selection. Extract unpacks each
archive next to itself (several top-level items go into a folder named after the
archive) and reveals the result. The workflows hand the file list to i7zip
through a private temp file and an `i7zip://` URL; i7zip must be in
`/Applications` (or have been opened once) so macOS knows where it is.

## Safety

- Before extracting, i7zip checks the listing and **refuses** archives with
  absolute paths, `..` components, or links that point outside the destination.
- 7zz extracts into a hidden staging folder inside the destination; the result
  is checked again (no escaping symlinks) and only then moved into place.
- Nothing is overwritten without asking: Keep Both / Replace / Skip, with
  "Apply to all". Replaced items go to the Trash.
- Passwords are passed to 7zz over stdin, never on the command line, and never
  logged. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).
- No network access at runtime; nothing listens on a port.

## Development on Linux

The platform-independent core (`Sources/I7zipCore`) builds and tests on Linux:

```sh
./packaging/test-linux.sh   # downloads + verifies the Linux 7zz, runs swift test and the self-test
```

## License

i7zip's code is MIT licensed — see [LICENSE](LICENSE). The bundled 7-Zip is
© Igor Pavlov under the GNU LGPL (with the unRAR license restriction and BSD
parts); see [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt), which is also
shown in the app's Licenses panel. 7-Zip source: <https://www.7-zip.org/download.html>.
