package main

import (
	"testing"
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
