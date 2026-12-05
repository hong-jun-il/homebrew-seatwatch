#!/usr/bin/env bash
# 맥에서 실행: 엔진을 러너 인스턴스에 올리고 서비스로 시작한다.
#   server/deploy.sh <러너 공인 IP>
# 필요: ~/.ssh/oci_ed25519 (러너 접속 키이자, 확보할 A1 서버에 넣을 키), ~/.oci/config [seatwatch] 의 tenancy
set -euo pipefail
cd "$(dirname "$0")/.."
IP="${1:?사용법: server/deploy.sh <러너 IP>}"
KEY="$HOME/.ssh/oci_ed25519"
SSH=(ssh -i "$KEY" -o StrictHostKeyChecking=accept-new -o BatchMode=yes "ubuntu@$IP")

TENANCY="$(awk '/^\[seatwatch\]/{f=1;next}/^\[/{f=0}f&&/^tenancy/{sub(/^[^=]*=[ \t]*/,"");print}' ~/.oci/config)"
[ -n "$TENANCY" ] || { echo "~/.oci/config 의 [seatwatch] tenancy 를 못 찾았습니다"; exit 1; }

ENV_FILE="$(mktemp)"
cat > "$ENV_FILE" <<EOF
OCI_AUTH=instance_principal
TENANCY_ID=$TENANCY
SSH_KEY=/home/ubuntu/seatwatch/target_key.pub
LOG_FILE=/home/ubuntu/seatwatch/seatwatch.log
DISPLAY_NAME=${DISPLAY_NAME:-a1-free}
OCPUS=${OCPUS:-4}
MEMORY_GB=${MEMORY_GB:-24}
INTERVAL=${INTERVAL:-60}
NTFY_TOPIC=${NTFY_TOPIC:-}
EOF

"${SSH[@]}" 'mkdir -p ~/seatwatch'
scp -q -i "$KEY" -o BatchMode=yes \
  engine/seatwatch-engine.sh server/seatwatch.service server/install.sh \
  "ubuntu@$IP:seatwatch/"
scp -q -i "$KEY" -o BatchMode=yes "$KEY.pub" "ubuntu@$IP:seatwatch/target_key.pub"
scp -q -i "$KEY" -o BatchMode=yes "$ENV_FILE" "ubuntu@$IP:seatwatch/seatwatch.env"
rm -f "$ENV_FILE"

"${SSH[@]}" 'bash ~/seatwatch/install.sh && sudo systemctl restart seatwatch && systemctl is-active seatwatch'
echo "배포 완료: ubuntu@$IP"
