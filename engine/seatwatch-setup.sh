#!/usr/bin/env bash
# Seatwatch 첫 설정 (앱의 "오라클 연결" 마법사가 실행한다. 터미널에서 직접 써도 된다)
# 오라클 API 키를 만들어 계정에 등록하고, ~/.oci/config 에 프로필을 만들고, 서버를 붙일 네트워크가 없으면 만든다.
# 사람이 할 일은 브라우저 로그인(+MFA) 한 번뿐이다.
#
#   seatwatch-setup.sh --region ap-chuncheon-1
#   seatwatch-setup.sh --region ap-singapore-2 --profile seatwatch --json
#
# 옵션
#   --region R      홈 리전 (필수. 이미 프로필이 있으면 생략 가능)
#   --profile P     만들 프로필 이름 (기본 seatwatch)
#   --config F      설정 파일 경로 (기본 ~/.oci/config). 테스트할 때 임시 파일을 주면 실제 설정을 안 건드린다
#   --key-dir D     키 파일을 둘 폴더 (기본: 설정 파일과 같은 폴더)
#   --no-network    네트워크(VCN)를 확인·생성하지 않는다
#   --no-wait       키 적용(수 분)을 기다리지 않고 끝낸다
#   --runner        원격 러너용 "서버 만들기 전용" 사용자(seatwatch-runner)·그룹·정책과 그 사용자의 API 키를 만든다
#                   (기본 프로필 seatwatch-runner, 리전은 [seatwatch] 프로필에서 가져온다)
#   --json          사람용 문장 대신 한 줄짜리 JSON 진행 상황을 stdout 에 쓴다 (앱이 읽음)
#                   {"type":"step","step":"login|region|user|key|profile|network|verify","state":"running|done|skip|error","msg":"…"}
#                   마지막 줄: {"type":"result","ok":true|false,"msg":"…","home":"<홈 리전>"}
set -euo pipefail

PROFILE="seatwatch"
REGION=""
CONFIG="${OCI_CLI_CONFIG_FILE:-$HOME/.oci/config}"
KEY_DIR=""
WAIT=1
NETWORK=1
JSON=0
RUNNER=0
PROFILE_SET=0
while [ $# -gt 0 ]; do
  case "$1" in
    --region)     REGION="$2"; shift 2 ;;
    --profile)    PROFILE="$2"; PROFILE_SET=1; shift 2 ;;
    --runner)     RUNNER=1; shift ;;
    --config)     CONFIG="$2"; shift 2 ;;
    --key-dir)    KEY_DIR="$2"; shift 2 ;;
    --no-wait)    WAIT=0; shift ;;
    --no-network) NETWORK=0; shift ;;
    --json)       JSON=1; shift ;;
    -h|--help)    sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "알 수 없는 옵션: $1" >&2; exit 2 ;;
  esac
done

export SUPPRESS_LABEL_WARNING=True
if [ "$RUNNER" = 1 ]; then
  [ "$PROFILE_SET" = 1 ] || PROFILE="seatwatch-runner"
  NETWORK=0
fi
KEY_DIR="${KEY_DIR:-$(dirname "$CONFIG")}"
KEY="$KEY_DIR/${PROFILE}_api_key.pem"
PUB="$KEY_DIR/${PROFILE}_api_key_public.pem"
SETUP="${PROFILE}-setup"                       # 키 등록에만 쓰는 임시 브라우저 세션 프로필
HOME_REGION=""

# ---------- 출력 ----------
jstr() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' '; }
# step <단계> <상태> <메시지>
step() {
  if [ "$JSON" = 1 ]; then
    printf '{"type":"step","step":"%s","state":"%s","msg":"%s"}\n' "$1" "$2" "$(jstr "$3")"
  else
    case "$2" in done) printf '✓ %s\n' "$3" ;; error) printf '✗ %s\n' "$3" >&2 ;; *) printf '▸ %s\n' "$3" ;; esac
  fi
}
finish() { # finish <ok:true|false> <메시지>
  if [ "$JSON" = 1 ]; then
    printf '{"type":"result","ok":%s,"msg":"%s","home":"%s"}\n' "$1" "$(jstr "$2")" "$HOME_REGION"
  else
    [ "$1" = true ] && printf '✓ %s\n' "$2" || printf '✗ %s\n' "$2" >&2
  fi
  [ "$1" = true ] && exit 0 || exit 1
}
fail() { step "${CUR:-setup}" error "$1"; finish false "$1"; }

