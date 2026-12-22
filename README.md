# Recast

Right-click any file in Finder, pick a format, done. Everything runs on your Mac: no uploads, no accounts, no "your file is #47 in the queue".

```
Interview.opus  →  right-click  →  Recast ▸  →  MP3
```

## What it does

- **One menu, not five.** Recast puts a `Recast ▸` item straight into Finder's right-click menu. It only lists formats that make sense for what you selected, with your last choice for that file type at the top (`Again: MP3`).
- **Batches.** Select 40 HEICs and they all convert at once. A mixed selection gets only the formats every file can reach (video + audio → MP3/M4A/WAV). Several images can also be **combined into one PDF**.
- **Folders.** Right-click a folder → `Convert folder…` to convert everything inside it.
- **Shrink to fit.** Pick `Shrink to Size…`, type a limit in MB, done. Recast remembers the last size. Video bitrate is worked out from the duration and retried smaller if it overshoots. Images get the highest JPEG quality that fits.
- **Fast video.** Uses VideoToolbox, Apple's hardware encoder, and falls back to software if that fails.
- **Safe "move original to Trash".** The original is only trashed after the output is checked: the file isn't empty, audio/video duration matches, and images and PDFs actually open.
- **Location stripped by default.** GPS data is removed from photos, and QuickTime location tags from videos (you can turn this off).
- **Menu bar progress.** Per-file progress bars with cancel, plus a notification with a **Reveal** button when a batch finishes.

## Formats

| From | To |
|---|---|
| Video (MP4, MOV, MKV, WebM, AVI, …) | MP4 (H.264), MP4 (HEVC), MOV (ProRes), WebM, GIF, MP3, M4A, WAV |
| Audio (MP3, M4A, WAV, FLAC, Opus, OGG, …) | MP3, M4A, WAV, FLAC, AIFF, Opus |
| Image (HEIC, JPG, PNG, WebP, AVIF, TIFF, RAW, …) | JPG, PNG, HEIC, WebP, AVIF, TIFF, PDF, one combined PDF |
| PDF | PNG or JPG per page |

## Install

Needs macOS 14+, Xcode, and Homebrew (only used to install XcodeGen).

```bash
git clone https://github.com/lsuryatej/recast && cd recast
./build.sh
```

`build.sh` generates the Xcode project, builds it, copies `Recast.app` to `~/Applications`, enables the Finder extension and launches the app. If you have an Apple Development certificate (Xcode → Settings → Accounts, free with any Apple ID) it signs with it, so macOS keeps folder permissions across rebuilds and the Finder menu remembers your last choice. Without one it signs ad-hoc. `ADHOC=1` forces ad-hoc, `TEAM_ID=…` picks a team, `RUN_TESTS=1` also runs the unit tests.

### ffmpeg

Audio, video, WebP and AVIF need ffmpeg. Images (JPG/PNG/HEIC/TIFF) and PDFs don't.

Recast looks for ffmpeg in Homebrew's folders. If it's missing, click **Install ffmpeg** in the menu bar. That runs `brew install ffmpeg` if you have Homebrew, and otherwise downloads a static build from [ffmpeg.martin-riedl.de](https://ffmpeg.martin-riedl.de) into `~/Library/Application Support/Recast/bin`, checked against the SHA-256 the site publishes next to each build. ffmpeg isn't bundled in this repo.

### If the right-click menu doesn't show up

1. System Settings → General → Login Items & Extensions → Extensions → turn on **Recast**.
2. **Quick Actions → Convert with Recast** always works, even without the extension.
3. Some macOS versions won't load ad-hoc signed Finder extensions. Add your Apple ID in Xcode → Settings → Accounts, then run `./build.sh` again: it picks up the certificate by itself.

The first time Recast writes into Desktop, Documents or Downloads, macOS asks for permission. Ad-hoc builds may ask again after each rebuild.

### Safety

A `recast://convert` link only converts straight away when it comes from Recast's Finder extension or Finder. From anywhere else (a web page, another app, Terminal) Recast opens the convert dialog so you confirm first. Originals only go to the Trash after the output has been checked, and audio or video is kept if its length couldn't be verified.

## How it's built

```
App/                    Recast.app (menu bar app, does all the converting)
  Engines/              ffmpeg runner + installer, AV / image / PDF engines, verify-then-trash pipeline
  UI/                   menu bar panel, convert dialog, settings
FinderExtension/        sandboxed Finder Sync extension: builds the menu, hands off via recast:// URLs
Shared/                 format rules, URL handoff, naming and checksum helpers, compiled into both targets
Tests/                  unit tests for Shared (run with RUN_TESTS=1 ./build.sh, or in CI)
scripts/make-icon.swift draws the app icon into App/Assets.xcassets
project.yml             XcodeGen spec (the .xcodeproj is generated, not committed)
```

The Finder extension is sandboxed and can't run ffmpeg, so it opens `recast://convert?choice=fmt:mp3&f=/path/a.opus` and the app does the work.

### Adding a format

1. Add a case to `TargetFormat` in `Shared/Formats.swift` (name, extension, output kind) and list it in `targets(for:)`.
2. Add its ffmpeg arguments in `AVConverter.arguments` or its ImageIO type in `ImageConverter`.

## License

MIT
