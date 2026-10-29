#!/bin/zsh
# Build Jepret.app (Apple Silicon) → build/Jepret.app, tanda tangan ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="1.0.0"
APP="build/Jepret.app"

swift build -c release --arch arm64
.build/release/Jepret --selftest "$(mktemp -t jepret-selftest).png"

rm -rf "$APP" build/Jepret.iconset
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Jepret "$APP/Contents/MacOS/Jepret"

swift scripts/make-icon.swift build/Jepret.iconset
iconutil -c icns build/Jepret.iconset -o "$APP/Contents/Resources/Jepret.icns"
rm -rf build/Jepret.iconset

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.calvinananda.jepret</string>
  <key>CFBundleName</key><string>Jepret</string>
  <key>CFBundleDisplayName</key><string>Jepret</string>
  <key>CFBundleExecutable</key><string>Jepret</string>
  <key>CFBundleIconFile</key><string>Jepret</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
codesign --verify --verbose=1 "$APP"
echo "OK → $APP"