command -v oci >/dev/null     || { CUR=login; fail "oci CLI가 없습니다. 터미널에서 brew install oci-cli 로 설치해 주세요"; }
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
auth_ok() {
  if [ "$RUNNER" = 1 ]; then # 러너 사용자는 권한이 좁아서 가용 도메인 조회로 확인
    oci --config-file "$CONFIG" --profile "$PROFILE" iam availability-domain list --compartment-id "$(cfg "$PROFILE" tenancy)" >/dev/null 2>&1
  else
    oci --config-file "$CONFIG" --profile "$PROFILE" iam region-subscription list >/dev/null 2>&1
  fi
}
b64url_decode() {
  local s="$1"; s="${s//-/+}"; s="${s//_//}"
  while [ $(( ${#s} % 4 )) -ne 0 ]; do s="$s="; done
  printf '%s' "$s" | base64 -D 2>/dev/null || printf '%s' "$s" | base64 -d
}

# ---------- 0. 이미 설정돼 있으면 확인만 ----------
if has_profile "$PROFILE"; then
  CUR=verify
  step verify running "[$PROFILE] 프로필이 이미 있어요. 인증을 확인하고 있어요"
  if auth_ok; then
    HOME_REGION="$(cfg "$PROFILE" region)"
    step verify done "이미 연결돼 있어요"
    finish true "이미 연결돼 있어요"
  fi
  fail "[$PROFILE] 프로필은 있지만 인증이 안 돼요. 키를 방금 등록했다면 몇 분 뒤 다시 확인하세요"
fi
if [ "$RUNNER" = 1 ] && [ -z "$REGION" ]; then REGION="$(cfg seatwatch region)"; fi
[ -n "$REGION" ] || { CUR=region; fail "홈 리전을 골라 주세요"; }
[ -e "$KEY" ] && { CUR=key; fail "키 파일이 이미 있어요: $KEY (덮어쓰지 않아요)"; }

mkdir -p "$(dirname "$CONFIG")" "$KEY_DIR"
[ -f "$CONFIG" ] || { touch "$CONFIG"; chmod 600 "$CONFIG"; }

# ---------- 1. 브라우저 로그인 (사람이 하는 유일한 단계) ----------
CUR=login
step login running "브라우저가 열리면 오라클 클라우드에 로그인하세요"
remove_profile "$SETUP"
oci session authenticate --region "$REGION" --profile-name "$SETUP" --config-location "$CONFIG" >/dev/null 2>&1 \
  || fail "로그인하지 못했어요. 이전 로그인 창이 8181 포트를 쓰고 있다면 그 창을 닫고 다시 시도하세요"
trap 'remove_profile "$SETUP"' EXIT

TENANCY="$(cfg "$SETUP" tenancy)"
TOKEN_FILE="$(cfg "$SETUP" security_token_file)"
[ -n "$TENANCY" ] && [ -f "$TOKEN_FILE" ] || fail "로그인 정보를 찾지 못했어요"
# 세션 토큰(JWT)의 sub 가 내 사용자 OCID
USER_ID="$(b64url_decode "$(cut -d. -f2 "$TOKEN_FILE")" | jq -r '.sub // empty')"
case "$USER_ID" in ocid1.user.*) ;; *) fail "사용자 ID를 확인하지 못했어요" ;; esac
S=(oci --config-file "$CONFIG" --profile "$SETUP" --auth security_token)
step login done "로그인했어요"

# ---------- 2. 홈 리전 확인 (무료 서버는 홈 리전에서만 만들 수 있다) ----------
CUR=region
step region running "홈 리전을 확인하고 있어요"
HOME_REGION="$("${S[@]}" iam region-subscription list --tenancy-id "$TENANCY" 2>/dev/null \
  | jq -r '[.data[]? | select(."is-home-region" == true)][0]."region-name" // empty')"
if [ -n "$HOME_REGION" ] && [ "$HOME_REGION" != "$REGION" ]; then
  fail "이 계정의 홈 리전은 $HOME_REGION 이에요. 무료 서버는 홈 리전에서만 만들 수 있으니 리전을 바꿔서 다시 시도하세요"
fi
step region done "홈 리전 ${HOME_REGION:-$REGION}"

# ---------- 2-1. (러너 모드) 서버 만들기 전용 사용자·그룹·정책 ----------
if [ "$RUNNER" = 1 ]; then
  CUR=user
  step user running "러너 전용 사용자를 준비하고 있어요"
  RNAME=seatwatch-runner
  GNAME=seatwatch-runners
  URL="$("${S[@]}" iam domain list --compartment-id "$TENANCY" --all 2>/dev/null | jq -r '[.data[]? | select(."display-name"=="Default")][0].url // empty')"
  [ -n "$URL" ] || fail "계정의 기본 ID 도메인을 찾지 못했어요"
  raw() { "${S[@]}" raw-request --http-method "$1" --target-uri "$URL$2" ${3:+--request-body "$3"} 2>/dev/null; }

  # 그룹
  GID_="$(raw GET "/admin/v1/Groups?filter=displayName%20eq%20%22$GNAME%22&attributes=id" | jq -r '.data.Resources[0].id // empty')"
  if [ -z "$GID_" ]; then
    GID_="$(raw POST /admin/v1/Groups "$(jq -nc --arg n "$GNAME" '{schemas:["urn:ietf:params:scim:schemas:core:2.0:Group"],displayName:$n}')" | jq -r '.data.id // empty')"
    [ -n "$GID_" ] || fail "그룹을 만들지 못했어요 (계정 관리자 권한이 필요해요)"
  fi
  # 정책: 서버 만들기·디스크·네트워크 사용만. 인스턴스 삭제는 막는다
  if ! "${S[@]}" iam policy list --compartment-id "$TENANCY" --all 2>/dev/null | jq -e --arg n "$GNAME" '.data[]? | select(.name==$n)' >/dev/null; then
    ST="$(jq -nc --arg g "$GNAME" '[
      "Allow group \($g) to manage instance-family in tenancy where request.permission != '"'"'INSTANCE_DELETE'"'"'",
      "Allow group \($g) to use volume-family in tenancy",
      "Allow group \($g) to use virtual-network-family in tenancy",
      "Allow group \($g) to inspect compartments in tenancy"]')"
    "${S[@]}" iam policy create --compartment-id "$TENANCY" --name "$GNAME" \
      --description "Seatwatch runner: launch Always Free instances (no delete)" --statements "$ST" >/dev/null 2>&1 \
      || fail "정책을 만들지 못했어요 (계정 관리자 권한이 필요해요)"
  fi
  # 사용자 (이 계정은 기본 이메일이 필수라 로그인한 본인 이메일을 쓴다)
  RU="$(raw GET "/admin/v1/Users?filter=userName%20eq%20%22$RNAME%22&attributes=id,ocid" | jq -c '.data.Resources[0] // empty')"
  if [ -z "$RU" ]; then
    EMAIL="$("${S[@]}" iam user get --user-id "$USER_ID" 2>/dev/null | jq -r '.data.email // empty')"
    BODY="$(jq -nc --arg n "$RNAME" --arg e "$EMAIL" '{schemas:["urn:ietf:params:scim:schemas:core:2.0:User"],userName:$n,
      name:{givenName:"Seatwatch",familyName:"Runner"},description:"Seatwatch runner - API key only, launch instances"}
      + (if $e == "" then {} else {emails:[{value:$e,type:"work",primary:true}]} end)')"
    RU="$(raw POST /admin/v1/Users "$BODY" | jq -c 'if .data.id then {id:.data.id, ocid:.data.ocid} else empty end')"
    [ -n "$RU" ] || fail "러너 전용 사용자를 만들지 못했어요"
  fi
  RUID="$(printf '%s' "$RU" | jq -r .id)"
  RUOCID="$(printf '%s' "$RU" | jq -r .ocid)"
  # 그룹에 넣기 (이미 있으면 무시)
  raw PATCH "/admin/v1/Groups/$GID_" "$(jq -nc --arg id "$RUID" '{schemas:["urn:ietf:params:scim:api:messages:2.0:PatchOp"],Operations:[{op:"add",path:"members",value:[{value:$id,type:"User"}]}]}')" >/dev/null || true
  # API 키만 쓰고 콘솔 로그인 등은 끈다
  "${S[@]}" iam user update-user-capabilities --user-id "$RUOCID" --can-use-api-keys true --can-use-console-password false \
    --can-use-auth-tokens false --can-use-customer-secret-keys false --can-use-smtp-credentials false \
    --can-use-db-credentials false --can-use-o-auth2-client-credentials false >/dev/null 2>&1 \
    || fail "러너 사용자 권한을 설정하지 못했어요"
  USER_ID="$RUOCID" # 아래 키 만들기·프로필은 러너 사용자 기준
  step user done "러너 전용 사용자를 준비했어요 (서버 만들기만 가능, 삭제 불가)"
