#!/usr/bin/env bash
# 리전별 사용 집계 함수 배포 (앱이 보내는 익명 신호를 받아 리전별로 센다).
#   server/region-stats/deploy.sh <GCP 프로젝트 ID>
# Firestore(무료 등급)를 쓰고, 7일 지난 기록은 TTL 로 지워지며, 요청 로그(IP 포함)는 남기지 않는다.
set -euo pipefail
cd "$(dirname "$0")"
PID="${1:?사용법: deploy.sh <GCP 프로젝트 ID>}"
REGION="${REGION:-us-west1}"
NAME=seatwatch-region-stats

gcloud services enable firestore.googleapis.com --project "$PID" >/dev/null

# Firestore 기본 데이터베이스 (없으면 만든다)
if ! gcloud firestore databases describe --database='(default)' --project "$PID" >/dev/null 2>&1; then
  gcloud firestore databases create --location="$REGION" --type=firestore-native --project "$PID" --quiet >/dev/null
fi
# 7일 동안 소식 없는 설치 기록은 자동 삭제
gcloud firestore fields ttls update expireAt --collection-group=installs --enable-ttl \
  --project "$PID" --quiet >/dev/null 2>&1 || true

# 인스턴스를 1개로 묶어 IP 별 제한(메모리 안)이 서버 전체에 똑같이 걸리고, 몰려도 비용이 늘지 않게 한다
gcloud functions deploy "$NAME" --gen2 --region "$REGION" --runtime "${RUNTIME:-go127}" \
  --source . --entry-point RegionStats --trigger-http --allow-unauthenticated \
  --memory 256Mi --cpu 1 --concurrency 20 --max-instances 1 --project "$PID" --quiet >/dev/null

# 이 함수의 요청 로그(호출한 IP 가 들어감)는 저장하지 않는다
EXCL=seatwatch-region-stats-requests
if ! gcloud logging sinks describe _Default --project "$PID" --format='value(exclusions[].name)' | grep -q "$EXCL"; then
  gcloud logging sinks update _Default --project "$PID" --quiet \
    --add-exclusion="name=$EXCL,filter=resource.type=\"cloud_run_revision\" AND resource.labels.service_name=\"$NAME\" AND log_id(\"run.googleapis.com/requests\")" >/dev/null
fi

URL="$(gcloud functions describe "$NAME" --gen2 --region "$REGION" --project "$PID" --format='value(serviceConfig.uri)')"
echo "배포 완료: $URL"
echo "앱의 StatsReporter.endpoint 를 이 주소로 맞추세요"
