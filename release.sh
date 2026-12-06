#!/usr/bin/env bash
# 릴리스 준비: 앱을 그 버전으로 빌드하고 zip 으로 묶은 뒤, Casks/seatwatch.rb 의 버전·체크섬을 맞춘다.
# GitHub 에 올리는 일(공개)은 하지 않고, 마지막에 올릴 명령만 알려 준다.
#
#   ./release.sh 0.1.0
#
# 이 저장소가 곧 Homebrew tap 이라, 릴리스를 올리고 Cask 를 main 에 반영하면
#   brew install --cask hong-jun-il/seatwatch/seatwatch
# 로 설치된다.
set -euo pipefail
cd "$(dirname "$0")"

V="${1:?사용법: ./release.sh <버전>  예: ./release.sh 0.1.0}"
[[ "$V" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo "버전은 0.1.0 같은 모양이어야 합니다: $V"
  exit 1
}

# 커밋한 그대로를 빌드해야 릴리스와 코드가 맞는다 (리허설은 ALLOW_DIRTY=1)
if [ "${ALLOW_DIRTY:-0}" != "1" ] && ! git diff --quiet HEAD -- . ':!Casks/seatwatch.rb'; then
  echo "커밋하지 않은 변경이 있습니다. 커밋한 뒤 다시 실행하세요 (리허설: ALLOW_DIRTY=1 ./release.sh $V)"
  exit 1
fi

(cd engine && go test ./... >/dev/null) || {
  echo "엔진 테스트가 실패했습니다"
  exit 1
}
VERSION="$V" BUNDLE_ID=seatwatch ./build.sh

ZIP="build/Seatwatch-$V.zip"
rm -f "$ZIP"
# ditto 로 묶어야 서명·확장 속성이 보존된다
ditto -c -k --sequesterRsrc --keepParent build/Seatwatch.app "$ZIP"
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"

sed -i '' -e "s/^  version \".*\"/  version \"$V\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" Casks/seatwatch.rb

cat <<EOF

릴리스 준비 완료
  파일     $ZIP ($(du -h "$ZIP" | cut -f1 | tr -d ' '))
  sha256   $SHA
  Cask     Casks/seatwatch.rb 를 v$V 로 맞췄습니다

올리려면 (공개 작업이라 직접 확인하고 실행하세요):
  git add Casks/seatwatch.rb && git commit -m "chore(cask): v$V"   # 브랜치·PR 로 main 에 반영
  gh release create v$V "$ZIP" --title "Seatwatch $V" --generate-notes
EOF
