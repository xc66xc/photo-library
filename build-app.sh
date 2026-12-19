#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"

APP_VERSION="$(tr -d '[:space:]' < VERSION)"
if ! [[ "$APP_VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  printf 'VERSION 必须是无前导零的 X.Y.Z 版本号。\n' >&2
  exit 1
fi

swift build -c release --product PhotoLibrary

APP_DIR="$PWD/dist/照片库.app"
CONTENTS="$APP_DIR/Contents"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

cp ".build/release/PhotoLibrary" "$CONTENTS/MacOS/PhotoLibrary"
cp LICENSE "$CONTENTS/Resources/LICENSE"
cp assets/AppIcon.icns "$CONTENTS/Resources/AppIcon.icns"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PhotoLibrary</string>
<key>CFBundleIdentifier</key><string>local.xc66xc.photo-library</string>
<key>CFBundleName</key><string>照片库</string>
<key>CFBundleDisplayName</key><string>照片库</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleShortVersionString</key><string>$APP_VERSION</string>
<key>CFBundleVersion</key><string>$APP_VERSION</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSPhotoLibraryUsageDescription</key><string>用于把你授权的 Apple 照片图库中的照片、视频和 Live Photo 原件导入本地媒体库。</string>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 Carl Wang. MIT License.</string>
</dict></plist>
PLIST

codesign --force --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
touch "$APP_DIR"

printf '已构建：%s\n' "$APP_DIR"
