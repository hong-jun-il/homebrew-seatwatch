#!/usr/bin/env bash
# 러너 인스턴스(Ubuntu)에서 실행: systemd 서비스 등록.
# deploy.sh 가 Go 엔진 바이너리와 설정을 ~/seatwatch 로 올린 뒤 이 스크립트를 실행한다.
# Go 엔진은 OCI SDK 를 품은 단일 바이너리라 python/oci-cli/jq 설치가 필요 없다.
set -euo pipefail
DIR="$HOME/seatwatch"

chmod +x "$DIR/seatwatch-engine"
touch "$DIR/events.jsonl"
sudo cp "$DIR/seatwatch.service" /etc/systemd/system/seatwatch.service

# events.jsonl 은 systemd 가 엔진 출력을 붙여 쓰는 파일이라 엔진이 직접 돌려쓰지 못한다.
# logrotate 로 10MB 를 넘으면 .1 로 옮기고 1개만 남긴다 (seatwatch.log·attempts.jsonl 은 엔진이 직접 돌려씀).
# copytruncate: 열려 있는 파일을 그대로 비우므로 서비스를 재시작하지 않아도 된다.
sudo tee /etc/logrotate.d/seatwatch >/dev/null <<EOF
$DIR/events.jsonl {
    size 10M
    rotate 1
    copytruncate
    missingok
    notifempty
}
EOF
sudo systemctl daemon-reload
sudo systemctl enable seatwatch >/dev/null 2>&1
echo "설치 완료. 시작: sudo systemctl start seatwatch"
