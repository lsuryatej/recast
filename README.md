# Recast

Right-click any file in Finder, pick a format, done. Everything runs on your Mac: no uploads, no accounts, no "your file is #47 in the queue".

```
Interview.opus  →  right-click  →  Recast ▸  →  MP3
```

## What it does

- **One menu, not five.** Recast puts a `Recast ▸` item straight into Finder's right-click menu. It only lists formats that make sense for what you selected, with your last choice for that file type at the top (`Again: MP3`).
- **Batches.** Select 40 HEICs and they all convert at once. A mixed selection gets only the formats every file can reach (video + audio → MP3/M4A/WAV). Several images can also be **combined into one PDF**.
- **Folders.** Right-click a folder → `Convert folder…` to convert everything inside it.
- **Shrink to fit.** Under 25 MB (email), 16 MB (WhatsApp) or 10 MB (Discord). Video bitrate is worked out from the duration and retried smaller if it overshoots. Images get the highest JPEG quality that fits.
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

`build.sh` generates the Xcode project, builds it, copies `Recast.app` to `~/Applications`, enables the Finder extension and launches the app.

### ffmpeg

Audio, video, WebP and AVIF need ffmpeg. Images (JPG/PNG/HEIC/TIFF) and PDFs don't.

Recast looks for ffmpeg in Homebrew's folders. If it's missing, click **Install ffmpeg** in the menu bar. That runs `brew install ffmpeg` if you have Homebrew, and otherwise downloads a static build from [ffmpeg.martin-riedl.de](https://ffmpeg.martin-riedl.de) into `~/Library/Application Support/Recast/bin`. ffmpeg isn't bundled in this repo.

### If the right-click menu doesn't show up

1. System Settings → General → Login Items & Extensions → Extensions → turn on **Recast**.
2. **Quick Actions → Convert with Recast** always works, even without the extension.
3. Some macOS versions won't load ad-hoc signed Finder extensions. Sign with your free Apple ID team:
   ```bash
   TEAM_ID=ABCDE12345 ./build.sh   # Xcode → Settings → Accounts shows your team ID
   ```

The first time Recast writes into Desktop, Documents or Downloads, macOS asks for permission. Ad-hoc builds may ask again after each rebuild.

## How it's built

```
App/                    Recast.app (menu bar app, does all the converting)
  Engines/              ffmpeg runner + installer, AV / image / PDF engines, verify-then-trash pipeline
  UI/                   menu bar panel, convert dialog, settings
FinderExtension/        sandboxed Finder Sync extension: builds the menu, hands off via recast:// URLs
Shared/                 format rules and the URL handoff, compiled into both targets
project.yml             XcodeGen spec (the .xcodeproj is generated, not committed)
```

The Finder extension is sandboxed and can't run ffmpeg, so it opens `recast://convert?choice=fmt:mp3&f=/path/a.opus` and the app does the work.

### Adding a format

1. Add a case to `TargetFormat` in `Shared/Formats.swift` (name, extension, output kind) and list it in `targets(for:)`.
2. Add its ffmpeg arguments in `AVConverter.arguments` or its ImageIO type in `ImageConverter`.

## License

MIT
