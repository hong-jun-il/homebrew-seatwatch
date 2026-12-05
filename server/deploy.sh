#!/usr/bin/env bash
# 맥에서 실행: Go 엔진을 리눅스용으로 빌드해 러너 인스턴스에 올리고 서비스로 시작한다.
#   server/deploy.sh <러너 공인 IP>
# 필요: go, ~/.ssh/oci_ed25519 (러너 접속 키이자, 확보할 A1 서버에 넣을 키), ~/.oci/config [seatwatch] 의 tenancy
# 여러 작업을 돌리려면 server/jobs.json 을 만들어 두면 함께 올라간다 (JOBS_FILE).
set -euo pipefail
cd "$(dirname "$0")/.."
IP="${1:?사용법: server/deploy.sh <러너 IP>}"
KEY="$HOME/.ssh/oci_ed25519"
SSH=(ssh -i "$KEY" -o StrictHostKeyChecking=accept-new -o BatchMode=yes "ubuntu@$IP")

TENANCY="$(awk '/^\[seatwatch\]/{f=1;next}/^\[/{f=0}f&&/^tenancy/{sub(/^[^=]*=[ \t]*/,"");print}' ~/.oci/config)"
[ -n "$TENANCY" ] || { echo "~/.oci/config 의 [seatwatch] tenancy 를 못 찾았습니다"; exit 1; }

# 디스코드 웹후크: 환경변수로 주거나, 맥 앱 설정에 넣어 둔 값을 쓴다
DISCORD_WEBHOOK_URL="${DISCORD_WEBHOOK_URL:-$(defaults read local.seatwatch discordWebhook 2>/dev/null || true)}"

ENV_FILE="$(mktemp)"
cat > "$ENV_FILE" <<EOF
OCI_AUTH=instance_principal
TENANCY_ID=$TENANCY
SSH_KEY=/home/ubuntu/seatwatch/target_key.pub
LOG_FILE=/home/ubuntu/seatwatch/seatwatch.log
DISPLAY_NAME=${DISPLAY_NAME:-a1-free}
OCPUS=${OCPUS:-2}
MEMORY_GB=${MEMORY_GB:-12}
INTERVAL=${INTERVAL:-110}
NTFY_TOPIC=${NTFY_TOPIC:-}
DISCORD_WEBHOOK_URL=$DISCORD_WEBHOOK_URL
SSH_KEY_HINT=~/.ssh/oci_ed25519
EOF
JOBS=""
if [ -f server/jobs.json ]; then
  JOBS=server/jobs.json
  echo "JOBS_FILE=/home/ubuntu/seatwatch/jobs.json" >> "$ENV_FILE"
fi

# 러너(VM.Standard.E2.1.Micro)는 x86_64 리눅스라 Go 엔진을 그 대상으로 빌드한다
BIN="build/linux-amd64/seatwatch-engine"
mkdir -p "$(dirname "$BIN")"
(cd engine && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o "../$BIN" .)

"${SSH[@]}" 'mkdir -p ~/seatwatch && (sudo systemctl stop seatwatch 2>/dev/null || true)'
scp -q -i "$KEY" -o BatchMode=yes \
  "$BIN" server/seatwatch.service server/install.sh ${JOBS:+"$JOBS"} \
  "ubuntu@$IP:seatwatch/"
scp -q -i "$KEY" -o BatchMode=yes "$KEY.pub" "ubuntu@$IP:seatwatch/target_key.pub"
scp -q -i "$KEY" -o BatchMode=yes "$ENV_FILE" "ubuntu@$IP:seatwatch/seatwatch.env"
rm -f "$ENV_FILE"

# seatwatch.env 에는 웹후크 URL(아무나 이 채널에 글을 쓸 수 있는 비밀값)이 들어가니 본인만 읽게
"${SSH[@]}" 'chmod 600 ~/seatwatch/seatwatch.env && bash ~/seatwatch/install.sh && sudo systemctl restart seatwatch && systemctl is-active seatwatch'
echo "배포 완료: ubuntu@$IP"
