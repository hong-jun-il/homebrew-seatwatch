#!/usr/bin/env bash
# CI 와 같은 검사를 로컬에서 한 번에 돌린다: 포맷·린트·문법·테스트.
#   ./check.sh
# 필요: go, golangci-lint, shellcheck, shfmt (brew install golangci-lint shellcheck shfmt), swift 6 이상
set -euo pipefail
cd "$(dirname "$0")"

step() { printf '\n== %s\n' "$1"; }
SH=(build.sh release.sh check.sh server/*.sh server/*/*.sh)

step "Go 엔진: 포맷·vet·린트·테스트"
(
  cd engine
  test -z "$(gofmt -l .)" || {
    gofmt -l .
    exit 1
  }
  go vet ./...
  golangci-lint run ./...
  go test ./...
)

for d in server/budget-alert server/region-stats; do
  step "GCP 함수 $d: vet·린트·빌드·테스트"
  (
    cd "$d"
    go vet ./...
    golangci-lint run ./...
    go build ./...
    go test ./...
  )
done

step "셸: 문법·shellcheck·shfmt"
for f in "${SH[@]}"; do bash -n "$f"; done
shellcheck -S error "${SH[@]}"
shfmt -i 2 -ci -d "${SH[@]}"

step "Swift 앱: 포맷·린트·빌드·테스트"
swift format lint --strict -r App/Sources App/Tests App/Package.swift
swift build --package-path App
# Xcode 없이 Command Line Tools 만 있으면 Swift Testing 라이브러리 경로를 직접 알려 줘야 한다
CLT=/Library/Developer/CommandLineTools/Library/Developer
if [ "$(xcode-select -p 2>/dev/null)" = /Library/Developer/CommandLineTools ] && [ -d "$CLT/Frameworks/Testing.framework" ]; then
  swift test --package-path App -Xswiftc -F -Xswiftc "$CLT/Frameworks" \
    -Xlinker -F -Xlinker "$CLT/Frameworks" -Xlinker -rpath -Xlinker "$CLT/Frameworks" \
    -Xlinker -rpath -Xlinker "$CLT/usr/lib"
else
  swift test --package-path App
fi

step "Cask 문법"
ruby -c Casks/seatwatch.rb

printf '\n모든 검사 통과\n'
