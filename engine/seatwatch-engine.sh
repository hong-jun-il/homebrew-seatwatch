#!/usr/bin/env bash
# Seatwatch 엔진: OCI 인스턴스 자리 잡기
# "Out of host capacity" 가 사라질 때까지 인스턴스 생성을 계속 재시도하고,
# 성공하면 macOS 알림 + 공인 IP를 알려준다.
#
#   ./seatwatch-engine.sh           실제로 재시도 시작
#   ./seatwatch-engine.sh --check   설정만 확인하고 종료 (아무것도 만들지 않음)
#
# SEATWATCH_JSON=1 이면 stdout 에 한 줄짜리 JSON 이벤트만 쓰고(앱이 읽음), 사람용 로그는 stderr 로 보낸다.
# 모든 설정은 환경변수로 덮어쓸 수 있다. 예) OCPUS=2 MEMORY_GB=12 ./seatwatch-engine.sh
set -uo pipefail

# ===================== 설정 =====================
PROFILE="${PROFILE:-seatwatch}"              # ~/.oci/config 프로필 이름 (API 키 인증)
SHAPE="${SHAPE:-VM.Standard.A1.Flex}"        # Always Free ARM. AMD 마이크로는 VM.Standard.E2.1.Micro
OCPUS="${OCPUS:-4}"                          # A1 무료 한도: 합계 4 OCPU / 24GB
MEMORY_GB="${MEMORY_GB:-24}"
BOOT_GB="${BOOT_GB:-50}"                     # 무료 블록 스토리지 합계 200GB
DISPLAY_NAME="${DISPLAY_NAME:-a1-free}"
OS_NAME="${OS_NAME:-Canonical Ubuntu}"       # 또는 "Oracle Linux"
OS_VERSION="${OS_VERSION:-24.04}"            # Oracle Linux면 예: 9
INTERVAL="${INTERVAL:-90}"                   # 기본(최소) 시도 간격(초). 이 계정은 60~75초면 429(요청 과다)가 났다
COMPARTMENT_ID="${COMPARTMENT_ID:-}"         # 비우면 루트(테넌시) 컴파트먼트
SUBNET_ID="${SUBNET_ID:-}"                   # 비우면 공인 IP 가능한 첫 서브넷 자동 선택
IMAGE_ID="${IMAGE_ID:-}"                     # 비우면 OS_NAME/OS_VERSION 최신 이미지 자동 선택
SSH_KEY="${SSH_KEY:-}"                       # 공개키 경로. 비우면 ~/.ssh 에서 찾거나 새로 만든다
if [ "$(uname)" = Darwin ]; then DEFAULT_LOG="$HOME/Library/Logs/Seatwatch/seatwatch.log"; else DEFAULT_LOG="$HOME/seatwatch/seatwatch.log"; fi
LOG_FILE="${LOG_FILE:-$DEFAULT_LOG}"
JSON="${SEATWATCH_JSON:-0}"
# 클라우드 러너(OCI 인스턴스)에서 돌릴 때: OCI_AUTH=instance_principal TENANCY_ID=ocid1.tenancy...
OCI_AUTH="${OCI_AUTH:-}"
TENANCY_ID="${TENANCY_ID:-}"
NTFY_TOPIC="${NTFY_TOPIC:-}"                 # 설정하면 확보/중단 시 ntfy.sh/<토픽> 으로 폰 푸시
# ================================================

export SUPPRESS_LABEL_WARNING=True
CONFIG_FILE="${OCI_CLI_CONFIG_FILE:-$HOME/.oci/config}"
CHECK_ONLY=0
[ "${1:-}" = "--check" ] && CHECK_ONLY=1
mkdir -p "$(dirname "$LOG_FILE")"

log() {
  local line; line="$(date '+%F %T') $*"
  printf '%s\n' "$line" >> "$LOG_FILE"
  if [ "$JSON" = 1 ]; then printf '%s\n' "$line" >&2; else printf '%s\n' "$line"; fi
}
# emit --arg type attempt --argjson n 3 ...  → {"type":"attempt","n":3,...,"ts":...}
emit()   { [ "$JSON" = 1 ] || return 0; jq -nc --argjson ts "$(date +%s)" "$@" '$ARGS.named'; }
notify() {
  if command -v osascript >/dev/null; then
    osascript -e "display notification \"$1\" with title \"Seatwatch\" sound name \"Glass\"" >/dev/null 2>&1 || true
  fi
  if [ -n "$NTFY_TOPIC" ]; then
    curl -fsS -m 10 -H "Title: Seatwatch" --data-binary "$1" "https://ntfy.sh/$NTFY_TOPIC" >/dev/null 2>&1 || true
  fi
}
die()    { log "중단: $*"; emit --arg type error --arg msg "$*"; notify "중단: $*"; exit 1; }

