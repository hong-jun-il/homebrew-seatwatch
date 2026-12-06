#!/usr/bin/env bash
# 맥에서 실행: Go 엔진을 리눅스용으로 빌드해 러너 서버에 올리고 서비스로 시작한다.
#
#   server/deploy.sh <러너 공인 IP>                      오라클 러너: 인스턴스 주체 인증 (키 없음)
#   server/deploy.sh <러너 공인 IP> --api-key <프로필>     오라클 밖 러너(GCP 등): ~/.oci/config 의 그 프로필 키를 올린다
#
# --api-key 에는 계정 전체 권한 키 대신 서버 생성만 되는 전용 사용자(seatwatch-runner)의 프로필을 쓴다.
# 필요: go, ~/.ssh/oci_ed25519 (러너 접속 키이자, 확보할 A1 서버에 넣을 키), 러너에 ubuntu 사용자
# 여러 작업을 돌리려면 server/jobs.json 을 만들어 두면 함께 올라간다 (JOBS_FILE).
set -euo pipefail
cd "$(dirname "$0")/.."
IP="${1:?사용법: server/deploy.sh <러너 IP> [--api-key <프로필>]}"
API_PROFILE=""
if [ "${2:-}" = "--api-key" ]; then
  API_PROFILE="${3:?--api-key 다음에 ~/.oci/config 프로필 이름이 필요합니다}"
fi
KEY="$HOME/.ssh/oci_ed25519"
SSH=(ssh -i "$KEY" -o StrictHostKeyChecking=accept-new -o BatchMode=yes "ubuntu@$IP")
REMOTE=/home/ubuntu/seatwatch

# ~/.oci/config 에서 프로필 값 하나 읽기
cfg() { awk -v p="[$1]" -v k="$2" '$0==p{f=1;next}/^\[/{f=0}f{key=$0;sub(/[ \t]*=.*/,"",key);if(key==k){sub(/^[^=]*=[ \t]*/,"");print;exit}}' ~/.oci/config; }

# 디스코드 웹후크: 환경변수로 주거나, 맥 앱 설정에 넣어 둔 값을 쓴다
DISCORD_WEBHOOK_URL="${DISCORD_WEBHOOK_URL:-$(defaults read seatwatch discordWebhook 2>/dev/null || defaults read local.seatwatch discordWebhook 2>/dev/null || true)}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ENV_FILE="$TMP/seatwatch.env"

if [ -n "$API_PROFILE" ]; then
  # API 키 방식: 그 프로필만 담은 설정 파일과 키를 올린다 (키 경로는 러너 기준으로 바꿈)
  for k in user fingerprint key_file tenancy region; do
    [ -n "$(cfg "$API_PROFILE" "$k")" ] || {
      echo "~/.oci/config [$API_PROFILE] 에 $k 가 없습니다"
      exit 1
    }
  done
  cat >"$TMP/oci-config" <<EOF
[$API_PROFILE]
user=$(cfg "$API_PROFILE" user)
fingerprint=$(cfg "$API_PROFILE" fingerprint)
key_file=$REMOTE/oci/key.pem
tenancy=$(cfg "$API_PROFILE" tenancy)
region=$(cfg "$API_PROFILE" region)
EOF
  AUTH_LINES="PROFILE=$API_PROFILE
OCI_CLI_CONFIG_FILE=$REMOTE/oci/config"
else
  TENANCY="$(cfg seatwatch tenancy)"
  [ -n "$TENANCY" ] || {
    echo "~/.oci/config 의 [seatwatch] tenancy 를 못 찾았습니다"
    exit 1
  }
  AUTH_LINES="OCI_AUTH=instance_principal
TENANCY_ID=$TENANCY"
fi

cat >"$ENV_FILE" <<EOF
$AUTH_LINES
SSH_KEY=$REMOTE/target_key.pub
LOG_FILE=$REMOTE/seatwatch.log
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
  echo "JOBS_FILE=$REMOTE/jobs.json" >>"$ENV_FILE"
fi

# 러너(OCI E2.1.Micro, GCP e2-micro 모두)는 x86_64 리눅스라 그 대상으로 빌드한다
BIN="build/linux-amd64/seatwatch-engine"
mkdir -p "$(dirname "$BIN")"
(cd engine && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o "../$BIN" .)

"${SSH[@]}" "mkdir -p $REMOTE/oci && chmod 700 $REMOTE/oci && (sudo systemctl stop seatwatch 2>/dev/null || true)"
scp -q -i "$KEY" -o BatchMode=yes \
  "$BIN" server/seatwatch.service server/install.sh ${JOBS:+"$JOBS"} \
  "ubuntu@$IP:seatwatch/"
scp -q -i "$KEY" -o BatchMode=yes "$KEY.pub" "ubuntu@$IP:seatwatch/target_key.pub"
scp -q -i "$KEY" -o BatchMode=yes "$ENV_FILE" "ubuntu@$IP:seatwatch/seatwatch.env"
if [ -n "$API_PROFILE" ]; then
  scp -q -i "$KEY" -o BatchMode=yes "$TMP/oci-config" "ubuntu@$IP:seatwatch/oci/config"
  scp -q -i "$KEY" -o BatchMode=yes "$(eval echo "$(cfg "$API_PROFILE" key_file)")" "ubuntu@$IP:seatwatch/oci/key.pem"
fi

# seatwatch.env(웹후크)와 오라클 키는 비밀값이라 본인만 읽게
"${SSH[@]}" "chmod 600 $REMOTE/seatwatch.env; [ -d $REMOTE/oci ] && chmod 600 $REMOTE/oci/* 2>/dev/null; bash $REMOTE/install.sh && sudo systemctl restart seatwatch && systemctl is-active seatwatch"
echo "배포 완료: ubuntu@$IP${API_PROFILE:+ (API 키: $API_PROFILE)}"
