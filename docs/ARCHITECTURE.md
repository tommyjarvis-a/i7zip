# i7zip architecture

## Layout

```
Package.swift                SwiftPM, tools 5.9, Swift 5 language mode, macOS 14+
Sources/I7zipCore/           platform-independent logic (Foundation only; Linux + macOS)
  Formats.swift              create formats, levels, volume sizes, openable-format table
  Listing.swift              `7zz l -slt` parser → ArchiveInfo + [ArchiveEntry]
  Progress.swift             `-bsp1` progress parser, progress stats, size/time formatting
  PathSafety.swift           entry-path and link checks, post-extraction tree check, unique names
  Arguments.swift            7zz argv builder, CreateOptions + validation
  SevenZip.swift             Process runner: stdin passwords, pipes, pause/cancel, error classification
  ArchiveTree.swift          flat listing → folder tree with synthesized folders and totals
  ArchiveService.swift       open / extract (staged) / test / create / add / drag-out
  SelfTest.swift             end-to-end checks used by `--selftest`, `swift test` and Linux
  TarWriter.swift            tiny ustar writer for hostile test fixtures
Sources/i7zip/               SwiftUI app (macOS only)
  main.swift                 `--selftest`, `--version`, else I7zipApp.main()
  I7zipApp.swift             scenes (main, About, Licenses), menus, app delegate (Dock / URL opens)
  AppModel.swift             all window state and actions (@MainActor ObservableObject)
  ContentView.swift          split view, sidebar, toolbar, path bar, table, status bar, empty/drop state
  Sheets.swift               Create Archive, Progress, Password, Info sheets
  AboutViews.swift           About and Licenses / Acknowledgements windows
  Support.swift              NSAlert prompts, Keychain, Quick Action list files, file icons
  SelfTestUI.swift           `--selftest-ui`
  Theme.swift                design tokens, badges, shake effect, toolbar buttons
Sources/i7zip-selftest/      CLI that runs SelfTest against any 7zz (used on Linux)
Tests/I7zipCoreTests/        XCTest: parsers, safety, argv, formats, tree, integration self-test
packaging/                   build-macos.sh, Info.plist, 7zz.lock, Quick Actions, icon set, Linux test script
```

The app is a plain SwiftPM executable; `packaging/build-macos.sh` assembles the
`.app` bundle around it. That avoids an `.xcodeproj` and builds with only the
Xcode Command Line Tools.

## Running 7zz

`SevenZip.run` starts the bundled `Contents/MacOS/7zz` with `Process`, with
`LC_ALL`/`LANG` set to a UTF-8 locale and `-sccUTF-8` on every command. stdout
and stderr are drained on background threads (no pipe deadlocks); stdout is
fed to the progress parser as it arrives. User-supplied paths always come after
`--`, so a file named `-rf` or `@list` is never read as a switch or list file,
and `-spd` turns off wildcard matching so `star*name?.txt` means exactly that
file.

| Operation | argv |
|---|---|
| List | `l -slt -sccUTF-8 -- ARCHIVE` |
| Test | `t -bsp1 -bso0 -bse2 -sccUTF-8 -- ARCHIVE` |
| Extract | `x -o<staging> -y -aou -spd -bsp1 -bso0 -bse2 -sccUTF-8 -- ARCHIVE [items…]` |
| Create | `a -t<7z\|zip\|tar\|gzip\|xz> [-mx=N] [-mhe=on\|off] [-mem=AES256] [-p] [-v<size>] [-snl] -xr!.i7zip-partial-<uuid> -spd -bsp1 -bso0 -bse2 -sccUTF-8 -- OUT ITEMS…` |
| Add | `a -snl -spd [-mhe=…] [-mem=AES256] [-p] -bsp1 -bso0 -bse2 -sccUTF-8 -- ARCHIVE ITEMS…` |

`-bsp1` sends the progress line to stdout, `-bso0` silences the normal log and
`-bse2` sends errors to stderr. 7zz redraws its progress line with backspaces
(` 13% + big.bin⌫⌫⌫…`); `ProgressParser` splits the stream on `\b`, `\r` and
`\n`, keeps the unterminated tail between reads, and parses `NN% [count] [op name]`.
Speed, remaining time and bytes are derived from the percentage and the known
total (listing sizes for extract/test, on-disk sizes for create); the ratio
during compression comes from the size of the partial archive on disk.

