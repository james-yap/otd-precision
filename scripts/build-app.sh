#!/usr/bin/env bash
# Builds the overlay as Precision Overlay.app and installs it (default: /Applications).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
dest="${1:-/Applications}"
app="$root/overlay/.build/Precision Overlay.app"

swift build -c release --package-path "$root/overlay"
bin="$(swift build -c release --package-path "$root/overlay" --show-bin-path)/PrecisionOverlay"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/PrecisionOverlay"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>net.opentabletdriver.precision-overlay</string>
    <key>CFBundleName</key>
    <string>Precision Overlay</string>
    <key>CFBundleExecutable</key>
    <string>PrecisionOverlay</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
PLIST
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {print $2; exit}')}"
if [ -z "$identity" ]; then
    identity="$(security find-identity -v -p codesigning | awk '/^[[:space:]]+[0-9]+\)/ {print $2; exit}')"
fi
codesign --force --sign "${identity:--}" "$app"

mkdir -p "$dest"
rm -rf "$dest/Precision Overlay.app"
cp -R "$app" "$dest/"
echo "Installed to $dest/Precision Overlay.app"
