// seatwatch-login: oci-cli 없이 브라우저 로그인이 되는지 확인하는 시험용 명령.
// 로그인한 뒤 읽기 전용 API(홈 리전, 내 사용자 정보, 내 API 키 수)만 불러서 세션이 진짜로 동작하는지 본다. 아무것도 만들지 않는다.
//
//	go run ./cmd/seatwatch-login --region ap-singapore-2
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/oracle/oci-go-sdk/v65/identity"
	"seatwatch/engine/ocilogin"
)

func main() {
	region := flag.String("region", "", "홈 리전 (예: ap-singapore-2)")
	flag.Parse()
	ctx := context.Background()

	fmt.Println("▸ 브라우저가 열리면 오라클 클라우드에 로그인하세요")
	s, err := ocilogin.Login(ctx, ocilogin.Options{Region: *region})
	if err != nil {
		fmt.Fprintln(os.Stderr, "✗ 로그인:", err)
		os.Exit(1)
	}
	fmt.Printf("✓ 로그인 · 사용자 %s… · 테넌시 %s… · 만료 %s\n", short(s.User), short(s.Tenancy), s.Expires.Format("15:04"))

	p, cleanup, err := s.Provider()
	if err != nil {
		fmt.Fprintln(os.Stderr, "✗ SDK 공급자:", err)
		os.Exit(1)
	}
	defer cleanup()
	id, err := identity.NewIdentityClientWithConfigurationProvider(p)
	if err != nil {
		fmt.Fprintln(os.Stderr, "✗ IAM 클라이언트:", err)
		os.Exit(1)
	}
	cctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()

	subs, err := id.ListRegionSubscriptions(cctx, identity.ListRegionSubscriptionsRequest{TenancyId: &s.Tenancy})
	if err != nil {
		fmt.Fprintln(os.Stderr, "✗ 홈 리전 조회:", err)
		os.Exit(1)
	}
	for _, r := range subs.Items {
		if r.IsHomeRegion != nil && *r.IsHomeRegion {
			fmt.Println("✓ 홈 리전:", *r.RegionName)
		}
	}
	u, err := id.GetUser(cctx, identity.GetUserRequest{UserId: &s.User})
	if err != nil {
		fmt.Fprintln(os.Stderr, "✗ 사용자 조회:", err)
		os.Exit(1)
	}
	email := ""
	if u.Email != nil {
		email = *u.Email
	}
	fmt.Printf("✓ 내 사용자: %s (이메일 %s)\n", deref(u.Name), mask(email))
	keys, err := id.ListApiKeys(cctx, identity.ListApiKeysRequest{UserId: &s.User})
	if err != nil {
		fmt.Fprintln(os.Stderr, "✗ API 키 조회:", err)
		os.Exit(1)
	}
	fmt.Printf("✓ 등록된 API 키: %d개 (최대 3개)\n", len(keys.Items))
	fmt.Println("✓ oci-cli 없이 로그인과 API 호출이 됐어요")
}

func short(s string) string {
	if len(s) > 24 {
		return s[:24]
	}
	return s
}
func deref(p *string) string {
	if p == nil {
		return ""
	}
	return *p
}
func mask(e string) string {
	at := strings.Index(e, "@")
	if at <= 2 {
		return e
	}
	return e[:2] + strings.Repeat("*", at-2) + e[at:]
}
