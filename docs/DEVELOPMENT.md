# Developing FileOps

- [Requirements](#requirements)
- [Building from source](#building-from-source)
- [How the code is organised](#how-the-code-is-organised)
- [Tests](#tests)
- [Updating the bundled libraries](#updating-the-bundled-libraries)
- [Releasing a new version](#releasing-a-new-version)

## Requirements

- macOS 13 Ventura or later, Apple silicon
- The Xcode Command Line Tools with Swift 5.10 or later (full Xcode is not needed). With Swift 6.2
  or later (the macOS 26 SDK) the app also gets the Liquid Glass look on macOS 26; older toolchains
  build it with the standard translucent look.
- [Homebrew](https://brew.sh), for `pkgconf`
- About 1 GB of free disk space while building (temporary files are deleted afterwards)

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
scripts/build_vendor.sh   # builds the audio/video helper (downloads ~35 MB of source, a few minutes, once)
scripts/bundle.sh         # builds and signs build/FileOps.app
open build/FileOps.app
```

To keep it, drag `build/FileOps.app` into `/Applications`.

`build_vendor.sh` compiles a minimal, LGPL-only build of FFmpeg together with libvpx, LAME, Opus,
libogg, libvorbis and libwebp from their official release tarballs, with networking disabled. The
versions are listed in `scripts/vendor-packages.txt`. Sources and build files are deleted afterwards;
the built libraries (a few MB) stay in `vendor/out` so later rebuilds only compile what changed.
`bundle.sh` deletes Swift's compile cache (`.build`) when it finishes.

To check the result is sandboxed with no network entitlement:

```bash
codesign -d --entitlements - build/FileOps.app
codesign -d --entitlements - build/FileOps.app/Contents/Helpers/ffmpeg
```

## How the code is organised

```
Sources/FileOpsCore/        converters and tools, no UI (shared by the app and the test CLI)
  Core/                     Converter and FileTool protocols, Registry, JobContext, FFmpeg runner
  Images/ Media/ PDF/ Docs/ Sheets/ Slides/ Archive/ Metadata/
  Formats/                  own readers/writers: ZIP, OLE2, DOCX, PPTX, XLSX, XML
Sources/FileOpsApp/         menu bar app: drag watcher, wheel, tool windows and editors, settings
Sources/fileops-cli/        command-line front end used by the tests (never shipped)
Sources/UpdateCheckService/ XPC service: looks up the latest library versions (source builds only)
Sources/UpdaterService/     XPC service: runs a library upgrade in the background (source builds only)
Sources/CArchive/           declarations for the system libarchive
Resources/                  Info.plist and entitlements for the app, the helper and the services
scripts/                    build, bundle, update, release and test scripts
```

- A **converter** (`Converter`) says which output formats it offers for a file and produces them.
  A **tool** (`FileTool`) declares the files it accepts, its options (`ParamSpec`, which the app turns
  into a form) and, if needed, an editor. Both are listed in `Core/BuiltIns.swift`; the wheel asks
  the `Registry` what applies to the dragged files.
- Each run gets a `JobContext`, which picks free output names next to the input, reports progress
  and provides a temporary folder that is deleted afterwards.
- The app finds dragged files without Accessibility permission: it watches the system drag
  pasteboard while the mouse button is down and polls the modifier keys (`DragWatcher.swift`).

## Tests

The test scripts generate their own sample files and run every converter and tool through
`fileops-cli`, checking each output by opening it again:

```bash
scripts/test_all.sh      # every suite, plus a check that the app makes no network connections
scripts/test_images.sh   # or one suite at a time: images, media, pdf, docs, slides, archives
```

Outputs are deleted when everything passes and kept in `Tests/out/` when something fails.

## Updating the bundled libraries

*Homebrew installs are updated with `brew upgrade fileops` instead.*

In builds from source, **Check for Updates…** in the menu bar compares the libraries in the
audio/video helper with their latest releases and lists old → new. You can ignore them, pick some or
take them all. An upgrade downloads and builds the new versions in the background, tests them, swaps
them in and restarts FileOps; if anything fails, the current versions stay in place.

This uses two small XPC services that start only when that window is open: one reads the projects'
public release pages (sandboxed, network only, no access to your files), the other runs the build
(not sandboxed, because it has to run the compiler). The same can be done from the command line:

```bash
scripts/check_updates.sh
```

## Releasing a new version

The Homebrew formula lives in [Garvit-Agr/homebrew-tap](https://github.com/Garvit-Agr/homebrew-tap).
With both repositories cloned side by side:

1. Update `CFBundleShortVersionString` in `Resources/Info.plist`, commit, then tag and push:
   `git tag v0.2.0 && git push origin main v0.2.0`
2. Write the formula with every download pinned by checksum, straight into the tap repository:
   `scripts/make_formula.sh 0.2.0 ../homebrew-tap/Formula/fileops.rb`
3. Commit and push the tap repository. Users get the new version with `brew upgrade fileops`.
