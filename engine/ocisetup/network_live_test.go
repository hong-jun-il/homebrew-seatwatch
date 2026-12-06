package ocisetup

import (
	"context"
	"os"
	"testing"
	"time"

	"github.com/oracle/oci-go-sdk/v65/common"
	"github.com/oracle/oci-go-sdk/v65/core"
)

// 실제 계정에 테스트용 네트워크를 만들었다가 지운다 (무료 자원).
//
//	SEATWATCH_LIVE_NETWORK=seatwatch go test ./ocisetup -run TestLiveNetwork -v -timeout 15m
//
// 값은 ~/.oci/config 의 프로필 이름.
func TestLiveNetwork(t *testing.T) {
	profile := os.Getenv("SEATWATCH_LIVE_NETWORK")
	if profile == "" {
		t.Skip("SEATWATCH_LIVE_NETWORK 가 없어 건너뜀")
	}
	p := common.CustomProfileConfigProvider(os.Getenv("HOME")+"/.oci/config", profile)
	ten, err := p.TenancyOCID()
	if err != nil {
		t.Fatal(err)
	}
	vn, err := core.NewVirtualNetworkClientWithConfigurationProvider(p)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	prefix := "seatwatch-test-" + time.Now().Format("0102150405")

	start := time.Now()
	n, err := createNetwork(ctx, vn, ten, prefix)
	t.Logf("만들기 %s: %+v err=%v", time.Since(start).Round(time.Second), n, err)
	defer deleteNetwork(t, ctx, vn, n)
	if err != nil {
		t.Fatal(err)
	}

	// 만든 서브넷이 마법사의 "쓸 수 있는 네트워크" 조건(공인 IP 허용 + AVAILABLE)에 맞는지
	sn, err := vn.GetSubnet(ctx, core.GetSubnetRequest{SubnetId: &n.Subnet})
	if err != nil || sn.LifecycleState != core.SubnetLifecycleStateAvailable || *sn.ProhibitPublicIpOnVnic {
		t.Fatalf("서브넷 상태: %v %+v", err, sn.Subnet)
	}
	rt, err := vn.GetRouteTable(ctx, core.GetRouteTableRequest{RtId: &n.RouteTable})
	if err != nil || len(rt.RouteRules) != 1 || *rt.RouteRules[0].NetworkEntityId != n.IGW {
		t.Fatalf("경로 규칙: %v %+v", err, rt.RouteRules)
	}
	t.Log("✓ 서브넷 AVAILABLE · 공인 IP 허용 · 0.0.0.0/0 → 인터넷 게이트웨이")
}

// 만든 역순으로 지운다: 서브넷 → 경로 규칙 비우기 → 게이트웨이 → VCN
func deleteNetwork(t *testing.T, ctx context.Context, vn core.VirtualNetworkClient, n Network) {
	// get 이 404 이거나 TERMINATED 를 돌려주면 끝
	gone := func(get func() (terminated bool, err error)) {
		for i := 0; i < 60; i++ {
			done, err := get()
			if f, ok := common.IsServiceError(err); done || (ok && f.GetHTTPStatusCode() == 404) {
				return
			}
			time.Sleep(3 * time.Second)
		}
		t.Errorf("지워지기를 기다리다 시간 초과")
	}
	if n.Subnet != "" {
		if _, err := vn.DeleteSubnet(ctx, core.DeleteSubnetRequest{SubnetId: &n.Subnet}); err != nil {
			t.Errorf("서브넷 지우기: %v", err)
		}
		gone(func() (bool, error) {
			g, err := vn.GetSubnet(ctx, core.GetSubnetRequest{SubnetId: &n.Subnet})
			return err == nil && g.LifecycleState == core.SubnetLifecycleStateTerminated, err
		})
	}
	if n.RouteTable != "" {
		_, _ = vn.UpdateRouteTable(ctx, core.UpdateRouteTableRequest{RtId: &n.RouteTable, // 정리 단계: 실패해도 다음 삭제를 계속
			UpdateRouteTableDetails: core.UpdateRouteTableDetails{RouteRules: []core.RouteRule{}}})
	}
	if n.IGW != "" {
		if _, err := vn.DeleteInternetGateway(ctx, core.DeleteInternetGatewayRequest{IgId: &n.IGW}); err != nil {
			t.Errorf("게이트웨이 지우기: %v", err)
		}
		gone(func() (bool, error) {
			g, err := vn.GetInternetGateway(ctx, core.GetInternetGatewayRequest{IgId: &n.IGW})
			return err == nil && g.LifecycleState == core.InternetGatewayLifecycleStateTerminated, err
		})
	}
	if n.VCN != "" {
		if _, err := vn.DeleteVcn(ctx, core.DeleteVcnRequest{VcnId: &n.VCN}); err != nil {
			t.Errorf("VCN 지우기: %v", err)
		}
		gone(func() (bool, error) {
			g, err := vn.GetVcn(ctx, core.GetVcnRequest{VcnId: &n.VCN})
			return err == nil && g.LifecycleState == core.VcnLifecycleStateTerminated, err
		})
		t.Log("✓ 테스트 네트워크를 모두 지웠어요")
	}
}
