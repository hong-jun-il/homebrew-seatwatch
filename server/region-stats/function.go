// Package regionstats 는 Seatwatch 앱이 보내는 익명 신호를 받아 오라클 리전별로
// "지금 몇 명이 찾고 있는지, 이번 주 몇 명이 잡았는지" 집계하는 Cloud Run 함수다.
//
//	POST /ping   {"id":"<설치마다 무작위 UUID>","region":"ap-singapore-2","kind":"arm","state":"searching","version":"0.1.0"}
//	GET  /stats  {"updated":"…","regions":{"ap-singapore-2":{"searching":12,"caught7d":3}}}
//
// 저장하는 것: 설치 ID별 최신 상태 한 건 (Firestore installs/<id>). 7일 동안 소식이 없으면 TTL 로 지워진다.
// 저장하지 않는 것: IP, 오라클 계정 정보. IP 는 같은 곳에서 너무 자주 오는 신호를 거르는 데만 메모리에서 잠깐 쓴다.
package regionstats

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"os"
	"regexp"
	"strings"
	"sync"
	"time"

	"cloud.google.com/go/firestore"
	"github.com/GoogleCloudPlatform/functions-framework-go/functions"
	"google.golang.org/api/iterator"
)

func init() {
	functions.HTTP("RegionStats", handle)
}

const (
	collection = "installs"
	keepFor    = 7 * 24 * time.Hour // 이만큼 소식이 없으면 TTL 로 지워진다
	activeFor  = 24 * time.Hour     // 이 안에 "찾는 중" 신호를 보낸 설치를 센다
	cacheFor   = 5 * time.Minute    // /stats 결과를 이만큼 재사용한다 (읽기 비용 절약)
	perIPHour  = 30                 // 한 IP 에서 시간당 받는 신호 수
)

type ping struct {
	ID      string `json:"id"`
	Region  string `json:"region"`
	Kind    string `json:"kind"`
	State   string `json:"state"`
	Version string `json:"version"`
}

var (
	reID      = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)
	reRegion  = regexp.MustCompile(`^[a-z]{2,4}-[a-z]{3,16}-[0-9]{1,2}$`)
	reVersion = regexp.MustCompile(`^[0-9]{1,3}(\.[0-9]{1,3}){0,2}$`)
)

// valid 는 받은 신호가 앱이 보낼 수 있는 모양인지 본다 (아무 문자열이나 쌓이지 않게).
func (p ping) valid() bool {
	return reID.MatchString(p.ID) && reRegion.MatchString(p.Region) &&
		(p.Kind == "arm" || p.Kind == "micro") &&
		(p.State == "searching" || p.State == "caught" || p.State == "idle") &&
		reVersion.MatchString(p.Version)
}

func handle(w http.ResponseWriter, r *http.Request) {
	switch {
	case r.Method == http.MethodPost && strings.HasSuffix(r.URL.Path, "/ping"):
		handlePing(w, r)
	case r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, "/stats"):
		handleStats(w, r)
	default:
		http.NotFound(w, r)
	}
}

// ---------- 신호 받기 ----------

func handlePing(w http.ResponseWriter, r *http.Request) {
	if !limiter.allow(clientIP(r), time.Now()) {
		http.Error(w, "too many requests", http.StatusTooManyRequests)
		return
	}
	var p ping
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&p); err != nil || !p.valid() {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	client, err := db(r.Context())
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	now := time.Now().UTC()
	doc := map[string]any{
		"region": p.Region, "kind": p.Kind, "state": p.State, "version": p.Version,
		"updated": now, "expireAt": now.Add(keepFor),
	}
	if p.State == "caught" {
		doc["caughtAt"] = now
	}
	if _, err := client.Collection(collection).Doc(strings.ToLower(p.ID)).Set(r.Context(), doc, firestore.MergeAll); err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// clientIP 는 Cloud Run 앞단이 붙여 주는 X-Forwarded-For 의 첫 주소.
func clientIP(r *http.Request) string {
	if f := r.Header.Get("X-Forwarded-For"); f != "" {
		return strings.TrimSpace(strings.Split(f, ",")[0])
	}
	host, _, _ := net.SplitHostPort(r.RemoteAddr)
	return host
}

// rateLimiter 는 인스턴스 메모리 안의 IP 별 시간당 횟수. 저장하지 않고, 정확하지 않아도 되는 대충의 방어다.
type rateLimiter struct {
	mu   sync.Mutex
	hour int64
	n    map[string]int
}

var limiter = &rateLimiter{n: map[string]int{}}

func (l *rateLimiter) allow(ip string, now time.Time) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if h := now.Unix() / 3600; h != l.hour {
		l.hour, l.n = h, map[string]int{}
	}
	l.n[ip]++
	return l.n[ip] <= perIPHour
}

