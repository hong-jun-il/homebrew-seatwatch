#!/usr/bin/env bash
# UI 확인용 가짜 엔진: 오라클을 호출하지 않고 seatwatch-engine.sh 와 같은 JSON 이벤트를 흉내 낸다.
#   SEATWATCH_ENGINE=$PWD/engine/mock-engine.sh build/Seatwatch.app/Contents/MacOS/Seatwatch
#   MOCK_SUCCESS_AFTER=5  → 5번째 시도에서 성공 (기본: 성공 안 함)
#   MOCK_WAIT=5           → 시도 간격(초)
set -u
WAIT="${MOCK_WAIT:-5}"
SUCCESS_AFTER="${MOCK_SUCCESS_AFTER:-0}"
ev() { jq -nc --argjson ts "$(date +%s)" "$@" '$ARGS.named'; }
trap 'exit 130' INT TERM

sleep 1
ev --arg type config --arg region ap-singapore-2 --arg ad "iZiP:AP-SINGAPORE-2-AD-1" \
   --arg shape VM.Standard.A1.Flex --argjson ocpus 4 --argjson memory 24 \
   --arg os "Canonical Ubuntu 24.04" --arg name a1-free --argjson interval "$WAIT" --arg profile mock

n=0
while :; do
  n=$((n + 1))
  [ "$(ps -o ppid= -p $$ | tr -d ' ')" = 1 ] && exit 0   # 앱이 사라졌으면 같이 종료
  sleep 1
  if [ "$SUCCESS_AFTER" -gt 0 ] && [ "$n" -ge "$SUCCESS_AFTER" ]; then
    ev --arg type launched --arg id ocid1.instance.mock
    sleep 2
    ev --arg type success --arg id ocid1.instance.mock --arg name a1-free --arg ip 158.180.71.24 \
       --arg user ubuntu --arg key "$HOME/.ssh/oci_ed25519" --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
       --arg region ap-singapore-2
    exit 0
  fi
  if [ $((n % 4)) -eq 3 ]; then
    ev --arg type attempt --arg code 429 --arg msg "요청 과다 · $((WAIT * 2))초 쉬어감"
  else
    ev --arg type attempt --arg code 500 --arg msg "Out of host capacity"
  fi
  ev --arg type wait --argjson seconds "$WAIT"
  sleep "$WAIT" & wait $!
done
