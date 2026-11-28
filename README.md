# FileOps

A private, offline file converter for macOS. Drag a file, tap a key, and a small wheel appears
under the pointer: drop the file on a format and the converted copy is saved next to the original.

Everything happens on your Mac. FileOps runs in the macOS App Sandbox **without any network
permission**, so the system itself blocks it from connecting anywhere. Your files are never uploaded.

## What it does

**Convert**

| Kind | From | To |
|---|---|---|
| Images | JPG, PNG, HEIC, WebP, AVIF, TIFF, BMP, GIF, SVG, camera RAW (DNG, CR2/CR3, NEF, ARW, RAF, ORF, RW2 …) | JPG, PNG, HEIC, WebP, AVIF, TIFF, BMP, GIF, PDF |
| Video | MP4, MOV, MKV, WebM, AVI, WMV and more | MP4, MOV, MKV, WebM, AVI, WMV, GIF, MP3, M4A, WAV |
| Audio | MP3, M4A, WAV, FLAC, OGG, Opus, AIFF, WMA and more | each other |
| PDF | PDF | DOCX, PPTX, XLSX, JPG, PNG, EPUB, TXT, Markdown, HTML, SVG, PDF/A |
| Documents | DOCX, DOC, ODT, RTF, RTFD, HTML, Markdown, TXT, EPUB, Pages (read only), text clippings | DOCX, PDF, Markdown, TXT, HTML, EPUB, RTF, ODT |
| Slides | PPTX, PPT | PDF, PNG, JPG |
| Spreadsheets | XLSX, XLS, ODS, CSV, TSV | XLSX, ODS, CSV, TSV, PDF, HTML |
| Subtitles | SRT, VTT | SRT, VTT, TXT |
| Archives | ZIP, TAR, TAR.GZ, GZIP, RAR, 7Z (extract) | Extract, ZIP, TAR, TAR.GZ |

**Tools**

- Images: compress (to a size or a percentage), resize, crop, adjust, annotate, redact, read QR codes,
  combine into a PDF or a collage.
- Audio and video: compress, trim, split, join, change speed, crop, take snapshots, redact areas,
  mute, normalise loudness, bleep ranges, mono/stereo.
- PDF: compress, merge, split, reorder or delete pages, redact (the text under a box is really removed).
- Metadata: view, edit or strip it from images, audio, video, PDF and Office files.
- Make an archive from any files or folders.

**Actions:** AirDrop, a floating shelf to park files on, copy, move, copy path, open in Terminal.

Some conversions are best-effort: PDF → DOCX/XLSX reconstructs the layout heuristically, slides
render a common subset of PowerPoint drawing features, and Pages documents can be read but not written.

## How to use it

FileOps lives in the menu bar.

- **Drag a file** (from Finder, the Desktop, anywhere) and, while still dragging, tap:
  - **⇧ Shift** for the Convert wheel,
  - **⌘ Command** for the Tools wheel,
  - **⇧⌘ Shift-Command** for the Actions wheel.

  Drop the file on a segment. Several files at once work too. The keys can be changed in Settings.
- **From the keyboard:** select files in Finder and press **⌃⌥Space**. Use the arrow keys, Return to
  choose, Tab to switch wheels and Esc to cancel.
- **Right-click** files in Finder → Services → **Open in FileOps Wheel**, or use **Convert or Edit
  Files…** in the menu bar.

The first time you save into a folder, FileOps asks once for permission to write there (choosing a
parent folder, such as your home folder, covers everything inside it).

No Accessibility or Input Monitoring permission is needed. The only prompt you may see is macOS asking
whether FileOps may read Finder's selection, for the ⌃⌥Space shortcut.

## Install with Homebrew

```bash
brew install Garvit-Agr/tap/fileops
```

Homebrew downloads the source code, builds FileOps on your Mac (about 5 minutes the first time; the
Xcode Command Line Tools are needed) and keeps it updated with `brew upgrade fileops`. Then start it:

```bash
fileops
```

To also find it in Spotlight and `/Applications`:

```bash
ln -sfn "$(brew --prefix)/opt/fileops/FileOps.app" /Applications/FileOps.app
```

Builds installed this way leave out Check for Updates' updater: Homebrew does that job, so the
installed app has no network part at all.

Don't have Homebrew? See step 2 under [Building from source](#building-from-source), or build it
yourself with the steps there.

## Requirements

