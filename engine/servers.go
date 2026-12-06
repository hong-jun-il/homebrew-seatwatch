package main

// 앱 메인 화면의 "서버 목록"(시안 2a)과 "서버 지키기"(시안 8a)에 쓰는 일회성 조회.
//
//	seatwatch-engine --servers          계정의 서버 목록과 플랜(Always Free / PAYG)을 JSON 한 줄로
//	seatwatch-engine --metrics <ID>     그 서버의 최근 7일 CPU·네트워크·메모리 사용률을 JSON 한 줄로
//
// 오라클은 Always Free 서버가 7일 동안 CPU(상위 5% 구간)·네트워크·메모리(A1만)가 모두 20% 미만이면
// 놀고 있다고 보고 회수할 수 있다. --metrics 는 그 기준을 앱에서 미리 보여 주려고 모니터링 지표를 모은다.

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"sort"
	"strings"
	"time"

	"github.com/oracle/oci-go-sdk/v65/common"
	"github.com/oracle/oci-go-sdk/v65/core"
	"github.com/oracle/oci-go-sdk/v65/identity"
	"github.com/oracle/oci-go-sdk/v65/monitoring"
	"github.com/oracle/oci-go-sdk/v65/ospgateway"
)

type serverInfo struct {
	ID      string  `json:"id"`
	Name    string  `json:"name"`
	Shape   string  `json:"shape"`
	OCPUs   float64 `json:"ocpus"`
	Memory  float64 `json:"memory"`
	State   string  `json:"state"`
	IP      string  `json:"ip,omitempty"`
	Created string  `json:"created,omitempty"`
	AD      string  `json:"ad,omitempty"`
}

type serversOut struct {
	Region  string       `json:"region"`
	Plan    string       `json:"plan,omitempty"`    // FREE_TIER, PAYG … (못 읽으면 비움)
	Upgrade string       `json:"upgrade,omitempty"` // SUBMITTED, UPGRADED …
	Servers []serverInfo `json:"servers"`
}

// 하루치 값. 지표가 없는 날은 nil.
type dayMetric struct {
	Day string   `json:"day"` // 2026-12-06 (로컬 날짜)
	CPU *float64 `json:"cpu"`
	Net *float64 `json:"net"`
	Mem *float64 `json:"mem"`
}

type metricsOut struct {
	ID      string      `json:"id"`
	Shape   string      `json:"shape"`
	CPU     *float64    `json:"cpu"` // 7일 전체 상위 5% 구간 (%)
	Net     *float64    `json:"net"` // 7일 평균, 대역폭 대비 (%)
	Mem     *float64    `json:"mem"` // 7일 평균 (%)
	Days    []dayMetric `json:"days"`
	Hours   int         `json:"hours"` // 지표가 있는 시간 수 (새 서버면 작다)
	Updated string      `json:"updated"`
}

// oneShot 은 조회용 클라이언트 묶음. 엔진 본체의 Setup(서브넷·이미지 찾기)은 거치지 않는다.
type oneShot struct {
	e       *Engine
	p       common.ConfigurationProvider
	compute core.ComputeClient
	vnet    core.VirtualNetworkClient
}

func newOneShot(e *Engine) (*oneShot, error) {
	p, err := e.provider()
	if err != nil {
		return nil, err
	}
	if e.tenancy, err = p.TenancyOCID(); err != nil || e.tenancy == "" {
		if e.cfg.TenancyID == "" {
			return nil, fmt.Errorf("테넌시 ID를 알 수 없습니다: %v", err)
		}
		e.tenancy = e.cfg.TenancyID
	}
	if e.region, err = p.Region(); err != nil {
		return nil, fmt.Errorf("지역을 알 수 없습니다: %v", err)
	}
	if e.cfg.CompartmentID == "" {
		e.cfg.CompartmentID = e.tenancy
	}
	o := &oneShot{e: e, p: p}
	if o.compute, err = core.NewComputeClientWithConfigurationProvider(p); err != nil {
		return nil, err
	}
	if o.vnet, err = core.NewVirtualNetworkClientWithConfigurationProvider(p); err != nil {
		return nil, err
	}
	return o, nil
}

func f32(v *float32) float64 {
	if v == nil {
		return 0
	}
	return float64(*v)
}

