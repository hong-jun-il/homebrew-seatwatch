#!/usr/bin/env bash
# GCP 예산 알림 → 디스코드 함수 배포.
#   server/budget-alert/deploy.sh <GCP 프로젝트 ID>
# 웹후크는 DISCORD_WEBHOOK_URL 환경변수, 없으면 맥 앱 설정(defaults seatwatch discordWebhook)에서 읽는다.
# 새 프로젝트는 권한이 퍼지는 데 몇 분 걸려 403 이 날 수 있어, 그때는 1분 쉬고 최대 5번 다시 시도한다.
set -uo pipefail
cd "$(dirname "$0")"
PID="${1:?사용법: deploy.sh <GCP 프로젝트 ID>}"
REGION="${REGION:-us-west1}"
HOOK="${DISCORD_WEBHOOK_URL:-$(defaults read seatwatch discordWebhook 2>/dev/null || defaults read local.seatwatch discordWebhook 2>/dev/null || true)}"
[ -n "$HOOK" ] || {
  echo "디스코드 웹후크가 없습니다"
  exit 1
}

ENV_FILE="$(mktemp)"
chmod 600 "$ENV_FILE"
trap 'rm -f "$ENV_FILE"' EXIT
printf 'DISCORD_WEBHOOK_URL: "%s"\nSTATE_BUCKET: "%s"\n' "$HOOK" "$PID-state" >"$ENV_FILE"

for i in 1 2 3 4 5; do
  out="$(gcloud functions deploy seatwatch-budget-alert --gen2 --region="$REGION" --runtime="${RUNTIME:-go127}" \
    --source=. --entry-point=BudgetAlert --trigger-topic=budget-alerts --env-vars-file="$ENV_FILE" \
    --memory=128Mi --max-instances=1 --project="$PID" --quiet 2>&1)"
  if printf '%s' "$out" | grep -q 'state: ACTIVE'; then
    echo "배포 완료 (시도 $i)"
    exit 0
  fi
  echo "시도 $i 실패: $(printf '%s' "$out" | grep -m1 -E 'ERROR' | cut -c1-200)"
  printf '%s' "$out" | grep -qE 'status=\[403\]|PERMISSION|permission' || exit 1
  sleep 60
done
exit 1
