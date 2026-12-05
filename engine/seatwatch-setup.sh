#!/usr/bin/env bash
# Seatwatch 첫 설정: 오라클 API 키를 만들어 계정에 등록하고 ~/.oci/config 에 프로필을 만든다.
# 사람이 할 일은 브라우저 로그인(+MFA) 한 번뿐이다.
#
#   seatwatch-setup.sh --region ap-chuncheon-1
#   seatwatch-setup.sh --region ap-singapore-2 --profile seatwatch
#
# 옵션
#   --region R      지역 (필수. 이미 프로필이 있으면 생략 가능)
#   --profile P     만들 프로필 이름 (기본 seatwatch)
#   --config F      설정 파일 경로 (기본 ~/.oci/config). 테스트할 때 임시 파일을 주면 실제 설정을 안 건드린다
#   --key-dir D     키 파일을 둘 폴더 (기본: 설정 파일과 같은 폴더)
#   --no-wait       키 적용(수 분)을 기다리지 않고 끝낸다
set -euo pipefail

PROFILE="seatwatch"
REGION=""
CONFIG="${OCI_CLI_CONFIG_FILE:-$HOME/.oci/config}"
KEY_DIR=""
WAIT=1
while [ $# -gt 0 ]; do
  case "$1" in
    --region)  REGION="$2"; shift 2 ;;
    --profile) PROFILE="$2"; shift 2 ;;
    --config)  CONFIG="$2"; shift 2 ;;
    --key-dir) KEY_DIR="$2"; shift 2 ;;
    --no-wait) WAIT=0; shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "알 수 없는 옵션: $1" >&2; exit 2 ;;
  esac
done

export SUPPRESS_LABEL_WARNING=True
KEY_DIR="${KEY_DIR:-$(dirname "$CONFIG")}"
KEY="$KEY_DIR/${PROFILE}_api_key.pem"
PUB="$KEY_DIR/${PROFILE}_api_key_public.pem"
SETUP="${PROFILE}-setup"                       # 키 등록에만 쓰는 임시 브라우저 세션 프로필

say()  { printf '▸ %s\n' "$*"; }
fail() { printf '✗ %s\n' "$*" >&2; exit 1; }

command -v oci >/dev/null     || fail "oci CLI가 없습니다: brew install oci-cli"
command -v openssl >/dev/null || fail "openssl 이 없습니다"
command -v jq >/dev/null      || fail "jq 가 없습니다: brew install jq"