func (o *oneShot) servers(ctx context.Context) (serversOut, error) {
	out := serversOut{Region: o.e.region, Servers: []serverInfo{}}
	var page *string
	for {
		r, err := o.compute.ListInstances(ctx, core.ListInstancesRequest{CompartmentId: &o.e.cfg.CompartmentID, Page: page})
		if err != nil {
			return out, fmt.Errorf("서버 목록을 못 가져왔습니다: %v", err)
		}
		for _, in := range r.Items {
			st := in.LifecycleState
			if st == core.InstanceLifecycleStateTerminated || st == core.InstanceLifecycleStateTerminating {
				continue
			}
			s := serverInfo{ID: *in.Id, Shape: deref(in.Shape), State: string(st), AD: deref(in.AvailabilityDomain), Name: deref(in.DisplayName)}
			if in.ShapeConfig != nil {
				s.OCPUs, s.Memory = f32(in.ShapeConfig.Ocpus), f32(in.ShapeConfig.MemoryInGBs)
			}
			if in.TimeCreated != nil {
				s.Created = in.TimeCreated.Format(time.RFC3339)
			}
			s.IP = o.publicIP(ctx, *in.Id)
			out.Servers = append(out.Servers, s)
		}
		if r.OpcNextPage == nil {
			break
		}
		page = r.OpcNextPage
	}
	sort.Slice(out.Servers, func(i, j int) bool { return out.Servers[i].Created < out.Servers[j].Created })
	out.Plan, out.Upgrade = o.plan(ctx)
	return out, nil
}

func deref(s *string) string {
	if s == nil {
		return ""
	}
	return *s
}

func (o *oneShot) publicIP(ctx context.Context, id string) string {
	va, err := o.compute.ListVnicAttachments(ctx, core.ListVnicAttachmentsRequest{CompartmentId: &o.e.cfg.CompartmentID, InstanceId: &id})
	if err != nil || len(va.Items) == 0 || va.Items[0].VnicId == nil {
		return ""
	}
	v, err := o.vnet.GetVnic(ctx, core.GetVnicRequest{VnicId: va.Items[0].VnicId})
	if err != nil || v.PublicIp == nil {
		return ""
	}
	return *v.PublicIp
}

// plan 은 계정 플랜. 구독 조회는 홈 리전에만 있어서 홈 리전을 먼저 찾는다. 권한이 없으면 빈 값.
func (o *oneShot) plan(ctx context.Context) (plan, upgrade string) {
	home := o.e.region
	if ic, err := identity.NewIdentityClientWithConfigurationProvider(o.p); err == nil {
		if rs, err := ic.ListRegionSubscriptions(ctx, identity.ListRegionSubscriptionsRequest{TenancyId: &o.e.tenancy}); err == nil {
			for _, r := range rs.Items {
				if r.IsHomeRegion != nil && *r.IsHomeRegion && r.RegionName != nil {
					home = *r.RegionName
				}
			}
		}
	}
	sc, err := ospgateway.NewSubscriptionServiceClientWithConfigurationProvider(o.p)
	if err != nil {
		return "", ""
	}
	sc.SetRegion(home)
	r, err := sc.ListSubscriptions(ctx, ospgateway.ListSubscriptionsRequest{OspHomeRegion: &home, CompartmentId: &o.e.tenancy})
	if err != nil || len(r.Items) == 0 {
		return "", ""
	}
	return string(r.Items[0].PlanType), string(r.Items[0].UpgradeState)
}

// ---------- 회수 기준 지표 ----------

// 시간별 값 하나
type hourVal struct {
	t time.Time
	v float64
}

func (o *oneShot) query(ctx context.Context, mc monitoring.MonitoringClient, q string, start, end time.Time) ([]hourVal, error) {
	ns := "oci_computeagent"
	r, err := mc.SummarizeMetricsData(ctx, monitoring.SummarizeMetricsDataRequest{
		CompartmentId: &o.e.cfg.CompartmentID,
		SummarizeMetricsDataDetails: monitoring.SummarizeMetricsDataDetails{
			Namespace: &ns, Query: &q,
			StartTime: &common.SDKTime{Time: start}, EndTime: &common.SDKTime{Time: end},
		},
	})
	if err != nil {
		return nil, err
	}
	var vals []hourVal
	for _, m := range r.Items {
		for _, d := range m.AggregatedDatapoints {
			if d.Timestamp != nil && d.Value != nil {
				vals = append(vals, hourVal{d.Timestamp.Time, *d.Value})
			}
		}
	}
	sort.Slice(vals, func(i, j int) bool { return vals[i].t.Before(vals[j].t) })
	return vals, nil
}

// percentile 은 정렬해서 p 위치 값을 고른다 (nearest-rank).
func percentile(xs []float64, p float64) float64 {
	s := append([]float64(nil), xs...)
	sort.Float64s(s)
	i := int(math.Ceil(p*float64(len(s)))) - 1
	return s[max(0, min(i, len(s)-1))]
}

