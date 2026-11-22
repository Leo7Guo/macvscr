#!/bin/bash
# Package the built macvscr binary into a menu-bar-only .app bundle with the
# custom app icon. Finder, Force Quit and Activity Monitor then show the icon.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/.build/release/macvscr"
ICNS="$ROOT/Resources/AppIcon.icns"
APP="$ROOT/dist/macvscr.app"

if [[ ! -x "$BIN" ]]; then
  echo "error: $BIN not found — run: swift build -c release --disable-sandbox" >&2
  exit 1
fi
if [[ ! -f "$ICNS" ]]; then
  echo "error: $ICNS not found" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/macvscr"
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>macvscr</string>
  <key>CFBundleIdentifier</key>
  <string>local.macvscr.app</string>
  <key>CFBundleName</key>
  <string>macvscr</string>
  <key>CFBundleDisplayName</key>
  <string>macvscr</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon.icns</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.5.0</string>
  <key>CFBundleVersion</key>
  <string>0.5.0</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

# Refresh Launch Services so Finder picks up the icon immediately.
/usr/bin/plutil -lint "$APP/Contents/Info.plist" >/dev/null
touch "$APP"

echo "created: $APP"
echo "  binary: $APP/Contents/MacOS/macvscr"
echo "  icon:   $APP/Contents/Resources/AppIcon.icns"