Exit codes: 0 OK, 1 warning (treated as success), 2 fatal error, 7 command
line, 8 memory, 255 stopped. `SevenZip.classify` maps output to
`passwordRequired`, `wrongPassword`, `cancelled` or `failed(message)`.

## Passwords never go in argv

Investigation with 7zz 26.06 (Linux and macOS builds share this code):

- `-pSECRET` would put the password in argv, visible to other local users via
  `ps`. Not used.
- `-p` **with no value** behaves differently per command:
  - for `a` (create/update) it makes 7zz **prompt** ("Enter password:") and read
    the password from **stdin**, even when stdin is a pipe and there is no
    terminal. i7zip writes the password (twice, in case a verify prompt is
    added) and closes stdin.
  - for `l`, `t` and `x` it means an **empty** password, so i7zip does not pass
    it.
- For `l`, `t` and `x` without any `-p`, 7zz prompts on stdin only when it
  needs a password. i7zip writes the password (if it has one) and closes
  stdin; with no password, stdin is closed immediately, the prompt fails fast
  ("Break signaled", exit 255) and i7zip shows the password sheet.

So **no password ever appears in argv or the environment**. Passwords are not
logged (the app has no logging of commands or output), are held only in memory
for the open archive, and go to the Keychain only if "Remember in Keychain" is
ticked (generic password, service `com.tommyjarvis.i7zip.archive`, account =
archive path). Passwords with line breaks are rejected. 7-Zip accepts only
ASCII passwords for zip (non-ASCII fails with E_INVALIDARG), so the Create
sheet says so up front; 7z takes any Unicode password.

Wrong password detection: 7zz prints "Wrong password" (data or headers) or
"Cannot open encrypted archive" — with a password given that is
`wrongPassword`, without one it is `passwordRequired`.

## Extraction safety

