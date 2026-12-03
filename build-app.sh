#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/MidiPanel.app"
CONFIG="release"
ARCHS=(--arch arm64 --arch x86_64)

for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG="debug" ;;
    --native) ARCHS=() ;;
    --clean) rm -rf "$ROOT_DIR/.build" "$DIST_DIR" ;;
    --help) echo "Usage: build-app.sh [--clean] [--debug] [--native]"; exit 0 ;;
    *) echo "Unknown option: $arg"; exit 1 ;;
  esac
done

echo "Building MidiPanel ($CONFIG)..."
swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"}
BIN_DIR="$(swift build -c "$CONFIG" ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/MidiPanel" "$APP_DIR/Contents/MacOS/MidiPanel"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
RESOURCE_BUNDLE="$BIN_DIR/MidiPanel_MidiPanel.bundle"
if [[ ! -d "$RESOURCE_BUNDLE" ]]; then
  echo "Missing MidiPanel resource bundle: $RESOURCE_BUNDLE" >&2
  exit 1
fi
cp -R "$RESOURCE_BUNDLE" "$APP_DIR/Contents/Resources/"

codesign --force --deep --sign - "$APP_DIR"

echo ""
echo "Done."
echo "App bundle: $APP_DIR"
echo "Launch with: open \"$APP_DIR\""