fi

# ---------- 3. 키 만들기 + 등록 (사용자당 최대 3개) ----------
CUR=key
step key running "API 키를 만들어 등록하고 있어요"
COUNT="$("${S[@]}" iam user api-key list --user-id "$USER_ID" 2>/dev/null | jq '[.data[]? | select(."lifecycle-state"=="ACTIVE")] | length')"
[ "${COUNT:-0}" -lt 3 ] || fail "API 키가 이미 3개라 더 등록할 수 없어요. 콘솔 > 내 프로필 > API 키에서 안 쓰는 키를 지우고 다시 시도하세요"
( umask 077; openssl genrsa -out "$KEY" 2048 2>/dev/null )
chmod 600 "$KEY"
openssl rsa -pubout -in "$KEY" -out "$PUB" 2>/dev/null
FP="$("${S[@]}" iam user api-key upload --user-id "$USER_ID" --key-file "$PUB" 2>/dev/null | jq -r '.data.fingerprint // empty')" || true
if [ -z "$FP" ]; then
  rm -f "$KEY" "$PUB"
  fail "공개키를 등록하지 못했어요"
fi
step key done "API 키를 등록했어요 (지문 ${FP:0:11}…)"

# ---------- 4. 프로필 작성 ----------
CUR=profile
{
  printf '\n[%s]\n' "$PROFILE"
  printf 'user=%s\nfingerprint=%s\nkey_file=%s\ntenancy=%s\nregion=%s\n' "$USER_ID" "$FP" "$KEY" "$TENANCY" "$REGION"
} >> "$CONFIG"
chmod 600 "$CONFIG"
step profile done "$CONFIG 에 [$PROFILE] 프로필을 만들었어요"

