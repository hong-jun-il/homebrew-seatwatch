package main

import (
	"testing"

	"github.com/oracle/oci-go-sdk/v65/core"
	"time"
)

func TestSummarizeDaysAndPercentile(t *testing.T) {
	loc := time.Local
	day1 := time.Date(2026, 12, 5, 10, 0, 0, 0, loc)
	day2 := time.Date(2026, 12, 6, 10, 0, 0, 0, loc)
	var vals []hourVal
	for i := 0; i < 20; i++ { // 12/05: 1..20
		vals = append(vals, hourVal{day1.Add(time.Duration(i) * time.Minute), float64(i + 1)})
	}
	vals = append(vals, hourVal{day2, 50})
	days := []string{"2026-12-04", "2026-12-05", "2026-12-06"}

	all, byDay := summarize(vals, days, func(xs []float64) float64 { return percentile(xs, 0.95) })
	if byDay["2026-12-04"] != nil {
		t.Fatalf("지표 없는 날은 nil 이어야 함")
	}
	if v := *byDay["2026-12-05"]; v != 19 {
		t.Fatalf("12/05 상위 5%% = %v, 19 여야 함", v)
	}
	if v := *byDay["2026-12-06"]; v != 50 {
		t.Fatalf("12/06 = %v, 50 이어야 함", v)
	}
	if *all != 20 { // 21개 값의 95% 위치 = 20번째
		t.Fatalf("전체 상위 5%% = %v, 20 이어야 함", *all)
	}
	if a, _ := summarize(nil, days, mean); a != nil {
		t.Fatalf("지표가 없으면 nil 이어야 함")
	}
}

func TestMatchExistingUsesSearchTag(t *testing.T) {
	inst := func(id, name, tag string, st core.InstanceLifecycleStateEnum) core.Instance {
		s := core.Instance{Id: &id, DisplayName: &name, LifecycleState: st}
		if tag != "" {
			s.FreeformTags = map[string]string{searchTagKey: tag}
		}
		return s
	}
	items := []core.Instance{
		inst("a", "a1-1", "tok-old", core.InstanceLifecycleStateRunning), // 사용자가 이름을 바꾼 예전 서버
		inst("b", "amd-micro-1", "", core.InstanceLifecycleStateRunning), // 태그 없는(직접 만든) 서버
		inst("c", "amd-micro-1", "tok-now", core.InstanceLifecycleStateTerminated),
	}
	// 같은 이름이 있어도 표식이 다르면 아직 안 잡은 것
	if got := matchExisting(items, &Job{DisplayName: "amd-micro-1", Token: "tok-now"}); got != "" {
		t.Fatalf("지워진 서버나 다른 표식은 무시해야 함, got %q", got)
	}
	// 이름을 바꿔도 표식이 같으면 이미 잡은 것
	if got := matchExisting(items, &Job{DisplayName: "a1-free", Token: "tok-old"}); got != "a" {
		t.Fatalf("표식으로 찾아야 함, got %q", got)
	}
	// 표식이 없는 예전 설정은 이름으로
	if got := matchExisting(items, &Job{DisplayName: "amd-micro-1"}); got != "b" {
		t.Fatalf("표식이 없으면 이름으로 찾아야 함, got %q", got)
	}
}
