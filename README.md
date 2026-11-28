# FileOps

A private, offline file converter for macOS. Drag a file, tap a key, and a wheel of choices appears
under the pointer: drop the file on a format, a tool or an action, and the result is saved next to
the original.

Everything happens on your Mac. FileOps runs in the macOS App Sandbox **without any network
permission**, so the system itself stops it from connecting anywhere. Your files are never uploaded.

<p align="center">
  <img src="docs/wheel.gif" width="400" alt="The FileOps wheel: the Convert wheel for a photo offers PNG, HEIC, WebP, AVIF, TIFF, BMP, GIF and PDF; the Tools wheel offers Compress, Resize, Crop, Adjust, Annotate, Redact and Read QR; the Actions wheel offers AirDrop, Float, Copy, Move and Copy Path">
  <br><sub>The Convert, Tools and Actions wheels for a photo</sub>
</p>

- [Install](#install)
- [How it works](#how-it-works)
- [What it can do](#what-it-can-do)
- [Settings](#settings)
- [Privacy: how FileOps stays offline](#privacy-how-fileops-stays-offline)
- [Limitations](#limitations)
- [Troubleshooting](#troubleshooting)
- [Uninstalling](#uninstalling)
- [Building from source and contributing](#building-from-source-and-contributing)

## Install

Requires an Apple-silicon Mac with macOS 13 Ventura or later.

```bash
brew install Garvit-Agr/tap/fileops
```

Homebrew downloads the source code and builds FileOps on your Mac (about 5 minutes the first time;
the Xcode Command Line Tools are needed). Then start it:

```bash
fileops
```

To also find it in Spotlight and `/Applications`:

```bash
ln -sfn "$(brew --prefix)/opt/fileops/FileOps.app" /Applications/FileOps.app
```

Update it later with `brew upgrade fileops`.

**No Homebrew?** Check with `brew --version`. If it says `command not found`, install it with the
official command from [brew.sh](https://brew.sh), then follow the two lines it prints at the end to
add `brew` to your shell:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

You can also build FileOps yourself: see [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## How it works

FileOps lives in the menu bar (the hexagon icon). There's no window to open: you use it from Finder.

### 1. Open a wheel

**Start dragging one or more files** (from Finder, the Desktop, a Dock stack, anywhere) and, while
the mouse button is still down, **tap a key**:

| Tap | Wheel | Shows |
|---|---|---|
| **⇧ Shift** | Convert | the formats these files can be turned into |
| **⌘ Command** | Tools | edits such as compress, trim, crop, merge, redact |
| **⇧⌘ Shift-Command** | Actions | AirDrop, shelf, copy, move, copy path, Terminal |

The wheel opens under the pointer and only offers what fits the files you're dragging: a photo gets
image formats, a PDF gets PDF tools, a mix of files gets what they have in common. Tapping another
key while the wheel is open switches to that wheel. The keys can be changed in Settings.

Finder uses ⌥ and ⌘ during a drag to choose copy or move. If you were already holding one of them
when the drag started, FileOps waits until you let go before it listens for its own keys.

### 2. Drop on a choice

Move over a segment and let go of the files. **Dropping in the centre or outside the wheel cancels.**
When there are more than eight choices, the last segment says **More**: rest on it for half a second
to see the next page.

### 3. Get the result

- **Conversions** start straight away. A small progress panel appears at the top right with a cancel
  button, and the result is revealed in Finder when it's done (this can be turned off).
- **Results are saved next to the original, which is never changed.** A converted copy keeps the
  name (`photo.jpg` → `photo.heic`); tools add what they did (`clip-trimmed.mov`,
  `report-compressed.pdf`, `photo-clean.jpg`). If a name is taken, FileOps uses `photo 2.heic`
  rather than overwriting. Outputs with many files, such as one image per PDF page, go into a new
  folder (`report pages`).
- **Tools that need choices** open a small window first:
  - **Crop or redact** an image or video: drag a box over the picture.
  - **Annotate:** draw boxes, ovals, arrows, freehand lines and text. **Adjust:** exposure,
    contrast, saturation, warmth and sharpness, with a live preview.
  - **Trim, split or bleep** audio and video: set the times on a timeline.
  - **Organize Pages** (PDF): a grid of the pages to reorder or delete.
  - **Metadata:** a table of every tag, to view, edit or clear.
  - Others ask a few options, such as the target size for Compress.
- **Several files at once** work everywhere: each is converted, and tools like Merge PDFs, Join
  clips, Collage and Archive combine them into one result.

### Other ways to open the wheel

- **Keyboard:** select files in Finder and press **⌃⌥Space**. The arrow keys move, Return chooses,
  Tab switches between the three wheels and Esc cancels.
- **Finder's right-click menu:** Services → **Open in FileOps Wheel**.
- **Open With → FileOps**, or **Convert or Edit Files…** in the menu bar to pick files.

### The shelf

The **Float** action (or **Show Shelf** in the menu bar) parks files in a small floating window that
stays on top. Drag them out again whenever you need them, into another app, a mail or a folder.

### The first time

The first time FileOps saves into a folder, it asks once for permission to write there. That's the
macOS sandbox at work: choosing a parent folder, such as your home folder, covers everything inside
it. Allowed folders are listed, and can be removed, in Settings → Folders.

No Accessibility, Input Monitoring or Full Disk Access permission is needed. The only other prompt
you may see is macOS asking whether FileOps may read Finder's selection, for the ⌃⌥Space shortcut.

## What it can do

### Convert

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
| Archives | ZIP, TAR, TAR.GZ, GZIP, RAR, 7Z | Extract, ZIP, TAR, TAR.GZ |

### Tools

| For | Tools |
|---|---|
| Images | Compress (to a target size or a percentage), Resize, Crop, Adjust, Annotate, Redact, Read QR, Make PDF (several images into one PDF), Collage |
| Audio and video | Compress, Trim, Split, Join, Speed, Crop Video, Snapshot, Redact Video, Remove Audio, Normalize (loudness), Bleep, Channels (mono/stereo) |
| PDF | Compress PDF, Merge PDFs, Split PDF, Organize Pages, Redact PDF (the text under a box is really removed, not just covered) |
| Metadata | Metadata Report, Edit Metadata, Remove Metadata, for images, audio, video, PDF and Office files |
| Anything | Compress to Archive (ZIP, TAR.GZ, TAR, GZIP) |

### Actions

AirDrop, Float (the shelf), Copy, Move to…, Copy Path, and open the folder in Terminal (or another
terminal app chosen in Settings).

## Settings

Open **Settings…** from the menu bar icon.

- **General:** which keys open each wheel (or turn a wheel off), the ⌃⌥Space shortcut, sounds,
  revealing results in Finder, hiding the menu bar icon, a solid instead of translucent look, and
  opening at login.
- **Output:** JPEG/HEIC/WebP quality, the resolution of images made from PDF pages, and the terminal
  app used by the Terminal action.
- **Folders:** the folders FileOps may save into.
- **About:** the version and the licences of the bundled libraries.

If you hide the menu bar icon, open FileOps again (from Spotlight, or `fileops` in Terminal) to get
back to Settings.

## Privacy: how FileOps stays offline

- **The app is sandboxed with no network entitlement.** macOS refuses every connection it tries to
  make, at the system level. You can check this yourself:
  `codesign -d --entitlements - "$(brew --prefix)/opt/fileops/FileOps.app"`
- **Audio and video are handled by a bundled FFmpeg helper** that runs inside the same sandbox and
  is built with networking compiled out (`--disable-network`), with only the formats FileOps needs.
- Everything else uses macOS's own frameworks (ImageIO, PDFKit, AVFoundation, Core Image, Vision
  for QR codes, libarchive), all of which work offline.
- No analytics, telemetry, accounts, crash reporting or update pings. Homebrew installs have no
  network code at all.
- Builds from source include an optional **Check for Updates…** for the bundled libraries; it is the
  only part that goes online, and only when you open it. See
  [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md#updating-the-bundled-libraries).

## Limitations

- PDF → DOCX, PPTX and XLSX rebuild the layout by estimation: text and images come across, complex
  layouts may not match exactly.
- Slides are drawn by FileOps itself and support a common subset of PowerPoint features (shapes,
  text, pictures, tables, groups); unusual effects may look simpler.
- Pages documents can be read but not written (FileOps saves DOCX, which Pages opens).
- PDF/A output follows the PDF/A-2b rules but hasn't been checked by an independent validator.
- Apple silicon only.

## Troubleshooting

- **Nothing happens when I tap Shift.** The wheel opens only *while files are being dragged*, so keep
  the mouse button down. Also check the icon is in the menu bar (run `fileops`) and the keys in
  Settings → General.
- **"No permission to save in …".** Allow that folder (or a parent) in Settings → Folders.
- **⌃⌥Space beeps.** Nothing is selected in Finder, or FileOps isn't allowed to read Finder's
  selection: System Settings → Privacy & Security → Automation → FileOps → Finder.
- **A format I expected isn't on the wheel.** The wheel only shows what works for every file being
  dragged; try one file at a time.

## Uninstalling

Quit FileOps (menu bar icon → Quit FileOps), then:

```bash
brew uninstall fileops
```

If you made the `/Applications` link, also run `rm -f /Applications/FileOps.app`. Your settings
live in `~/Library/Containers/local.fileops.FileOps`; move that folder to the Trash in Finder to
remove them too. Files you converted are never touched.

## Building from source and contributing

[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) covers building FileOps yourself, running the tests, how
the code is organised, updating the bundled libraries and releasing a new version.

## Licence

FileOps is released under the [MIT License](LICENSE), © 2026 Garvit Agrawal. You may use, change and
share it freely, as long as the copyright notice with the author's name and the licence text are kept
in every copy and in substantial parts of it.

The audio/video helper bundled in the built app is made from third-party projects under their own
licences: FFmpeg and LAME (LGPL 2.1), libvpx, Opus, libogg, libvorbis and libwebp (BSD-style). Their
licence texts are included in the app (Settings → About → Third-party licences).