func mean(xs []float64) float64 {
	sum := 0.0
	for _, x := range xs {
		sum += x
	}
	return sum / float64(len(xs))
}

func round1(v float64) *float64 {
	r := math.Round(v*10) / 10
	return &r
}

// summarize 는 시간별 값을 7일 전체 값과 날짜별 값으로 접는다. 지표가 없으면 nil.
func summarize(vals []hourVal, days []string, agg func([]float64) float64) (*float64, map[string]*float64) {
	byDay := map[string][]float64{}
	var all []float64
	for _, v := range vals {
		d := v.t.Local().Format("2006-01-02")
		byDay[d] = append(byDay[d], v.v)
		all = append(all, v.v)
	}
	out := map[string]*float64{}
	for _, d := range days {
		if xs := byDay[d]; len(xs) > 0 {
			out[d] = round1(agg(xs))
		}
	}
	if len(all) == 0 {
		return nil, out
	}
	return round1(agg(all)), out
}

func (o *oneShot) metrics(ctx context.Context, id string, now time.Time) (metricsOut, error) {
	out := metricsOut{ID: id, Updated: now.Format(time.RFC3339), Days: []dayMetric{}}
	in, err := o.compute.GetInstance(ctx, core.GetInstanceRequest{InstanceId: &id})
	if err != nil {
		return out, fmt.Errorf("서버 정보를 못 가져왔습니다: %v", err)
	}
	out.Shape = deref(in.Shape)
	bwGbps := 0.0
	if in.ShapeConfig != nil {
		bwGbps = f32(in.ShapeConfig.NetworkingBandwidthInGbps)
	}
	if bwGbps <= 0 {
		bwGbps = 0.48 // E2.1.Micro 기본 대역폭
	}

	mc, err := monitoring.NewMonitoringClientWithConfigurationProvider(o.p)
	if err != nil {
		return out, err
	}
	start := now.Add(-7 * 24 * time.Hour).Truncate(time.Hour)
	days := make([]string, 7)
	for i := range days {
		days[i] = now.AddDate(0, 0, i-6).Format("2006-01-02")
	}
	sel := fmt.Sprintf(`{resourceId = "%s"}`, id)
	cpu, err := o.query(ctx, mc, "CpuUtilization[1h]"+sel+".percentile(0.95)", start, now)
	if err != nil {
		return out, fmt.Errorf("모니터링 지표를 못 가져왔습니다: %v", err)
	}
	mem, _ := o.query(ctx, mc, "MemoryUtilization[1h]"+sel+".mean()", start, now)
	netIn, _ := o.query(ctx, mc, "NetworksBytesIn[1h]"+sel+".rate()", start, now)
	netOut, _ := o.query(ctx, mc, "NetworksBytesOut[1h]"+sel+".rate()", start, now)

	// 네트워크: 시간마다 받은 쪽·보낸 쪽 중 큰 값(바이트/초)을 대역폭 대비 % 로
	outBy := map[time.Time]float64{}
	for _, v := range netOut {
		outBy[v.t] = v.v
	}
	var net []hourVal
	for _, v := range netIn {
		bps := max(v.v, outBy[v.t]) * 8
		net = append(net, hourVal{v.t, bps / (bwGbps * 1e9) * 100})
	}

	p95 := func(xs []float64) float64 { return percentile(xs, 0.95) }
	var cpuDay, netDay, memDay map[string]*float64
	out.CPU, cpuDay = summarize(cpu, days, p95)
	out.Net, netDay = summarize(net, days, mean)
	out.Mem, memDay = summarize(mem, days, mean)
	out.Hours = len(cpu)
	for _, d := range days {
		out.Days = append(out.Days, dayMetric{Day: d, CPU: cpuDay[d], Net: netDay[d], Mem: memDay[d]})
	}
	return out, nil
}

// runQuery 는 --servers / --metrics 를 처리하고 JSON 한 줄을 w 에 쓴다.
func runQuery(w io.Writer, e *Engine, kind, id string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	o, err := newOneShot(e)
	if err != nil {
		return err
	}
	var v any
	switch kind {
	case "servers":
		v, err = o.servers(ctx)
	case "metrics":
		if !strings.HasPrefix(id, "ocid1.instance.") {
			return fmt.Errorf("--metrics 다음에 서버 ID(ocid1.instance…)가 필요합니다")
		}
		v, err = o.metrics(ctx, id, time.Now())
	}
	if err != nil {
		return err
	}
	return json.NewEncoder(w).Encode(v)
}
