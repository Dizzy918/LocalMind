#!/usr/bin/env bash
# Takes the README / landing-page screenshots from an invented sample
# workspace, never from your own data.
#
#     scripts/screenshots.sh            # writes docs/images/*.png
#     SHOTS="code-dark" REUSE=1 WORK=/path scripts/screenshots.sh
#                                       # redo some shots from an earlier run
#
# How it stays away from your data:
#   - The sample workspace is written into a throwaway home folder by
#     ScreenshotSeedTests, through the app's own stores.
#   - The app is built under its own bundle ID (RS.LocalMindScreenshots), so
#     its preferences live apart from LocalMind's, and launched with
#     CFFIXED_USER_HOME pointing at that folder, so it reads and writes the
#     sample data instead of ~/Library/Application Support/LocalMind.
#   - Only the app's window is captured (screencapture -l), never the screen.
#
# Needs Screen Recording permission for the terminal that runs it.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/docs/images"
WORK="${WORK:-$(mktemp -d -t localmind-screenshots)}"
FAKE_HOME="$WORK/home"
BUNDLE="RS.LocalMindScreenshots"
WIDTH=1440
HEIGHT=900

mkdir -p "$OUT" "$FAKE_HOME"
APP_PID=""
cleanup() {
  [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
  defaults delete "$BUNDLE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

if [ -z "${REUSE:-}" ]; then
echo "› Seeding the sample workspace into $FAKE_HOME"
TEST_RUNNER_SCREENSHOT_SEED_DIR="$FAKE_HOME" xcodebuild \
  -project "$ROOT/LocalMind.xcodeproj" -scheme LocalMind -destination 'platform=macOS' \
  -derivedDataPath "$WORK/dd-test" \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  -only-testing:LocalMindTests/ScreenshotSeedTests test >"$WORK/seed.log" 2>&1 \
  || { echo "Seeding failed; see $WORK/seed.log"; exit 1; }
[ -f "$FAKE_HOME/seed.json" ] || { echo "Seeding wrote no seed.json; see $WORK/seed.log"; exit 1; }

echo "› Building LocalMind as $BUNDLE"
xcodebuild -project "$ROOT/LocalMind.xcodeproj" -scheme LocalMind -configuration Release \
  -destination 'platform=macOS' -derivedDataPath "$WORK/dd-app" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE" CODE_SIGN_ENTITLEMENTS="" ENABLE_HARDENED_RUNTIME=NO \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO build >"$WORK/build.log" 2>&1 \
  || { echo "Build failed; see $WORK/build.log"; exit 1; }
# Ad-hoc sign the whole bundle, Sparkle included: a framework signed by
# another team won't load into an ad-hoc-signed app.
codesign --force --deep --sign - "$WORK/dd-app/Build/Products/Release/LocalMind.app" >/dev/null 2>&1
fi
APP="$WORK/dd-app/Build/Products/Release/LocalMind.app"

seed() { /usr/bin/python3 -c "import json,sys; print(json.load(open('$FAKE_HOME/seed.json'))[sys.argv[1]])" "$1"; }
PROFILE="$(seed profileID)"
ACTIVE="$(seed activeTab)"
TABS="$(/usr/bin/python3 -c "import json; print(' '.join(json.load(open('$FAKE_HOME/seed.json'))['openTabs']))")"

# Preferences for the screenshot build only (its own domain).
prepare_defaults() {
  local dark="$1" active="$2"
  defaults delete "$BUNDLE" >/dev/null 2>&1 || true
  defaults write "$BUNDLE" activeProfileID -string "$PROFILE"
  defaults write "$BUNDLE" hasCompletedOnboarding -bool true
  defaults write "$BUNDLE" hasSeenWelcomeHint -bool true
  defaults write "$BUNDLE" tabbedSidebarVisible -bool true
  defaults write "$BUNDLE" appLayout -string tabbed
  # shellcheck disable=SC2086
  defaults write "$BUNDLE" openTabIDs -array $TABS
  defaults write "$BUNDLE" activeTabID -string "$active"
  defaults write "$BUNDLE" isDarkMode -bool "$dark"
  defaults write "$BUNDLE" matchSystemAppearance -bool false
  defaults write "$BUNDLE" SUEnableAutomaticChecks -bool false
  defaults write "$BUNDLE" SUHasLaunchedBefore -bool true
  defaults write "$BUNDLE" NSQuitAlwaysKeepsWindows -bool false
  # The window's size and place, under the key the app restores it from
  # (MainWindowFrame in AppLifecycle.swift; AppKit's own "NSWindow Frame"
  # key is overridden by SwiftUI's placement). The format is AppKit's frame
  # descriptor: the last four numbers are the screen's visible frame, and
  # AppKit adapts the window if they don't match this Mac's.
  defaults write "$BUNDLE" mainWindowFrame -string "120 120 $WIDTH $HEIGHT 0 0 2056 1290 "
}

# A tiny helper that prints the id of a process's largest on-screen window.
cat >"$WORK/windowid.swift" <<'SWIFT'
import CoreGraphics
let pid = Int32(CommandLine.arguments[1])!
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
let mine = windows.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
let area: ([String: Any]) -> Double = { w in
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    return (b["Width"] ?? 0) * (b["Height"] ?? 0)
}
if let best = mine.max(by: { area($0) < area($1) }), let id = best[kCGWindowNumber as String] as? Int { print(id) }
SWIFT
swiftc -O "$WORK/windowid.swift" -o "$WORK/windowid" >/dev/null
window_id() { "$WORK/windowid" "$1"; }

shoot() {
  local name="$1" dark="$2" active="$3"
  prepare_defaults "$dark" "$active"
  CFFIXED_USER_HOME="$FAKE_HOME" "$APP/Contents/MacOS/LocalMind" >"$WORK/app-$name.log" 2>&1 &
  APP_PID=$!
  local id=""
  for _ in $(seq 1 80); do
    sleep 0.5
    id="$(window_id "$APP_PID" || true)"
    [ -n "$id" ] && break
  done
  [ -n "$id" ] || { echo "No window for $name"; exit 1; }
  # Let the chat render (markdown, code highlighting) before capturing.
  sleep 4
  local tries=0
  until id="$(window_id "$APP_PID")" && [ -n "$id" ] && screencapture -x -o -l "$id" "$OUT/$name.png" 2>/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -lt 8 ] || { echo "Couldn't capture $name (window id: '${id:-none}')"; exit 1; }
    sleep 1
  done
  echo "  ✓ docs/images/$name.png"
  kill "$APP_PID" 2>/dev/null || true
  wait "$APP_PID" 2>/dev/null || true
  APP_PID=""
}

echo "› Capturing"
for shot in ${SHOTS:-chat-dark chat-light code-dark}; do
  case "$shot" in
    chat-dark)  shoot chat-dark true "$ACTIVE" ;;
    chat-light) shoot chat-light false "$ACTIVE" ;;
    code-dark)  shoot code-dark true "$(seed codeChat)" ;;
  esac
done

echo "Done. Sample workspace kept at $WORK"
