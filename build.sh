#!/usr/bin/env bash
# Builds Recast, installs it to ~/Applications, enables the Finder extension and launches it.
#
#   ./build.sh                      signs with your Apple Development certificate if you have one,
#                                   otherwise ad-hoc (runs on this Mac only)
#   TEAM_ID=ABCDE12345 ./build.sh   signs with that team
#   ADHOC=1 ./build.sh              forces ad-hoc signing
#
# A team-signed build keeps the same identity across rebuilds, so macOS stops re-asking for folder
# access, and the app and Finder extension share settings through an App Group.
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

# Find an Apple Development certificate (Xcode → Settings → Accounts creates one for free).
if [[ -z "${TEAM_ID:-}" && "${ADHOC:-0}" != "1" ]]; then
  CERT_NAME=$(security find-identity -p codesigning -v 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)
  if [[ -n "$CERT_NAME" ]]; then
    TEAM_ID=$(security find-certificate -c "$CERT_NAME" -p 2>/dev/null \
      | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p')
  fi
fi

if [[ -n "${TEAM_ID:-}" && "${ADHOC:-0}" != "1" ]]; then
  SIGN_ARGS=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$TEAM_ID"
             RECAST_ENTITLEMENTS_SUFFIX=-team RECAST_APP_GROUP="$TEAM_ID.dev.suryatej.recast")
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

FIRST_INSTALL=1
pluginkit -m -i "$EXT_ID" 2>/dev/null | grep -q . && FIRST_INSTALL=0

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

# The running extension still has the old build loaded. Stopping it is enough: Finder starts the new
# one the next time it needs the menu. Finder itself only needs a restart on the very first install.
pkill -x RecastFinder 2>/dev/null || true
if [[ "$FIRST_INSTALL" == "1" ]]; then
  say "Relaunching Finder so the menu shows up"
  killall Finder 2>/dev/null || true
fi

open "$DEST_DIR/$APP_NAME.app"

if pluginkit -m -i "$EXT_ID" 2>/dev/null | grep -Eq "^[[:space:]]*\+"; then
  say "Done. Right-click any file in Finder → Recast."
else
  say "Built and launched. If the Recast menu is missing, enable it in"
  echo "    System Settings → General → Login Items & Extensions → Extensions → Recast"
  echo "    (or use Quick Actions → Convert with Recast, which always works)."
  echo "    Still missing? Rebuild signed: TEAM_ID=<your team id> ./build.sh"
fi

if [[ "${RUN_TESTS:-0}" == "1" ]]; then
  say "Running unit tests"
  xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -derivedDataPath build \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= test >build/test.log 2>&1 \
    || die "Tests failed. Full log: build/test.log"
  grep -E "Executed [0-9]+ tests" build/test.log | tail -1
fi