1. **Listing check** (`PathSafety.validate`) on the entries being extracted:
   absolute paths (`/x`, `C:\x`), any `..` component (with `/` or `\` as
   separators), empty paths, NUL; symlinks whose reported target (tar) resolves
   outside the archive root; hard links to unsafe paths. Any hit refuses the
   whole extraction with a list of the offending entries. Link targets are
   resolved through the archive's own links (`resolveChained`), so chains like
   `L1→.`, `L2→L1/..` are caught, as are entries written through such a chain.
   Duplicate names (also case-only differences) get a warning; 7zz runs with
   `-aou`, so a second copy is saved as `name_1` instead of overwriting. (7z and zip listings
   don't report link targets, so those are checked in step 3.)
2. **Staging**: 7zz extracts into `DEST/.i7zip-staging-<uuid>/` (same volume,
   so the final move is a rename). 7zz 26.06 also refuses "dangerous" links on
   its own (any link with `..`), leaving an empty placeholder and exit code 2;
   i7zip removes the placeholder and reports a warning instead of failing.
3. **Post-check** (`PathSafety.verifyTree`): walk the staging folder without
   following links; any symlink that resolves outside it — lexically, or by its
   real path via `realpath`, which follows chains — fails the extraction.
3b. **Quarantine** (`Quarantine.swift`): if the archive carries
   `com.apple.quarantine`, the same value is set (getxattr/setxattr,
   no-follow) on every file and folder about to leave staging, so Gatekeeper
   still checks apps and scripts from a downloaded archive. This covers extract,
   drag-out and double-click Open (both use `extractForDrag`) and the inner tar
   unpacked for `.tar.gz`-style archives. A failure on a file or folder stops
   the extraction. Before 7zz runs, a scratch file in the staging folder is
   tagged as a probe. If the volume can't hold xattrs (ENOTSUP/EOPNOTSUPP/EPERM:
   SMB shares, FAT, exFAT), the user is asked once: "This location can't keep
   macOS's downloaded-file safety tag. Extract anyway?" (Cancel is the default;
   Cancel writes nothing). "Extract Anyway" extracts without tags and logs one
   line. Any other errno fails closed. The same question is asked (once) if the
   volume refuses later despite the probe. i7zip deliberately does not set
   `LSFileQuarantineEnabled`: that would quarantine everything the app writes,
   including archives the user creates and output from local, unquarantined
   archives; Archive Utility doesn't use it either.
4. **Move** each top-level result (or each selected item, without its parent
   folders) into the destination. Several top-level items from "extract all"
   are wrapped in a folder named after the archive. Existing names prompt
   Keep Both (`name 2.ext`) / Replace (old item to the Trash) / Skip, with Apply
   to all; Cancel stops.
5. The staging folder is always removed (success, error, wrong password or
   cancel), so partial output never reaches the destination.

The self-test builds hostile tars (`../evil.txt`, `a/../../evil.txt`,
`/tmp/…`, a symlink to `../../outside`, a symlink to `/tmp` followed by a file
written "through" it) and checks that each is refused with nothing written.

## Create and cancel

Archives are written into `DEST/.i7zip-partial-<uuid>/` and moved into place
only when 7zz succeeds (all volumes for split archives). If the target name
exists the user picks Keep Both / Replace / Cancel first; 7zz never updates an
existing archive by accident. gz and xz accept exactly one regular file.
Symlinks are stored as links (`-snl`), never followed.

Cancel (`SevenZipJob.cancel`) resumes a paused process, sends SIGINT (7zz
stops and deletes its temp output), then SIGTERM after 2 s and SIGKILL after
4 s. The partial/staging folder is then removed. Pause/Resume are SIGSTOP /
SIGCONT (`Process.suspend()/resume()`).

## Compressed tars

When the listing is a single `.tar` inside gzip/xz/bzip2/zstd/…, the inner tar
is decompressed to a private temp folder and browsed and extracted as a tar
(7zz itself only shows the outer stream). The temp folder is removed when the
archive is closed or the app quits.

## Drag-out and open

Rows provide an `NSItemProvider` with a lazy file representation: when Finder
accepts the drop, the item is extracted (through the same validated staging
path) into a fresh temp folder and handed over. Double-click does the same and
opens the file with its default app.

## Dock, Finder and Quick Actions

`Info.plist` declares archive document types (UTIs plus an extension list,
rank Alternate) and a rank-None "files to compress" type, so archives and
other files can be dropped on the Dock icon. `AppDelegate.application(_:open:)`
routes everything to `AppModel.handleOpen`: archives open, other files start
Create Archive.

The Quick Actions are Automator services (generated by
`packaging/make-quick-actions.py`) with one Run Shell Script action:

```sh
list="$(/usr/bin/mktemp -t i7zip-qa)"
for f in "$@"; do printf '%s\0' "$f" >> "$list"; done
/usr/bin/open -b com.tommyjarvis.i7zip "i7zip://extract?list=$list"
```

The app accepts a list file only if it's named `i7zip-qa.*`, sits in the
user's temp folder, and is owned by the user; it reads the NUL-separated paths
and deletes the file.

## Tests

- `swift test` (Linux and macOS): parsers, progress, path safety, argv (no
  password in argv, user paths after `--`), validation, formats, tree; plus the
  full self-test when `I7ZIP_7ZZ` points at a 7zz.
- `i7zip --selftest` (inside the built app, bundled 7zz): 63 end-to-end checks.
- `i7zip --selftest-ui`: main window, About, Licenses, Create sheet, opening an
  archive, password sheet incl. wrong-password state.

## Known limits (0.1.0-alpha)

- arm64 only (7-Zip ships separate arm64 and x86_64 macOS builds; a universal
  app would need both plus a universal Swift build).
- Unsafe archives are refused as a whole (no "extract the safe parts").
- Add puts items at the archive root; no delete/rename inside archives.
- The Quick Actions and drag-out to Finder can only be verified on a Mac.
- No App Sandbox / notarization yet (ad-hoc signature by default).
- `I7ZIP_7ZZ` (swap the 7zz binary) is honoured only in debug builds and by the
  `i7zip-selftest` / `swift test` tools, never by the release app.
