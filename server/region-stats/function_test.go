package regionstats

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestPingValid(t *testing.T) {
	ok := ping{ID: "3f2a9c1e-8b4d-4e2a-9f1c-0a1b2c3d4e5f", Region: "ap-singapore-2", Kind: "arm", State: "searching", Version: "0.1.0"}
	if !ok.valid() {
		t.Fatal("정상 신호가 거절됨")
	}
	bad := []ping{
		{ID: "x", Region: ok.Region, Kind: ok.Kind, State: ok.State, Version: ok.Version},
		{ID: ok.ID, Region: "ap-singapore-2; drop", Kind: ok.Kind, State: ok.State, Version: ok.Version},
		{ID: ok.ID, Region: ok.Region, Kind: "gpu", State: ok.State, Version: ok.Version},
		{ID: ok.ID, Region: ok.Region, Kind: ok.Kind, State: "hacked", Version: ok.Version},
		{ID: ok.ID, Region: ok.Region, Kind: ok.Kind, State: ok.State, Version: "<script>"},
	}
	for i, p := range bad {
		if p.valid() {
			t.Fatalf("이상한 신호 %d 가 통과됨: %+v", i, p)
		}
	}
}

func TestAggregate(t *testing.T) {
	now := time.Date(2026, 12, 6, 12, 0, 0, 0, time.UTC)
	list := []install{
		{Region: "ap-singapore-2", State: "searching", Updated: now.Add(-time.Hour)},
		{Region: "ap-singapore-2", State: "searching", Updated: now.Add(-30 * time.Hour)}, // 24시간 넘음: 안 셈
		{Region: "ap-singapore-2", State: "caught", Updated: now.Add(-2 * time.Hour), CaughtAt: now.Add(-2 * time.Hour)},
		{Region: "ap-chuncheon-1", State: "idle", Updated: now, CaughtAt: now.Add(-8 * 24 * time.Hour)}, // 7일 넘은 확보: 안 셈
	}
	got := aggregate(list, now)
	sg := got.Regions["ap-singapore-2"]
	if sg == nil || sg.Searching != 1 || sg.Caught7d != 1 {
		t.Fatalf("싱가포르 2 = %+v, 찾는 중 1·확보 1 이어야 함", sg)
	}
	if _, ok := got.Regions["ap-chuncheon-1"]; ok {
		t.Fatalf("숫자가 없는 리전은 빠져야 함: %+v", got.Regions)
	}
}

func TestRateLimiter(t *testing.T) {
	l := &rateLimiter{n: map[string]int{}}
	now := time.Date(2026, 12, 6, 12, 0, 0, 0, time.UTC)
	for i := 0; i < perIPHour; i++ {
		if !l.allow("1.2.3.4", now) {
			t.Fatalf("%d 번째가 막힘", i+1)
		}
	}
	if l.allow("1.2.3.4", now) {
		t.Fatal("한도를 넘었는데 통과됨")
	}
	if !l.allow("5.6.7.8", now) || !l.allow("1.2.3.4", now.Add(time.Hour)) {
		t.Fatal("다른 IP 나 다음 시간은 통과해야 함")
	}
}

func TestClientIPUsesAddressAddedByGoogle(t *testing.T) {
	r := httptest.NewRequest(http.MethodPost, "/ping", nil)
	r.Header.Set("X-Forwarded-For", "6.6.6.6, 203.0.113.9") // 앞은 보내는 쪽이 적은 가짜, 뒤가 구글이 붙인 실제
	if got := clientIP(r); got != "203.0.113.9" {
		t.Fatalf("마지막 주소를 써야 함: %q", got)
	}
	r.Header.Set("X-Forwarded-For", "203.0.113.9")
	if got := clientIP(r); got != "203.0.113.9" {
		t.Fatalf("하나뿐이면 그 주소: %q", got)
	}
}

func TestNewIDsPerIPPerDay(t *testing.T) {
	l := &rateLimiter{n: map[string]int{}, ids: map[string]map[string]bool{}}
	now := time.Unix(1_800_000_000, 0)
	for i := 0; i < newIDsDay; i++ {
		if !l.allowID("1.2.3.4", fmt.Sprintf("id-%d", i), now) {
			t.Fatalf("%d번째 ID 는 받아야 함", i)
		}
	}
	if l.allowID("1.2.3.4", "id-new", now) {
		t.Fatal("하루 한도를 넘은 새 ID 는 걸러야 함")
	}
	if !l.allowID("1.2.3.4", "id-0", now) {
		t.Fatal("이미 본 ID 는 계속 받아야 함")
	}
	if !l.allowID("5.6.7.8", "id-new", now) || !l.allowID("1.2.3.4", "id-new", now.Add(24*time.Hour)) {
		t.Fatal("다른 IP·다음 날은 따로 센다")
	}
}
