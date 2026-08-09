#!/bin/bash
# Build the Odysseus native macOS app and disk image.
#
#   ./build-macos-app.sh
#
# Produces:
#   dist/Odysseus.app   — a native AppKit and WebKit application that uses the
#                         repository's current macOS startup interface.
#   dist/Odysseus.dmg   — drag-to-Applications disk image (the downloadable).
#
# This app does not bundle Python. The install path is baked into the app at
# build time. Rebuild the app after you move the repository. Override the port
# with ODYSSEUS_PORT.
set -e

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="Odysseus"
INSTALL_DIR="$REPO_DIR"
PORT="${ODYSSEUS_PORT:-7860}"
DIST="$REPO_DIR/dist"
APP="$DIST/$APP_NAME.app"
SWIFT_DIR="$REPO_DIR/macos_app"
SWIFT_MAIN="$SWIFT_DIR/OdysseusApp.swift"
SWIFT_SUPPORT="$SWIFT_DIR/LauncherSupport.swift"
SWIFT_WEBVIEW="$SWIFT_DIR/OdysseusWebView.swift"

echo "Building $APP_NAME.app"
echo "  install dir: $INSTALL_DIR"
echo "  port:        $PORT"

for source in "$SWIFT_MAIN" "$SWIFT_SUPPORT" "$SWIFT_WEBVIEW"; do
  if [ ! -f "$source" ]; then
    echo "Missing Swift source: $source" >&2
    exit 1
  fi
done
if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc is required. Install the Xcode Command Line Tools." >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# ── Icon (best effort) — center-crop docs/odysseus.jpg to a square .icns ──
if [ -f "$REPO_DIR/docs/odysseus.jpg" ] && command -v sips >/dev/null 2>&1; then
  TMPIMG="$(mktemp -d)"
  # Center-crop to a square, scale to 512 (sips' icns encoder caps at 512), and
  # let sips emit the .icns directly — more robust across macOS versions than
  # building an .iconset by hand.
  sips -c 720 720 "$REPO_DIR/docs/odysseus.jpg" --out "$TMPIMG/sq.png" >/dev/null 2>&1 || cp "$REPO_DIR/docs/odysseus.jpg" "$TMPIMG/sq.png"
  sips -z 512 512 "$TMPIMG/sq.png" --out "$TMPIMG/icon.png" >/dev/null 2>&1
  if sips -s format icns "$TMPIMG/icon.png" --out "$APP/Contents/Resources/odysseus.icns" >/dev/null 2>&1; then
    echo "  icon:        odysseus.icns"
  else
    echo "  icon:        (skipped — conversion failed)"
  fi
  rm -rf "$TMPIMG"
else
  echo "  icon:        (skipped — no docs/odysseus.jpg)"
fi

# ── Info.plist ──
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>     <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>      <string>com.odysseus.launcher</string>
    <key>CFBundleVersion</key>         <string>1.0</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleExecutable</key>      <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>        <string>odysseus</string>
    <key>LSMinimumSystemVersion</key>  <string>11.3</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>LSUIElement</key>             <false/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Odysseus uses the microphone when you choose voice input.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key> <true/>
    </dict>
</dict>
</plist>
PLIST

# ── Native Swift executable ──
BUILD_TMP="$(mktemp -d)"
sed -e "s|__INSTALL_DIR__|$INSTALL_DIR|g" -e "s|__PORT__|$PORT|g" \
    "$SWIFT_MAIN" > "$BUILD_TMP/main.swift"

case "$(uname -m)" in
  arm64) TARGET="arm64-apple-macos11.3" ;;
  x86_64) TARGET="x86_64-apple-macos11.3" ;;
  *) echo "Unsupported macOS architecture: $(uname -m)" >&2; rm -rf "$BUILD_TMP"; exit 1 ;;
esac

swiftc \
  "$SWIFT_SUPPORT" \
  "$SWIFT_WEBVIEW" \
  "$BUILD_TMP/main.swift" \
  -o "$APP/Contents/MacOS/$APP_NAME" \
  -framework Cocoa \
  -framework WebKit \
  -target "$TARGET" \
  -O
rm -rf "$BUILD_TMP"
echo "  executable:  native Swift/AppKit"

# Refresh Finder's icon cache for the new bundle.
touch "$APP"

# ── .dmg (drag-to-Applications) ──
echo "Packaging dist/$APP_NAME.dmg"
STAGE="$(mktemp -d)/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DIST/$APP_NAME.dmg"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DIST/$APP_NAME.dmg" >/dev/null
rm -rf "$STAGE"

echo ""
echo "Done:"
echo "  $APP"
echo "  $DIST/$APP_NAME.dmg"
echo ""
echo "Run it:        open '$APP'"
echo "Install:       open '$DIST/$APP_NAME.dmg'  (drag Odysseus to Applications)"