# ~/.oci/config 에서 현재 프로필의 키 값 읽기
cfg() {
  awk -v p="[$PROFILE]" -v k="$1" '
    $0 == p { inp = 1; next }
    /^\[/   { inp = 0 }
    inp {
      key = $0; sub(/[ \t]*=.*/, "", key)
      if (key == k) { val = $0; sub(/^[^=]*=[ \t]*/, "", val); print val; exit }
    }' "$CONFIG_FILE"
}

command -v oci >/dev/null || die "oci CLI가 없습니다 (brew install oci-cli)"
command -v jq  >/dev/null || die "jq가 없습니다"

USE_SESSION=0
if [ "$OCI_AUTH" = instance_principal ]; then
  # OCI 인스턴스 자체의 권한(동적 그룹 + 정책)으로 인증: 키 파일이 필요 없다
  TENANCY="$TENANCY_ID"
  [ -n "$TENANCY" ] || die "instance_principal 모드에는 TENANCY_ID 가 필요합니다"
  REGION="$(curl -fsS -m 5 -H 'Authorization: Bearer Oracle' http://169.254.169.254/opc/v2/instance/canonicalRegionName 2>/dev/null)"
  OCI=(oci --auth instance_principal)
  PROFILE="instance_principal"
else
  [ -f "$CONFIG_FILE" ]     || die "$CONFIG_FILE 이 없습니다"
  TENANCY="$(cfg tenancy)"
  REGION="$(cfg region)"
  [ -n "$TENANCY" ] || die "프로필 [$PROFILE] 을 $CONFIG_FILE 에서 찾지 못했습니다"
  OCI=(oci --profile "$PROFILE")
fi
COMPARTMENT_ID="${COMPARTMENT_ID:-$TENANCY}"

if [ "$OCI_AUTH" != instance_principal ] && [ -n "$(cfg security_token_file)" ]; then
  # `oci session authenticate` 로 만든 프로필: 토큰이 1시간마다 만료되므로 주기적으로 갱신
  OCI+=(--auth security_token)
  USE_SESSION=1
fi
LAST_REFRESH=$SECONDS

refresh_session() {
  [ "$USE_SESSION" = 1 ] || return 1
  if oci session refresh --profile "$PROFILE" >/dev/null 2>&1; then
    LAST_REFRESH=$SECONDS
    log "세션 토큰 갱신됨"
    return 0
  fi
  return 1
}

if [ "$USE_SESSION" = 1 ]; then
  REAUTH_HINT="다시 로그인하세요: oci session authenticate --profile-name $PROFILE --region $REGION"
elif [ "$OCI_AUTH" = instance_principal ]; then
  REAUTH_HINT="러너 인스턴스의 동적 그룹과 정책(seatwatch-runner)을 확인하세요"
else
  REAUTH_HINT="API 키 설정(~/.oci/config [$PROFILE])과 콘솔에 등록한 공개키를 확인하세요"
fi

# ---------- 인증 확인 ----------
if [ "$USE_SESSION" = 1 ]; then
  if ! oci session validate --profile "$PROFILE" >/dev/null 2>&1; then
    refresh_session || die "세션이 만료됐습니다. $REAUTH_HINT"
  fi
fi

# ---------- 자동 설정 ----------
# 네트워크·인증 문제로 실패하면 끝내지 않고 기다렸다가 다시 시도한다 (--check 에서만 바로 끝낸다)
SETUP_ERR=""
resolve_setup() {
  ADS=()
  while IFS= read -r ad; do [ -n "$ad" ] && ADS+=("$ad"); done < <(
    "${OCI[@]}" iam availability-domain list --compartment-id "$TENANCY" 2>/dev/null | jq -r '.data[].name'
  )
  [ "${#ADS[@]}" -gt 0 ] || { SETUP_ERR="가용 도메인 목록을 못 가져왔습니다. $REAUTH_HINT"; return 1; }

  if [ -z "$SUBNET_ID" ]; then
    SUBNET_ID="$("${OCI[@]}" network subnet list --compartment-id "$COMPARTMENT_ID" --all 2>/dev/null \
      | jq -r '[.data[] | select(."lifecycle-state" == "AVAILABLE" and ."prohibit-public-ip-on-vnic" == false)][0].id // empty')"
    [ -n "$SUBNET_ID" ] || { SETUP_ERR="공인 서브넷이 없습니다. 콘솔 > Networking > VCN > 'Start VCN Wizard' (인터넷 연결 포함)로 먼저 만드세요"; return 1; }
  fi

  if [ -z "$IMAGE_ID" ]; then
    IMAGE_ID="$("${OCI[@]}" compute image list --compartment-id "$COMPARTMENT_ID" \
        --operating-system "$OS_NAME" --operating-system-version "$OS_VERSION" --shape "$SHAPE" \
        --sort-by TIMECREATED --sort-order DESC --all 2>/dev/null \
      | jq -r --arg v "$OS_VERSION" '[.data[] | select(($v | test("Minimal")) or (."display-name" | test("Minimal") | not))][0].id // empty')"
    [ -n "$IMAGE_ID" ] || { SETUP_ERR="$OS_NAME $OS_VERSION ($SHAPE) 이미지를 못 찾았습니다. OS_VERSION 이나 IMAGE_ID 를 지정하세요"; return 1; }
  fi
  return 0
}
setup_wait=60
until resolve_setup; do
  [ "$CHECK_ONLY" = 1 ] && die "$SETUP_ERR"
  log "준비 실패: $SETUP_ERR → ${setup_wait}s 뒤 다시"
  emit --arg type attempt --arg code SETUP --arg msg "준비 실패 · ${setup_wait}초 뒤 다시"
  emit --arg type wait --argjson seconds "$setup_wait"
  sleep "$setup_wait"
  setup_wait=$((setup_wait * 2)); [ $setup_wait -gt 900 ] && setup_wait=900
done

if [ -z "$SSH_KEY" ]; then
  for k in "$HOME/.ssh/id_ed25519.pub" "$HOME/.ssh/id_rsa.pub" "$HOME/.ssh/id_ecdsa.pub" "$HOME/.ssh/oci_ed25519.pub"; do
    [ -f "$k" ] && { SSH_KEY="$k"; break; }
  done
fi
if [ -z "$SSH_KEY" ]; then
  SSH_KEY="$HOME/.ssh/oci_ed25519.pub"
  if [ "$CHECK_ONLY" = 0 ]; then
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    ssh-keygen -t ed25519 -N "" -C "oci-$DISPLAY_NAME" -f "${SSH_KEY%.pub}" >/dev/null || die "SSH 키 생성 실패"
    log "SSH 키를 새로 만들었습니다: ${SSH_KEY%.pub}"
  fi
fi

SSH_USER="ubuntu"; case "$OS_NAME" in *Oracle*) SSH_USER="opc" ;; esac