# ---------- 5. 네트워크: 공인 서브넷이 없으면 만든다 (무료) ----------
CUR=network
if [ "$NETWORK" = 1 ]; then
  step network running "서버를 붙일 네트워크를 확인하고 있어요"
  SUBNET="$("${S[@]}" network subnet list --compartment-id "$TENANCY" --all 2>/dev/null \
    | jq -r '[.data[]? | select(."lifecycle-state"=="AVAILABLE" and ."prohibit-public-ip-on-vnic"==false)][0].id // empty')"
  if [ -n "$SUBNET" ]; then
    step network skip "이미 쓸 수 있는 네트워크가 있어요"
  else
    step network running "네트워크(VCN)를 만들고 있어요"
    VCN_JSON="$("${S[@]}" network vcn create --compartment-id "$TENANCY" --display-name seatwatch-vcn \
      --cidr-blocks '["10.0.0.0/16"]' --dns-label seatwatch --wait-for-state AVAILABLE 2>/dev/null)" \
      || fail "VCN 을 만들지 못했어요"
    VCN="$(printf '%s' "$VCN_JSON" | jq -r '.data.id')"
    RT="$(printf '%s' "$VCN_JSON" | jq -r '.data."default-route-table-id"')"
    SL="$(printf '%s' "$VCN_JSON" | jq -r '.data."default-security-list-id"')"
    IGW="$("${S[@]}" network internet-gateway create --compartment-id "$TENANCY" --vcn-id "$VCN" \
      --display-name seatwatch-igw --is-enabled true --wait-for-state AVAILABLE 2>/dev/null | jq -r '.data.id')" \
      || fail "인터넷 게이트웨이를 만들지 못했어요"
    "${S[@]}" network route-table update --rt-id "$RT" --force \
      --route-rules "[{\"destination\":\"0.0.0.0/0\",\"destinationType\":\"CIDR_BLOCK\",\"networkEntityId\":\"$IGW\"}]" \
      --wait-for-state AVAILABLE >/dev/null 2>&1 || fail "라우팅 규칙을 넣지 못했어요"
    "${S[@]}" network subnet create --compartment-id "$TENANCY" --vcn-id "$VCN" --display-name seatwatch-public \
      --cidr-block 10.0.0.0/24 --dns-label pub --prohibit-public-ip-on-vnic false \
      --route-table-id "$RT" --security-list-ids "[\"$SL\"]" --wait-for-state AVAILABLE >/dev/null 2>&1 \
      || fail "서브넷을 만들지 못했어요"
    step network done "네트워크를 만들었어요 (VCN·공인 서브넷, 무료)"
  fi
else
  step network skip "네트워크 확인을 건너뛰었어요"
fi

# ---------- 6. 키 적용 대기 ----------
CUR=verify
if [ "$WAIT" = 1 ]; then
  step verify running "키가 적용되기를 기다리고 있어요 (보통 1~10분)"
  for i in $(seq 1 45); do
    if auth_ok; then
      step verify done "새 키로 접속했어요"
      finish true "오라클 계정을 연결했어요"
    fi
    sleep 20
  done
  fail "15분이 지나도 키가 적용되지 않았어요. 잠시 뒤 다시 연결을 눌러 확인하세요"
fi
step verify skip "키 적용 확인을 건너뛰었어요"
finish true "설정을 마쳤어요 (키 적용까지 몇 분 걸릴 수 있어요)"