# 설정 파일에서 [프로필] 의 키 값 읽기
cfg() {
  [ -f "$CONFIG" ] || return 0
  awk -v p="[$1]" -v k="$2" '
    $0 == p { inp = 1; next }
    /^\[/   { inp = 0 }
    inp { key = $0; sub(/[ \t]*=.*/, "", key)
          if (key == k) { val = $0; sub(/^[^=]*=[ \t]*/, "", val); print val; exit } }' "$CONFIG"
}
has_profile() { [ -f "$CONFIG" ] && grep -q "^\[$1\]\$" "$CONFIG"; }
remove_profile() {
  [ -f "$CONFIG" ] || return 0
  awk -v p="[$1]" '$0 == p { skip = 1; next } /^\[/ { skip = 0 } !skip' "$CONFIG" > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"
  chmod 600 "$CONFIG"
}
auth_ok() { oci --config-file "$CONFIG" --profile "$PROFILE" iam region-subscription list >/dev/null 2>&1; }
b64url_decode() {
  local s="$1"; s="${s//-/+}"; s="${s//_//}"
  while [ $(( ${#s} % 4 )) -ne 0 ]; do s="$s="; done
  printf '%s' "$s" | base64 -D 2>/dev/null || printf '%s' "$s" | base64 -d
}

# ---------- 0. 이미 설정돼 있으면 확인만 ----------
if has_profile "$PROFILE"; then
  say "[$PROFILE] 프로필이 이미 있습니다. 인증을 확인합니다…"
  if auth_ok; then say "✓ 이미 설정이 끝나 있습니다."; exit 0; fi
  fail "[$PROFILE] 프로필은 있지만 인증이 안 됩니다. 키를 방금 등록했다면 몇 분 뒤 다시 확인하세요. 새로 만들려면 --profile 로 다른 이름을 주세요."
fi
[ -e "$KEY" ] && fail "키 파일이 이미 있습니다: $KEY (덮어쓰지 않습니다)"
[ -n "$REGION" ] || fail "--region 이 필요합니다 (예: --region ap-chuncheon-1)"

mkdir -p "$(dirname "$CONFIG")" "$KEY_DIR"
[ -f "$CONFIG" ] || { touch "$CONFIG"; chmod 600 "$CONFIG"; }

# ---------- 1. 브라우저 로그인 (사람이 하는 유일한 단계) ----------
say "브라우저가 열리면 오라클 클라우드에 로그인하세요 (지역: $REGION)"
remove_profile "$SETUP"
oci session authenticate --region "$REGION" --profile-name "$SETUP" --config-location "$CONFIG" >/dev/null \
  || fail "로그인에 실패했습니다. 8181 포트를 다른 로그인 창이 쓰고 있다면 그 창을 먼저 끄세요."
trap 'remove_profile "$SETUP"' EXIT

TENANCY="$(cfg "$SETUP" tenancy)"
TOKEN_FILE="$(cfg "$SETUP" security_token_file)"
[ -n "$TENANCY" ] && [ -f "$TOKEN_FILE" ] || fail "로그인 정보를 찾지 못했습니다"
# 세션 토큰(JWT)의 sub 가 내 사용자 OCID
USER_ID="$(b64url_decode "$(cut -d. -f2 "$TOKEN_FILE")" | jq -r '.sub // empty')"
case "$USER_ID" in ocid1.user.*) ;; *) fail "사용자 ID를 확인하지 못했습니다" ;; esac
S=(oci --config-file "$CONFIG" --profile "$SETUP" --auth security_token)
say "✓ 로그인 완료"

# ---------- 2. 키 개수 확인 (사용자당 최대 3개) ----------
COUNT="$("${S[@]}" iam user api-key list --user-id "$USER_ID" 2>/dev/null | jq '[.data[]? | select(."lifecycle-state"=="ACTIVE")] | length')"
[ "${COUNT:-0}" -lt 3 ] || fail "API 키가 이미 3개라 더 등록할 수 없습니다. 콘솔 > 내 프로필 > API 키에서 안 쓰는 키를 지우고 다시 실행하세요."

# ---------- 3. 키 만들기 + 등록 ----------
( umask 077; openssl genrsa -out "$KEY" 2048 2>/dev/null )
chmod 600 "$KEY"
openssl rsa -pubout -in "$KEY" -out "$PUB" 2>/dev/null
FP="$("${S[@]}" iam user api-key upload --user-id "$USER_ID" --key-file "$PUB" 2>/dev/null | jq -r '.data.fingerprint // empty')" \
  || true
if [ -z "$FP" ]; then
  rm -f "$KEY" "$PUB"
  fail "공개키 등록에 실패했습니다"
fi
say "✓ API 키 등록 (지문 $FP)"

# ---------- 4. 프로필 작성 ----------
{
  printf '\n[%s]\n' "$PROFILE"
  printf 'user=%s\nfingerprint=%s\nkey_file=%s\ntenancy=%s\nregion=%s\n' "$USER_ID" "$FP" "$KEY" "$TENANCY" "$REGION"
} >> "$CONFIG"
chmod 600 "$CONFIG"
say "✓ $CONFIG 에 [$PROFILE] 프로필을 추가했습니다"

# ---------- 5. 적용 대기 ----------
if [ "$WAIT" = 1 ]; then
  say "키가 적용되기를 기다립니다 (보통 1~10분)…"
  for i in $(seq 1 40); do
    if auth_ok; then say "✓ 설정 끝! Seatwatch 설정의 CLI 프로필을 '$PROFILE' 로 두면 됩니다."; exit 0; fi
    sleep 20
  done
  fail "15분이 지나도 키가 적용되지 않았습니다. 나중에 같은 명령으로 다시 확인하세요."
fi
say "설정 끝 (키 적용까지 몇 분 걸릴 수 있습니다)"
