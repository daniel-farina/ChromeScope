#!/bin/bash
# Builds build/ChromeScope.app with swiftc (no Xcode project needed).
set -euo pipefail
cd "$(dirname "$0")"
NAME=ChromeScope
APP=build/$NAME.app
BIN="$APP/Contents/MacOS/$NAME"
CONFIG=${CONFIG:-release}

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

FLAGS=(-O -whole-module-optimization)
[[ "$CONFIG" == debug ]] && FLAGS=(-Onone -g)

swiftc "${FLAGS[@]}" -swift-version 5 \
  -target "$(uname -m)-apple-macos14.0" \
  -framework AppKit -framework ServiceManagement -framework ScreenCaptureKit -framework Carbon -lsqlite3 \
  -module-name $NAME \
  Sources/*.swift -o "$BIN"

cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.dan.$NAME</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>$NAME reads Chrome window and tab titles (for tab counts) and can bring a chosen window to the front. Nothing is changed or closed.</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Sign with the Apple Development identity when there is one, so Screen Recording / Accessibility grants
# survive reinstalls; otherwise ad-hoc.
ID=${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | grep -v REVOKED | grep "\"Apple Development:" | awk '{print $2}' | head -1 || true)}
if [[ -n "${ID:-}" ]] && codesign --force --sign "$ID" --timestamp=none "$APP" >/dev/null 2>&1; then
  echo "Signed with Apple Development identity"
else
  codesign --force --sign - --timestamp=none "$APP" >/dev/null
  echo "Signed ad-hoc"
fi
echo "Built $APP"
