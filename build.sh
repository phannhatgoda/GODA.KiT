#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="GODA.KiT"
INSTALL_DIR="/Applications"

if [[ "${1:-}" == "--local" ]]; then
  INSTALL_DIR="$SCRIPT_DIR/build"
fi

APP_BUNDLE="$INSTALL_DIR/$APP_NAME.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "Building $APP_NAME..."
swiftc -O -parse-as-library \
  -framework AppKit -framework ApplicationServices -framework Carbon -framework IOKit -framework Foundation \
  "$SCRIPT_DIR"/Sources/*.swift \
  -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

if [[ -f "$SCRIPT_DIR/Assets/AppIcon.icns" ]]; then
  cp "$SCRIPT_DIR/Assets/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>vi</string>
    <key>CFBundleExecutable</key>
    <string>GODA.KiT</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.goda.kit</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>GODA.KiT</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.8.8</string>
    <key>CFBundleVersion</key>
    <string>188</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Installed: $APP_BUNDLE"
echo "Run with: open \"$APP_BUNDLE\""
