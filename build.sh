#!/usr/bin/env bash
# Build WattDrop and assemble it into a menu-bar .app bundle.
#
#   ./build.sh            build + bundle into ./build/WattDrop.app
#   ./build.sh install    also copy into ~/Applications and relaunch it
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="WattDrop"
BUNDLE_ID="io.github.raffaelebiondi.wattdrop"
VERSION="1.0"
OUT="build/${APP_NAME}.app"

echo "==> compiling"
swift build -c release

echo "==> assembling ${OUT}"
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources" "$OUT/Contents/Library"
cp ".build/release/${APP_NAME}" "$OUT/Contents/MacOS/${APP_NAME}"
# Does nothing here. The app copies it to /Library, and only if asked to.
cp .build/release/WattDropHelper "$OUT/Contents/Library/"
# Signed before it is measured: signing changes the file.
codesign --force --sign - "$OUT/Contents/Library/WattDropHelper" 2>/dev/null || true
HELPER_SHA256=$(shasum -a 256 < "$OUT/Contents/Library/WattDropHelper" | cut -d ' ' -f 1)

cp Assets/AppIcon.icns Assets/MenuBarIcon*.png LICENSE "$OUT/Contents/Resources/"

cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <!-- The only helper this app will install. -->
    <key>WattDropHelperSHA256</key><string>${HELPER_SHA256}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <!-- Menu-bar only: a Dock tile appears just while the window is open. -->
    <key>LSUIElement</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 Raffaele Biondi. Based on PowerFlow, © 2026 Dylan. MIT License.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$OUT" 2>/dev/null || echo "    (ad-hoc signing skipped)"
echo "==> built $OUT"

if [[ "${1:-}" == "install" ]]; then
  DEST="$HOME/Applications/${APP_NAME}.app"
  echo "==> installing to $DEST"
  pkill -x "$APP_NAME" 2>/dev/null || true
  sleep 0.5
  rm -rf "$DEST"
  mkdir -p "$HOME/Applications"
  cp -R "$OUT" "$DEST"
  open "$DEST"
  echo "==> ${APP_NAME} is running in the menu bar"
fi