- macOS 13 Ventura or later, Apple silicon
- To build:
  - the Xcode Command Line Tools with Swift 5.10 or later (`xcode-select --install`; full Xcode is not
    needed). With Swift 6.2 or later (the macOS 26 SDK) the app also gets the Liquid Glass look on
    macOS 26; older toolchains build it with the standard translucent look.
  - [Homebrew](https://brew.sh), for `pkgconf` (installation steps below)
  - about 1 GB of free disk space while building (temporary files are deleted afterwards)

## Building from source

**1. Install the Command Line Tools** (skip if `xcode-select -p` already prints a path):

```bash
xcode-select --install
```

**2. Make sure Homebrew is installed.** Check with:

```bash
brew --version
```

If that says `command not found`, install Homebrew (the official command from [brew.sh](https://brew.sh)):

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

Then add it to your shell as the installer tells you at the end. On Apple silicon that is:

```bash
echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile
```
```bash
eval "$(/opt/homebrew/bin/brew shellenv)"
```

**3. Get the code and build:**

```bash
git clone https://github.com/Garvit-Agr/fileops.git
cd fileops
brew install pkgconf
scripts/build_vendor.sh   # builds the audio/video helper (downloads ~35 MB of source, ~5 minutes, once)
scripts/bundle.sh         # builds and signs build/FileOps.app
open build/FileOps.app
```

To keep it, drag `build/FileOps.app` into `/Applications`.

`build_vendor.sh` compiles a minimal, LGPL-only build of FFmpeg together with libvpx, LAME, Opus,
libogg, libvorbis and libwebp from their official release tarballs, with networking disabled. The
versions are listed in `scripts/vendor-packages.txt`. Temporary build files are deleted afterwards.

## Updating the bundled libraries

Installed with Homebrew? Just run `brew upgrade fileops`. For builds from source,
**Check for Updates…** in the menu bar compares the libraries in the audio/video helper with their
latest releases and lists old → new. You can ignore them, pick some or take them all. An upgrade
downloads and builds the new versions in the background, tests them, swaps them in and restarts
FileOps; if anything fails, the current versions stay in place.

This works when FileOps was built from a clone of this repository, because the new versions are
compiled in that folder. The same can be done from the command line:

```bash
scripts/check_updates.sh
```

## Uninstalling

Quit FileOps (menu bar icon → Quit), then:

```bash
brew uninstall fileops
```
```bash
rm -f /Applications/FileOps.app
```

(the second line only if you made the `/Applications` link). Built from source instead? Delete
`FileOps.app` and the cloned folder. Settings live in `~/Library/Containers/local.fileops.FileOps`;
move that folder to the Trash in Finder to remove them too.

## Privacy

- The app and its FFmpeg helper are sandboxed with no `network` entitlement; FFmpeg is also built
  with `--disable-network`.
- No analytics, telemetry, accounts or crash reporting.
- In builds from source, only **Check for Updates…** goes online, through two small helper services that start only when you
  open that window: one reads the projects' public release pages (sandboxed, no access to your
  files), the other runs the upgrade build. Nothing about you or your files is sent.

You can verify the entitlements yourself:

```bash
codesign -d --entitlements - build/FileOps.app
codesign -d --entitlements - build/FileOps.app/Contents/Helpers/ffmpeg
```

## Tests

The test scripts generate their own sample files and run every converter and tool through a
command-line build (`fileops-cli`):

```bash
scripts/test_all.sh      # every suite plus a check that the app makes no network connections
scripts/test_images.sh   # or one suite at a time: images, media, pdf, docs, slides, archives
```

## Project layout

```
Sources/FileOpsCore/        converters and tools (no UI)
Sources/FileOpsApp/         menu bar app, wheel, editors, settings
Sources/UpdateCheckService/ looks up the latest library versions
Sources/UpdaterService/     runs an upgrade in the background
Sources/fileops-cli/        command-line front end used by the tests
Resources/                  Info.plist and entitlements
scripts/                    build, bundle, update, release and test scripts
```

## Releasing a new version (maintainer)

1. Update `CFBundleShortVersionString` in `Resources/Info.plist`, commit, then tag and push:
   `git tag v0.2.0 && git push origin main v0.2.0`
2. Write the formula with every download pinned by checksum, straight into the tap repository:
   `scripts/make_formula.sh 0.2.0 ../homebrew-tap/Formula/fileops.rb`
3. Commit and push the tap repository. Users get the new version with `brew upgrade fileops`.

## Licence

FileOps is released under the [MIT License](LICENSE), © 2026 Garvit Agrawal. You may use, change and
share it freely, as long as the copyright notice with the author's name and the licence text are kept
in every copy and in substantial parts of it.

The audio/video helper bundled in the built app is made from third-party projects under their own
licences: FFmpeg and LAME (LGPL 2.1), libvpx, Opus, libogg, libvorbis and libwebp (BSD-style). Their
licence texts are copied into `FileOps.app/Contents/Resources/Licenses/` when the app is built.