find_existing() {
  "${OCI[@]}" compute instance list --compartment-id "$COMPARTMENT_ID" --display-name "$DISPLAY_NAME" --all 2>/dev/null \
    | jq -r '[.data[] | select(."lifecycle-state" | test("TERMINAT") | not)][0].id // empty'
}

if [ "$JSON" = 1 ]; then
  emit --arg type config --arg region "$REGION" --arg ad "${ADS[0]}" --arg shape "$SHAPE" \
       --argjson ocpus "$OCPUS" --argjson memory "$MEMORY_GB" --arg os "$OS_NAME $OS_VERSION" \
       --arg name "$DISPLAY_NAME" --argjson interval "$INTERVAL" --arg profile "$PROFILE"
else
  cat <<EOF
프로필      : $PROFILE ($REGION)$([ "$USE_SESSION" = 1 ] && echo ', 세션 토큰 인증' || echo ', API 키 인증')
가용 도메인 : ${ADS[*]}
셰이프      : $SHAPE  (${OCPUS} OCPU / ${MEMORY_GB}GB, 부트 ${BOOT_GB}GB)
이미지      : $OS_NAME $OS_VERSION  $IMAGE_ID
서브넷      : $SUBNET_ID
SSH 공개키  : $SSH_KEY$([ -f "$SSH_KEY" ] || echo '  (실행 시 새로 생성)')
이름        : $DISPLAY_NAME
간격        : ${INTERVAL}s (+랜덤 0~14s)
로그        : $LOG_FILE
EOF
fi

