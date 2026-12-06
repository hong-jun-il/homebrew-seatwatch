package main

import (
	"context"
	"fmt"
	"os"
	"strconv"
	"sync"
	"time"
)

// mockCloud 는 오라클을 부르지 않는 가짜 클라우드 (--mock / SEATWATCH_MOCK=1).
// 앱 화면이나 엔진 흐름을 계정 한도를 쓰지 않고 시험할 때 쓴다.
//
//	MOCK_WAIT            시도 간격(초). 기본 5
//	MOCK_SUCCESS_AFTER   전체 n번째 시도에서 성공. 기본 0 (성공 안 함)
//	MOCK_THROTTLE_EVERY  n번째마다 429. 기본 4, 0 이면 429 없음
type mockCloud struct {
	wait          int
	successAfter  int
	throttleEvery int

	mu       sync.Mutex
	n        int
	launched map[string]time.Time // 인스턴스 ID → 생성 시각
	byName   map[string]string    // 표시 이름 → 인스턴스 ID
	byToken  map[string]string    // 찾기 표식(태그) → 인스턴스 ID
}

func newMockCloud() *mockCloud {
	atoi := func(k string, def int) int {
		if v, err := strconv.Atoi(os.Getenv(k)); err == nil && v >= 0 {
			return v
		}
		return def
	}
	return &mockCloud{
		wait:          max(1, atoi("MOCK_WAIT", 5)),
		successAfter:  atoi("MOCK_SUCCESS_AFTER", 0),
		throttleEvery: atoi("MOCK_THROTTLE_EVERY", 4),
		launched:      map[string]time.Time{},
		byName:        map[string]string{},
		byToken:       map[string]string{},
	}
}

// mockServiceError 는 OCI SDK 의 common.ServiceError 와 같은 모양이라 classify() 가 진짜 오류처럼 분류한다.
type mockServiceError struct {
	status        int
	code, message string
}

func (m mockServiceError) Error() string {
	return fmt.Sprintf("Error returned by mock Service. Http Status Code: %d. Error Code: %s. Message: %s", m.status, m.code, m.message)
}
func (m mockServiceError) GetHTTPStatusCode() int  { return m.status }
func (m mockServiceError) GetMessage() string      { return m.message }
func (m mockServiceError) GetCode() string         { return m.code }
func (m mockServiceError) GetOpcRequestID() string { return "mock-request" }

func (m *mockCloud) Setup(ctx context.Context, e *Engine) error {
	e.hint = "(--mock) 가짜 클라우드라 인증이 필요 없어요"
	e.tenancy = "ocid1.tenancy.oc1..mock"
	e.region = env("MOCK_REGION", "ap-singapore-2")
	e.ads = []string{"iZiP:AP-SINGAPORE-2-AD-1"}
	if e.cfg.CompartmentID == "" {
		e.cfg.CompartmentID = e.tenancy
	}
	if e.cfg.SubnetID == "" {
		e.cfg.SubnetID = "ocid1.subnet.oc1..mock"
	}
	e.sshUser = map[string]string{}
	for _, j := range e.jobs {
		if j.ImageID == "" {
			j.ImageID = "ocid1.image.oc1..mock-" + j.ID
		}
		e.sshUser[j.ID] = "ubuntu"
	}
	return nil
}

func (m *mockCloud) Launch(ctx context.Context, e *Engine, j *Job, ad string) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.n++
	if m.successAfter > 0 && m.n >= m.successAfter {
		id := fmt.Sprintf("ocid1.instance.oc1..mock-%s-%d", j.ID, m.n)
		m.launched[id] = time.Now()
		m.byName[j.DisplayName] = id
		if j.Token != "" {
			m.byToken[j.Token] = id
		}
		return id, nil
	}
	if m.throttleEvery > 0 && m.n%m.throttleEvery == 0 {
		return "", mockServiceError{429, "TooManyRequests", "Too many requests for the tenant"}
	}
	return "", mockServiceError{500, "InternalError", "Out of host capacity."}
}

func (m *mockCloud) FindExisting(ctx context.Context, e *Engine, j *Job) string {
	m.mu.Lock()
	defer m.mu.Unlock()
	if j.Token != "" {
		return m.byToken[j.Token]
	}
	return m.byName[j.DisplayName]
}

// Describe: 만든 지 2초가 지나면 RUNNING 으로 본다.
func (m *mockCloud) Describe(ctx context.Context, e *Engine, id string) (string, bool, string) {
	m.mu.Lock()
	t, ok := m.launched[id]
	m.mu.Unlock()
	if !ok {
		return "", false, ""
	}
	return t.UTC().Format(time.RFC3339), time.Since(t) > 2*time.Second, "158.180.71.24"
}
