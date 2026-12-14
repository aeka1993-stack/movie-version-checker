#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Optional tools (recommended): MediaInfo = accurate analysis of every format,
# ffmpeg = deep analysis (letterbox, integrity scan, VMAF/SSIM visual comparison)
have() { command -v "$1" >/dev/null 2>&1 || [ -x "/opt/homebrew/bin/$1" ] || [ -x "/usr/local/bin/$1" ]; }
for tool in mediainfo ffmpeg; do
  if ! have "$tool"; then
    if command -v brew >/dev/null 2>&1 || [ -x /opt/homebrew/bin/brew ]; then
      BREW="$(command -v brew || echo /opt/homebrew/bin/brew)"
      read -r -p "$tool is not installed (recommended). Install it now with Homebrew? [y/N] " ans
      if [[ "$ans" =~ ^[Yy]$ ]]; then "$BREW" install "$tool"; fi
    else
      echo "Tip: install Homebrew (https://brew.sh) then run: brew install $tool"
    fi
  fi
done

APP="dist/Movie Version Checker.app"
mkdir -p "dist"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -parse-as-library -framework SwiftUI -framework AppKit -framework AVFoundation -framework UniformTypeIdentifiers \
  Localization.swift Models.swift Playback.swift Scoring.swift Analyzer.swift DeepAnalyzer.swift Report.swift Matrix.swift App.swift -o "$APP/Contents/MacOS/MovieVersionChecker"

# App icon (generated from AppIcon.png with sips + iconutil, both ship with macOS)
if [ -f AppIcon.png ]; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    sips -z $size $size AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size*2)) $((size*2)) AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" || true
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>MovieVersionChecker</string>
  <key>CFBundleIdentifier</key><string>local.movieversionchecker.app</string>
  <key>CFBundleName</key><string>Movie Version Checker</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ar</string></array>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDocumentsFolderUsageDescription</key><string>Needed to read the movie files you choose in Documents.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Needed to read the movie files you choose on the Desktop.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Needed to read the movie files you choose in Downloads.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Needed to read movie files on external drives.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>Needed to read movie files on network drives.</string>
</dict>
</plist>
PLIST

# Signing: ad-hoc by default (fine for running on the Mac that built it).
# To sign with your Developer ID:  DEV_ID="Developer ID Application: Your Name (TEAMID)" ./build.command
if [ -n "${DEV_ID:-}" ]; then
  codesign --force --deep --options runtime --timestamp --sign "$DEV_ID" "$APP"
else
  codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
fi

echo "Built: $APP"
echo "If a drive/folder is not readable: System Settings > Privacy & Security > Full Disk Access > add Movie Version Checker."
