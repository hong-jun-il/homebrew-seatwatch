package main

import (
	"context"
	"testing"
	"time"
)

// 가짜 클라우드의 오류가 진짜 OCI 오류처럼 분류되는지, 성공 뒤 이미 있는 인스턴스로 잡히는지 확인한다.
func TestMockCloudSequence(t *testing.T) {
	m := newMockCloud()
	m.successAfter, m.throttleEvery = 4, 3
	e := &Engine{jobs: []*Job{{ID: "a1", DisplayName: "a1-free", Shape: "VM.Standard.A1.Flex"}}}
	ctx := context.Background()
	if err := m.Setup(ctx, e); err != nil {
		t.Fatal(err)
	}
	j := e.jobs[0]
	want := []outcome{noCapacity, noCapacity, throttled}
	for i, w := range want {
		_, err := m.Launch(ctx, e, j, e.ads[0])
		if err == nil {
			t.Fatalf("#%d: 성공하면 안 됨", i+1)
		}
		if got, _, _ := classify(err); got != w {
			t.Fatalf("#%d: 분류 %v, 기대 %v", i+1, got, w)
		}
	}
	id, err := m.Launch(ctx, e, j, e.ads[0])
	if err != nil || id == "" {
		t.Fatalf("4번째는 성공해야 함: %v", err)
	}
	if got := m.FindExisting(ctx, e, j); got != id {
		t.Fatalf("FindExisting = %q, 기대 %q", got, id)
	}
	if _, _, ip := m.Describe(ctx, e, id); ip == "" {
		t.Fatal("Describe 가 IP 를 줘야 함")
	}
}

func TestMockFindExistingByToken(t *testing.T) {
	m := &mockCloud{successAfter: 1, launched: map[string]time.Time{}, byName: map[string]string{}, byToken: map[string]string{}}
	j := &Job{ID: "default", DisplayName: "amd-micro-1", Token: "tok-1"}
	id, err := m.Launch(context.Background(), nil, j, "AD-1")
	if err != nil || id == "" {
		t.Fatalf("launch: %v", err)
	}
	if got := m.FindExisting(context.Background(), nil, j); got != id {
		t.Fatalf("같은 표식은 이미 잡은 것: got %q", got)
	}
	// 같은 이름이라도 새 찾기(다른 표식)면 아직 안 잡은 것
	if got := m.FindExisting(context.Background(), nil, &Job{DisplayName: "amd-micro-1", Token: "tok-2"}); got != "" {
		t.Fatalf("다른 표식인데 찾음: %q", got)
	}
}
