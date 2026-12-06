package ocisetup

import (
	"context"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/oracle/oci-go-sdk/v65/common"
	"github.com/oracle/oci-go-sdk/v65/identity"

	"seatwatch/engine/ocilogin"
)

// 실제 계정에 테스트용 러너 사용자·그룹·정책을 만들었다가 지운다.
//
//	SEATWATCH_LIVE_RUNNER=seatwatch go test ./ocisetup -run TestLiveRunnerUser -v
//
// 값은 ~/.oci/config 의 관리자 프로필 이름.
func TestLiveRunnerUser(t *testing.T) {
	profile := os.Getenv("SEATWATCH_LIVE_RUNNER")
	if profile == "" {
		t.Skip("SEATWATCH_LIVE_RUNNER 가 없어 건너뜀")
	}
	p := common.CustomProfileConfigProvider(os.Getenv("HOME")+"/.oci/config", profile)
	ten, _ := p.TenancyOCID()
	me, _ := p.UserOCID()
	id, err := identity.NewIdentityClientWithConfigurationProvider(p)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	r := &runner{prov: p, id: id, sess: &ocilogin.Session{Tenancy: ten, User: me}}
	suffix := time.Now().Format("0102150405")
	spec := appUser // 앱 사용자 정책(러너 정책 + 지표 읽기)으로 시험
	spec.user, spec.group = "seatwatch-test-"+suffix, "seatwatch-test-runners-"+suffix

	ids, err := r.limitedUser(ctx, spec)
	t.Logf("만들기: %+v err=%v", ids, err)
	defer cleanupRunner(t, ctx, r, ids)
	if err != nil {
		t.Fatal(err)
	}

	// 권한: API 키만
	u, err := id.GetUser(ctx, identity.GetUserRequest{UserId: &ids.UserOCID})
	if err != nil {
		t.Fatal(err)
	}
	c := u.Capabilities
	if !*c.CanUseApiKeys || *c.CanUseConsolePassword || *c.CanUseAuthTokens || *c.CanUseCustomerSecretKeys {
		t.Fatalf("권한: %+v", c)
	}
	// 그룹 멤버
	var g struct {
		Members []struct {
			Value string `json:"value"`
		} `json:"members"`
	}
	if err := r.scim(ctx, "GET", ids.Domain+"/admin/v1/Groups/"+ids.GroupID+"?attributes=members", nil, &g); err != nil {
		t.Fatal(err)
	}
	if len(g.Members) != 1 || g.Members[0].Value != ids.UserID {
		t.Fatalf("그룹 멤버: %+v", g.Members)
	}
	// 정책: 삭제 금지 문장 포함
	pol, err := id.GetPolicy(ctx, identity.GetPolicyRequest{PolicyId: &ids.PolicyID})
	if err != nil || !strings.Contains(strings.Join(pol.Statements, "\n"), "!= 'INSTANCE_DELETE'") {
		t.Fatalf("정책: %v %v", err, pol.Statements)
	}
	// 다시 돌려도 같은 것을 찾아 쓰는지 (중복 생성 없음)
	again, err := r.limitedUser(ctx, spec)
	if err != nil || again != ids {
		t.Fatalf("두 번째 실행: %+v %v", again, err)
	}
	t.Log("✓ 사용자·그룹·정책 생성 · API 키만 허용 · 그룹 가입 · 다시 실행해도 그대로")
}

func cleanupRunner(t *testing.T, ctx context.Context, r *runner, ids RunnerIDs) {
	if ids.PolicyID != "" {
		if _, err := r.id.DeletePolicy(ctx, identity.DeletePolicyRequest{PolicyId: &ids.PolicyID}); err != nil {
			t.Errorf("정책 지우기: %v", err)
		}
	}
	if ids.UserID != "" {
		if err := r.scim(ctx, "DELETE", ids.Domain+"/admin/v1/Users/"+ids.UserID+"?forceDelete=true", nil, nil); err != nil {
			t.Errorf("사용자 지우기: %v", err)
		}
	}
	if ids.GroupID != "" {
		if err := r.scim(ctx, "DELETE", ids.Domain+"/admin/v1/Groups/"+ids.GroupID+"?forceDelete=true", nil, nil); err != nil {
			t.Errorf("그룹 지우기: %v", err)
		}
	}
	t.Log("✓ 테스트 사용자·그룹·정책을 지웠어요")
}
