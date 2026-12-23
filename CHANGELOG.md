# Changelog

## Unreleased

- Shrink to any size. Finder's three fixed entries (Email, WhatsApp, Discord) are now one, `Shrink to Size…`, which opens a box for the limit in MB. It starts on the last size you used, and `Again: Shrink Under … MB` repeats it in one click.

## 0.2.0 (2026-12-20)

### Safety
- `recast://convert` links from anything other than Recast's Finder extension or Finder open the convert dialog instead of converting straight away. The dialog preselects the format the link asked for.
- Originals are only moved to the Trash after a verified conversion. Audio or video whose length couldn't be checked is kept, and the notification and job row say so.
- The static ffmpeg download is checked against its published SHA-256 before it's installed.
- Quitting while conversions are running asks first, and running ffmpeg processes are stopped on quit.

### Fixes
- "Shrink Under 10 MB" for audio could produce an MP3 just over the limit. It now picks a bitrate the encoder won't round up.
- Folders with a dot in their name (`Shoot.v2`) get the "Convert Folder…" menu in Finder.
- The menu bar panel closes when you open Settings, the file picker or a Finder window from it, instead of floating on top.
- "Reveal in Finder" names the converted file it reveals, not the original.
- The convert dialog explains when the selected files are gone or can't be converted, instead of showing "0 files · Zero KB".
- Advanced options only show what applies: no location or hardware encoding options when converting to audio.
- The panel footer says how many conversions failed instead of "All done".
- Folders are scanned off the main thread, so a big folder doesn't freeze the menu bar.

### Interface
- App icon.
- The menu bar icon shows a warning badge after a failure until you open the panel, and VoiceOver reads "Recast" instead of "Syncing".
- Icon-only buttons have spoken labels; decorative images are hidden from VoiceOver.
- Opening Recast again from Finder or Spotlight shows Settings.
- Finder's Recast submenu has at most three groups.
- Buttons and menu items use title case; Settings points to the right place in System Settings.
- Notification permission is asked when the first batch finishes, not at launch.

### Build
- `build.sh` signs with your Apple Development certificate when there is one. Team-signed builds share the last-used choice between the app and the Finder extension through an App Group.
- `build.sh` only restarts Finder on the first install.
- Unit tests for the shared logic, and GitHub Actions CI that builds and tests on every push.

## 0.1.0 (2025-11-21)

First version: Finder right-click conversions for images, audio, video and PDF, shrink to fit, menu bar queue.
