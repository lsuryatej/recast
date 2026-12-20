#!/usr/bin/env bash
# Builds Recast, installs it to ~/Applications, enables the Finder extension and launches it.
#
#   ./build.sh                 ad-hoc signed (runs on this Mac only)
#   TEAM_ID=ABCDE12345 ./build.sh   signed with your Apple ID team (free Personal Team works)
#
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Recast"
EXT_ID="dev.suryatej.recast.finder"
DEST_DIR="$HOME/Applications"

say() { printf "\033[1;34m==>\033[0m %s\n" "$*"; }
die() { printf "\033[1;31mError:\033[0m %s\n" "$*" >&2; exit 1; }

command -v xcodebuild >/dev/null || die "Xcode isn't installed. Get it from the App Store."
xcodebuild -version >/dev/null 2>&1 || die "Point the command line tools at Xcode: sudo xcode-select -s /Applications/Xcode.app"

if ! command -v xcodegen >/dev/null; then
  command -v brew >/dev/null || die "XcodeGen is missing and Homebrew isn't installed. Install one of them first."
  say "Installing XcodeGen"
  brew install xcodegen
fi

say "Generating Xcode project"
xcodegen generate --quiet

if [[ -n "${TEAM_ID:-}" ]]; then
  SIGN_ARGS=(CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_IDENTITY="Apple Development" -allowProvisioningUpdates)
  say "Signing with team $TEAM_ID"
else
  SIGN_ARGS=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
  say "Signing ad-hoc (local only)"
fi

say "Building"
LOG="build/xcodebuild.log"
mkdir -p build
if ! xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Release \
      -derivedDataPath build "${SIGN_ARGS[@]}" build >"$LOG" 2>&1; then
  grep -E "error:|warning: .*(isolated|Sendable)" "$LOG" | sort -u | head -40 || true
  die "Build failed. Full log: $LOG"
fi

APP_PATH="build/Build/Products/Release/$APP_NAME.app"
[[ -d "$APP_PATH" ]] || die "Build succeeded but $APP_PATH is missing."

say "Installing to $DEST_DIR"
mkdir -p "$DEST_DIR"
pkill -x "$APP_NAME" 2>/dev/null || true
rm -rf "$DEST_DIR/$APP_NAME.app"
cp -R "$APP_PATH" "$DEST_DIR/"

say "Registering app, Quick Action and Finder extension"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
"$LSREGISTER" -f "$DEST_DIR/$APP_NAME.app" || true
pluginkit -a "$DEST_DIR/$APP_NAME.app/Contents/PlugIns/RecastFinder.appex" || true
pluginkit -e use -i "$EXT_ID" || true
/System/Library/CoreServices/pbs -update 2>/dev/null || true

say "Relaunching Finder so the menu shows up"
killall Finder 2>/dev/null || true

open "$DEST_DIR/$APP_NAME.app"

if pluginkit -m -i "$EXT_ID" 2>/dev/null | grep -Eq "^[[:space:]]*\+"; then
  say "Done. Right-click any file in Finder → Recast."
else
  say "Built and launched. If the Recast menu is missing, enable it in"
  echo "    System Settings → General → Login Items & Extensions → Extensions → Recast"
  echo "    (or use Quick Actions → Convert with Recast, which always works)."
  echo "    Still missing? Rebuild signed: TEAM_ID=<your team id> ./build.sh"
fi
