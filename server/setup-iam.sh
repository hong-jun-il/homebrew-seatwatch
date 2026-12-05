#!/usr/bin/env bash
# 맥에서 한 번 실행: 러너 인스턴스가 키 파일 없이(인스턴스 주체) 서버를 만들 수 있게 권한을 준다.
#   server/setup-iam.sh <러너 인스턴스 OCID>
# 만드는 것
#   - 동적 그룹 seatwatch-runner : 이 인스턴스 하나만 포함
#   - 정책 seatwatch-runner      : 그 그룹이 인스턴스 생성에 필요한 권한
set -euo pipefail
export SUPPRESS_LABEL_WARNING=True
RUNNER_ID="${1:?사용법: server/setup-iam.sh <러너 인스턴스 OCID>}"
PROFILE="${PROFILE:-seatwatch}"
NAME=seatwatch-runner
O=(oci --profile "$PROFILE")
TENANCY="$(awk -v p="[$PROFILE]" '$0==p{f=1;next}/^\[/{f=0}f&&/^tenancy/{sub(/^[^=]*=[ \t]*/,"");print}' ~/.oci/config)"
RULE="ALL {instance.id = '$RUNNER_ID'}"

# --- 동적 그룹 (identity domain 테넌시는 기본 도메인에 만든다)
DOMAIN_URL="$("${O[@]}" iam domain list --compartment-id "$TENANCY" --all 2>/dev/null \
  | jq -r '[.data[] | select(."display-name" == "Default")][0].url // empty')"
if [ -n "$DOMAIN_URL" ]; then
  EXISTING="$("${O[@]}" identity-domains dynamic-resource-groups list --endpoint "$DOMAIN_URL" \
    --filter "displayName eq \"$NAME\"" --all 2>/dev/null | jq -r '.data.resources[0].id // empty')"
  if [ -n "$EXISTING" ]; then
    echo "동적 그룹 이미 있음: $NAME → 규칙을 갱신합니다"
    "${O[@]}" identity-domains dynamic-resource-group put --endpoint "$DOMAIN_URL" \
      --dynamic-resource-group-id "$EXISTING" --display-name "$NAME" --matching-rule "$RULE" \
      --schemas '["urn:ietf:params:scim:schemas:oracle:idcs:DynamicResourceGroup"]' --force >/dev/null
  else
    "${O[@]}" identity-domains dynamic-resource-group create --endpoint "$DOMAIN_URL" \
      --display-name "$NAME" --description "Seatwatch runner instance" --matching-rule "$RULE" \
      --schemas '["urn:ietf:params:scim:schemas:oracle:idcs:DynamicResourceGroup"]' >/dev/null
    echo "동적 그룹 생성: $NAME"
  fi
else
  # identity domain 이 없는 옛 테넌시
  if "${O[@]}" iam dynamic-group list --compartment-id "$TENANCY" --all 2>/dev/null | jq -e --arg n "$NAME" '.data[] | select(.name == $n)' >/dev/null; then
    echo "동적 그룹 이미 있음: $NAME"
  else
    "${O[@]}" iam dynamic-group create --compartment-id "$TENANCY" --name "$NAME" \
      --description "Seatwatch runner instance" --matching-rule "$RULE" >/dev/null
    echo "동적 그룹 생성: $NAME"
  fi
fi

# --- 정책
STATEMENTS='[
  "Allow dynamic-group seatwatch-runner to manage instance-family in tenancy",
  "Allow dynamic-group seatwatch-runner to use volume-family in tenancy",
  "Allow dynamic-group seatwatch-runner to use virtual-network-family in tenancy",
  "Allow dynamic-group seatwatch-runner to inspect compartments in tenancy"
]'
POLICY_ID="$("${O[@]}" iam policy list --compartment-id "$TENANCY" --all 2>/dev/null | jq -r --arg n "$NAME" '[.data[] | select(.name == $n)][0].id // empty')"
if [ -n "$POLICY_ID" ]; then
  "${O[@]}" iam policy update --policy-id "$POLICY_ID" --statements "$STATEMENTS" --version-date "" --force >/dev/null
  echo "정책 갱신: $NAME"
else
  "${O[@]}" iam policy create --compartment-id "$TENANCY" --name "$NAME" \
    --description "Seatwatch runner: launch Always Free instances" --statements "$STATEMENTS" >/dev/null
  echo "정책 생성: $NAME"
fi
echo "완료. 권한이 적용되기까지 1~2분 걸릴 수 있습니다."
