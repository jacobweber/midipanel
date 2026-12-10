#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
DIST_DIR="$ROOT_DIR/dist"
BUILD_DIR="$ROOT_DIR/.build-xcode"
ARCHIVE_PATH="$BUILD_DIR/MidiPanel.xcarchive"
APP_DIR="$DIST_DIR/MidiPanel.app"
CONFIGURATION="Release"
NATIVE_ARCH=""

usage() {
  echo "Usage: $(basename "$0") [OPTIONS]"
  echo ""
  echo "Build MidiPanel.app from the Xcode project."
  echo ""
  echo "Options:"
  echo "  --clean        Remove previous build artifacts before building"
  echo "  --debug        Build Debug configuration (default: Release)"
  echo "  --native       Build only for the current architecture"
  echo "  --help         Show this help message"
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --clean)
      rm -rf "$BUILD_DIR" "$DIST_DIR"
      shift
      ;;
    --debug)
      CONFIGURATION="Debug"
      shift
      ;;
    --native)
      NATIVE_ARCH="$(uname -m)"
      shift
      ;;
    --help)
      usage
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

echo "Building MidiPanel ($CONFIGURATION)..."

mkdir -p "$DIST_DIR" "$BUILD_DIR"
rm -rf "$APP_DIR" "$ARCHIVE_PATH"

BUILD_SETTINGS=("MACOSX_DEPLOYMENT_TARGET=13.0")
if [[ -n "$NATIVE_ARCH" ]]; then
  BUILD_SETTINGS+=("ARCHS=$NATIVE_ARCH")
fi

xcodebuild \
  -project "$ROOT_DIR/MidiPanel.xcodeproj" \
  -scheme MidiPanel \
  -configuration "$CONFIGURATION" \
  -destination "generic/platform=macOS" \
  -archivePath "$ARCHIVE_PATH" \
  clean archive \
  "${BUILD_SETTINGS[@]}" \
  -quiet

EXPORT_OPTIONS="$BUILD_DIR/ExportOptions.plist"
cat > "$EXPORT_OPTIONS" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>mac-application</string>
</dict>
</plist>
EOF

xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$DIST_DIR" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -quiet

echo ""
echo "Done."
echo "App bundle: $APP_DIR"
echo "Launch with: open \"$APP_DIR\""