# ---------- 성공 처리 ----------
# 인스턴스가 RUNNING 이 될 때까지 기다린 뒤 공인 IP를 알려준다.
report_instance() {
  local id="$1" vnic ip created
  "${OCI[@]}" compute instance get --instance-id "$id" --wait-for-state RUNNING --max-wait-seconds 900 >/dev/null 2>&1
  created="$("${OCI[@]}" compute instance get --instance-id "$id" 2>/dev/null | jq -r '.data."time-created" // empty')"
  vnic="$("${OCI[@]}" compute vnic-attachment list --compartment-id "$COMPARTMENT_ID" --instance-id "$id" 2>/dev/null | jq -r '.data[0]."vnic-id" // empty')"
  ip=""
  [ -n "$vnic" ] && ip="$("${OCI[@]}" network vnic get --vnic-id "$vnic" 2>/dev/null | jq -r '.data."public-ip" // empty')"
  log "공인 IP: ${ip:-확인 실패 (콘솔에서 확인)}"
  [ -n "$ip" ] && log "접속: ssh -i ${SSH_KEY%.pub} $SSH_USER@$ip"
  emit --arg type success --arg id "$id" --arg name "$DISPLAY_NAME" --arg ip "$ip" --arg user "$SSH_USER" \
       --arg key "${SSH_KEY%.pub}" --arg created "$created" --arg region "$REGION"
}

EXISTING="$(find_existing)"
if [ -n "$EXISTING" ]; then
  log "이미 '$DISPLAY_NAME' 인스턴스가 있습니다: $EXISTING"
  [ "$CHECK_ONLY" = 1 ] && exit 0
  report_instance "$EXISTING"
  exit 0
fi

[ "$CHECK_ONLY" = 1 ] && { echo "설정 확인 끝 (--check: 아무것도 만들지 않음)"; exit 0; }

on_success() {
  local id="$1"
  log "🎉 인스턴스 생성 성공: $id"
  emit --arg type launched --arg id "$id"
  notify "인스턴스를 잡았습니다! 부팅 중..."
  report_instance "$id"
  notify "서버가 켜졌습니다. Seatwatch에서 접속 정보를 확인하세요"
  say "Oracle instance ready" 2>/dev/null || true
}

# ---------- 재시도 루프 ----------
ERR_FILE="$(mktemp)"
SLEEP_PID=""
cleanup() { [ -n "$SLEEP_PID" ] && kill "$SLEEP_PID" 2>/dev/null; rm -f "$ERR_FILE"; }
trap 'cleanup; log "중단됨 (총 ${attempt:-0}회 시도)"; emit --arg type stopped; exit 130' INT TERM

# Flex 셰이프만 OCPU/메모리를 지정한다 (E2.1.Micro 같은 고정 셰이프에 넣으면 오류)
SHAPE_ARGS=()
case "$SHAPE" in
  *Flex) SHAPE_ARGS=(--shape-config "{\"ocpus\": $OCPUS, \"memoryInGBs\": $MEMORY_GB}") ;;
esac

attempt=0
wait_s=$INTERVAL
log "시작: ${#ADS[@]}개 가용 도메인, 기본 ${INTERVAL}s 간격 (429 를 받으면 늘리고, 정상 응답이면 천천히 줄임)"

