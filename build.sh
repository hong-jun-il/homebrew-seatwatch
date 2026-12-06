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
cp "App/.build/release/seatwatch-dev" "$APP/Contents/MacOS/Seatwatch"

# Go 엔진: Apple Silicon + Intel 공용(universal) 바이너리. 앱은 이걸 먼저 쓴다.
GO_OUT=build/darwin
mkdir -p "$GO_OUT"
(cd engine && CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o "../$GO_OUT/seatwatch-engine-arm64" .)
(cd engine && CGO_ENABLED=0 GOOS=darwin GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o "../$GO_OUT/seatwatch-engine-amd64" .)
lipo -create -output "$APP/Contents/Resources/seatwatch-engine" "$GO_OUT/seatwatch-engine-arm64" "$GO_OUT/seatwatch-engine-amd64"

# 원격 러너용 리눅스 엔진 (앱이 SSH 로 서버에 올린다: 원격 러너 원클릭 설치)
for arch in amd64 arm64; do
  mkdir -p "$APP/Contents/Resources/runner/linux-$arch"
  (cd engine && CGO_ENABLED=0 GOOS=linux GOARCH=$arch go build -trimpath -ldflags "-s -w" -o "../$APP/Contents/Resources/runner/linux-$arch/seatwatch-engine" .)
done

# 앱 아이콘 (App/Assets/AppIcon.icns: 앱의 SEATWATCH_RENDER_ICON 으로 그린 것)
cp App/Assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# "오라클 계정 연결" 마법사 (Go, oci-cli 필요 없음)
(cd engine && CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o "../$GO_OUT/seatwatch-setup-arm64" ./cmd/seatwatch-setup)
(cd engine && CGO_ENABLED=0 GOOS=darwin GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o "../$GO_OUT/seatwatch-setup-amd64" ./cmd/seatwatch-setup)
lipo -create -output "$GO_OUT/seatwatch-setup" "$GO_OUT/seatwatch-setup-arm64" "$GO_OUT/seatwatch-setup-amd64"
cp "$GO_OUT/seatwatch-setup" "$APP/Contents/Resources/seatwatch-setup"

# 버전: release.sh 가 VERSION 을 넘긴다. 빌드 번호는 커밋 수.
VERSION="${VERSION:-0.1.0}"
# 앱 식별자: 릴리스만 seatwatch. 직접 빌드한 앱은 seatwatch.dev 라서 설치된 앱과 설정·로그인 항목이 섞이지 않고,
# brew 업그레이드가 끄지 않으며, 업데이트 알림·익명 통계도 보내지 않는다.
BUNDLE_ID="${BUNDLE_ID:-seatwatch.dev}"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
cat >"$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Seatwatch</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>Seatwatch</string>
  <key>CFBundleDisplayName</key><string>Seatwatch</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSLocalNetworkUsageDescription</key><string>같은 네트워크에 있는 원격 러너(집 서버, 가상 머신 등)에 SSH 로 접속하려면 로컬 네트워크 접근이 필요해요.</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "경고: 임시 서명 실패 (실행은 가능)"
echo "빌드 완료: $(pwd)/$APP"

[ "${1:-}" = "--open" ] && open "$APP"
exit 0
