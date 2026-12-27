#!/bin/bash
# Builds a DMG for Apple Silicon Macs and checks that it works. It doesn't publish anything, and it
# never deletes: each run stages the app in a new temporary folder.
#
#   Scripts/build-release.sh 0.1.0
#
# SIGN_IDENTITY picks the signing certificate. Use the same one for every release, or macOS will ask
# people for permissions and Keychain access again. SIGN_IDENTITY=- makes a test build without one.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-}"
IDENTITY="${SIGN_IDENTITY:-Couchlight Release}"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Give a version, such as: $0 0.1.0" >&2
  exit 1
fi
if [[ "$IDENTITY" != "-" ]]; then
  if ! security find-identity -p codesigning | grep -qF "\"$IDENTITY\""; then
    echo "There's no certificate named \"$IDENTITY\" in your keychain." >&2
    exit 1
  fi
  if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
    echo "Commit your changes first, so the release matches what's on GitHub." >&2
    exit 1
  fi
fi

Scripts/check-licences.sh

OUT="build/release"
DMG="$OUT/Couchlight-$VERSION.dmg"
STAGE="$(mktemp -d)"
APP="$STAGE/dmg/Couchlight.app"
mkdir -p "$OUT" "$STAGE/dmg" "$STAGE/home"

echo "Building ${VERSION}…"
xcodegen generate --quiet
xcodebuild -project Couchlight.xcodeproj -scheme Couchlight -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath "$OUT/derived" -quiet \
  -onlyUsePackageVersionsFromResolvedFile ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
  CODE_SIGN_IDENTITY=- build
ditto "$OUT/derived/Build/Products/Release/Couchlight.app" "$APP"

echo "Signing…"
# From the inside out: a signature covers everything within.
for FRAMEWORK in "$APP"/Contents/Frameworks/*; do
  codesign --force --sign "$IDENTITY" --timestamp=none "$FRAMEWORK"
done
codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"
lipo "$APP/Contents/MacOS/Couchlight" -verify_arch arm64

echo "Checking what it links to…"
for FILE in "$APP/Contents/MacOS/Couchlight" "$APP"/Contents/Frameworks/*.framework; do
  if [[ -d "$FILE" ]]; then FILE="$FILE/$(basename "$FILE" .framework)"; fi
  # Indented lines are what it links to. The others are the file's own path.
  if otool -L "$FILE" | grep -E "^[[:space:]]+(/opt/homebrew|/usr/local|/Users)"; then
    echo "$(basename "$FILE") needs something that other Macs don't have." >&2
    exit 1
  fi
done

echo "Launching it…"
# A home folder of its own, so this never opens anyone's real library.
CFFIXED_USER_HOME="$STAGE/home" "$APP/Contents/MacOS/Couchlight" > "$STAGE/launch.log" 2>&1 &
PID=$!
sleep 10
if ! kill -0 "$PID" 2>/dev/null; then
  echo "It stopped within 10 seconds:" >&2
  cat "$STAGE/launch.log" >&2
  exit 1
fi
kill "$PID"
wait "$PID" 2>/dev/null || true
if [[ -z "$(find "$STAGE/home" -name library.sqlite)" ]]; then
  echo "It started, but did not open its library." >&2
  exit 1
fi

ln -s /Applications "$STAGE/dmg/Applications"
hdiutil create -quiet -ov -volname "Couchlight" -srcfolder "$STAGE/dmg" -format UDZO "$DMG"
[[ "$IDENTITY" == "-" ]] || codesign --sign "$IDENTITY" --timestamp=none "$DMG"
(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" | tee "$(basename "$DMG").sha256")
echo "Ready: apps/mac/$DMG"