// ---------- 집계 ----------

type regionCount struct {
	Searching int `json:"searching"`
	Caught7d  int `json:"caught7d"`
}

type statsOut struct {
	Updated string                  `json:"updated"`
	Regions map[string]*regionCount `json:"regions"`
}

// install 은 집계에 쓰는 문서 내용.
type install struct {
	Region   string    `firestore:"region"`
	State    string    `firestore:"state"`
	Updated  time.Time `firestore:"updated"`
	CaughtAt time.Time `firestore:"caughtAt"`
}

// aggregate 는 설치 목록을 리전별 숫자로 접는다.
func aggregate(list []install, now time.Time) statsOut {
	out := statsOut{Updated: now.UTC().Format(time.RFC3339), Regions: map[string]*regionCount{}}
	get := func(region string) *regionCount {
		if out.Regions[region] == nil {
			out.Regions[region] = &regionCount{}
		}
		return out.Regions[region]
	}
	for _, in := range list {
		if in.State == "searching" && now.Sub(in.Updated) <= activeFor {
			get(in.Region).Searching++
		}
		if !in.CaughtAt.IsZero() && now.Sub(in.CaughtAt) <= keepFor {
			get(in.Region).Caught7d++
		}
	}
	return out
}

var (
	cacheMu   sync.Mutex
	cached    []byte
	cachedAt  time.Time
	errNoData = []byte(`{"updated":"","regions":{}}`)
)

func handleStats(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "public, max-age=300")
	cacheMu.Lock()
	defer cacheMu.Unlock()
	if cached != nil && time.Since(cachedAt) < cacheFor {
		_, _ = w.Write(cached)
		return
	}
	body, err := loadStats(r.Context(), time.Now())
	if err != nil {
		if cached != nil { // 못 읽으면 지난 결과라도
			_, _ = w.Write(cached)
			return
		}
		_, _ = w.Write(errNoData)
		return
	}
	cached, cachedAt = body, time.Now()
	_, _ = w.Write(body)
}

func loadStats(ctx context.Context, now time.Time) ([]byte, error) {
	client, err := db(ctx)
	if err != nil {
		return nil, err
	}
	// 최근 7일 안에 소식이 있었던 설치만 읽는다 (그보다 오래된 건 TTL 로 곧 지워질 것들)
	it := client.Collection(collection).Where("updated", ">=", now.Add(-keepFor)).Documents(ctx)
	defer it.Stop()
	var list []install
	for {
		d, err := it.Next()
		if err == iterator.Done {
			break
		}
		if err != nil {
			return nil, err
		}
		var in install
		if d.DataTo(&in) == nil {
			list = append(list, in)
		}
	}
	return json.Marshal(aggregate(list, now))
}

var (
	dbOnce   sync.Once
	dbClient *firestore.Client
	dbErr    error
)

func db(ctx context.Context) (*firestore.Client, error) {
	dbOnce.Do(func() {
		project := os.Getenv("GOOGLE_CLOUD_PROJECT")
		if project == "" {
			project = firestore.DetectProjectID
		}
		dbClient, dbErr = firestore.NewClient(context.Background(), project)
	})
	return dbClient, dbErr
}
