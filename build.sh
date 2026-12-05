#!/usr/bin/env bash
# Seatwatch.app 빌드: SwiftPM 으로 컴파일하고 .app 번들로 묶는다.
#   ./build.sh           → build/Seatwatch.app
#   ./build.sh --open    → 빌드 후 바로 실행
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --package-path App

APP=build/Seatwatch.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "App/.build/release/Seatwatch" "$APP/Contents/MacOS/Seatwatch"
cp engine/seatwatch-engine.sh "$APP/Contents/Resources/seatwatch-engine.sh"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Seatwatch</string>
  <key>CFBundleIdentifier</key><string>local.seatwatch</string>
  <key>CFBundleName</key><string>Seatwatch</string>
  <key>CFBundleDisplayName</key><string>Seatwatch</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "경고: 임시 서명 실패 (실행은 가능)"
echo "빌드 완료: $(pwd)/$APP"

[ "${1:-}" = "--open" ] && open "$APP"
exit 0
