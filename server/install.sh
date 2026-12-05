#!/usr/bin/env bash
# 러너 인스턴스(Ubuntu)에서 실행: 엔진 의존성 설치 + systemd 서비스 등록.
# deploy.sh 가 ~/seatwatch 로 파일을 올린 뒤 이 스크립트를 실행한다.
set -euo pipefail
DIR="$HOME/seatwatch"

if ! command -v jq >/dev/null || ! command -v curl >/dev/null || ! python3 -m venv --help >/dev/null 2>&1; then
  sudo apt-get update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq jq curl procps python3-venv >/dev/null
fi

if [ ! -x "$DIR/venv/bin/oci" ]; then
  python3 -m venv "$DIR/venv"
  "$DIR/venv/bin/pip" install -q --upgrade pip
  "$DIR/venv/bin/pip" install -q oci-cli
fi

chmod +x "$DIR/seatwatch-engine.sh"
touch "$DIR/events.jsonl"
sudo cp "$DIR/seatwatch.service" /etc/systemd/system/seatwatch.service
sudo systemctl daemon-reload
sudo systemctl enable seatwatch >/dev/null 2>&1
echo "설치 완료. 시작: sudo systemctl start seatwatch"