# 간격 조절 (AIMD): 요청 과다(429)는 테넌시 전체에 걸리는 제한이라
#   - 429 를 받으면 간격을 2배로 (최대 15분)
#   - 정상 응답(자리 없음 등)이면 25% 씩만 줄여서 기본 간격으로 돌아간다 → 한도 근처에서 덜 출렁인다
# 끝내지 않고 계속 돈다: 성공했을 때만 종료하고, 그 밖의 오류는 기다렸다가 다시 시도한다.
while :; do
  hold=0   # 이번 라운드에 특별히 쉬어야 하는 시간(초). 0 이면 wait_s 를 쓴다
  for AD in "${ADS[@]}"; do
    attempt=$((attempt + 1))

    # 맥 앱이 띄운 경우: 앱이 죽어서 고아가 되면 스스로 끝낸다 (systemd 아래에서는 부모가 원래 1 이라 끈다)
    if [ "${SEATWATCH_PARENT_CHECK:-0}" = 1 ] && [ "$(ps -o ppid= -p $$ | tr -d ' ')" = 1 ]; then cleanup; exit 0; fi

    # 세션 토큰은 1시간 만료 → 45분마다 갱신 (최대 24시간까지만 갱신 가능)
    if [ "$USE_SESSION" = 1 ] && [ $((SECONDS - LAST_REFRESH)) -ge 2700 ]; then
      if ! refresh_session; then
        log "세션 갱신 실패(24시간 한도일 수 있음). $REAUTH_HINT → 10분 뒤 다시"
        emit --arg type attempt --arg code 401 --arg msg "세션 만료 · 다시 로그인 필요"
        hold=600; break
      fi
    fi

    # --no-retry: CLI 는 500/429 를 받으면 몰래 최대 7번까지 재시도해서 한 번 시도가 몇 분씩 걸린다.
    #             재시도 간격은 이 루프가 직접 관리한다.
    out="$("${OCI[@]}" --no-retry compute instance launch \
      --availability-domain "$AD" \
      --compartment-id "$COMPARTMENT_ID" \
      --shape "$SHAPE" \
      ${SHAPE_ARGS[@]+"${SHAPE_ARGS[@]}"} \
      --image-id "$IMAGE_ID" \
      --subnet-id "$SUBNET_ID" \
      --assign-public-ip true \
      --boot-volume-size-in-gbs "$BOOT_GB" \
      --display-name "$DISPLAY_NAME" \
      --ssh-authorized-keys-file "$SSH_KEY" 2>"$ERR_FILE")"
    rc=$?
    err="$(cat "$ERR_FILE")"

    if [ $rc -eq 0 ]; then
      id="$(printf '%s' "$out" | jq -r '.data.id // empty')"
      [ -n "$id" ] || id="$(find_existing)"
      on_success "$id"
      cleanup
      exit 0
    fi

    msg="$(printf '%s' "$err" | grep -o '"message": "[^"]*"' | head -1 | cut -d'"' -f4)"
    status="$(printf '%s' "$err" | grep -o '"status": [0-9]*' | head -1 | grep -o '[0-9]*$')"
    case "$err" in
      *"ut of host capacity"*|*"ut of capacity"*)
        wait_s=$((wait_s * 3 / 4)); [ $wait_s -lt "$INTERVAL" ] && wait_s=$INTERVAL
        log "#$attempt ${AD##*:} 자리 없음 (다음 간격 ${wait_s}s)"
        emit --arg type attempt --arg code "${status:-500}" --arg msg "Out of host capacity"
        ;;
      *TooManyRequests*|*'"status": 429'*)
        wait_s=$((wait_s * 2)); [ $wait_s -gt 900 ] && wait_s=900
        log "#$attempt 요청 과다(429) → 간격을 ${wait_s}s 로 늘림"
        emit --arg type attempt --arg code 429 --arg msg "요청 과다 · ${wait_s}초 쉬어감"
        break   # 같은 라운드의 다른 가용 도메인도 바로 쏘지 않는다
        ;;
      *NotAuthenticated*|*'"status": 401'*)
        if refresh_session; then
          emit --arg type attempt --arg code 401 --arg msg "인증 갱신함"
        else
          log "#$attempt 인증 실패. $REAUTH_HINT → 10분 뒤 다시"
          emit --arg type attempt --arg code 401 --arg msg "인증 실패 · 10분 뒤 다시"
          notify "인증 실패: $REAUTH_HINT"
          hold=600; break
        fi
        ;;
      *LimitExceeded*|*QuotaExceeded*)
        log "#$attempt 한도 초과: ${msg:-$err} → 30분 뒤 다시 (무료 한도를 이미 쓰고 있거나 OCPU/메모리를 줄여야 함)"
        emit --arg type attempt --arg code "${status:-400}" --arg msg "한도 초과 · 30분 뒤 다시"
        notify "한도 초과: 이미 쓰고 있는 서버가 있는지 확인하세요"
        hold=1800; break
        ;;
      *'"status": 5'*|*InternalError*|*"timed out"*|*"Connection"*)
        # 일반 5xx/네트워크 오류: 혹시 실제로는 만들어졌는지 확인해서 중복 생성을 막는다
        maybe="$(find_existing)"
        [ -n "$maybe" ] && { on_success "$maybe"; cleanup; exit 0; }
        log "#$attempt 일시 오류, 계속 재시도: ${msg:-$(printf '%s' "$err" | head -1)}"
        emit --arg type attempt --arg code "${status:-ERR}" --arg msg "일시 오류 · ${msg:-네트워크}"
        ;;
      *)
        log "#$attempt 예상하지 못한 오류: ${msg:-${err:-(오류 메시지 없음, 종료 코드 $rc)}} → 5분 뒤 다시"
        emit --arg type attempt --arg code "${status:-ERR}" --arg msg "${msg:-알 수 없는 오류} · 5분 뒤 다시"
        hold=300; break
        ;;
    esac
  done
  if [ "$hold" -gt 0 ]; then next=$hold; else next=$((wait_s + RANDOM % 15)); fi
  emit --arg type wait --argjson seconds "$next"
  # 백그라운드 sleep + wait: 일시정지(SIGTERM)가 오면 바로 깨어나도록
  sleep "$next" & SLEEP_PID=$!
  wait "$SLEEP_PID"; SLEEP_PID=""
done
