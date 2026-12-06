package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestPacerAIMD(t *testing.T) {
	p := newPacer(90)
	p.throttled()
	if p.cur != 180 {
		t.Fatalf("429 뒤 간격 = %d, 180 이어야 함", p.cur)
	}
	for i := 0; i < 5; i++ {
		p.throttled()
	}
	if p.cur != maxInterval {
		t.Fatalf("간격 상한 = %d, %d 이어야 함", p.cur, maxInterval)
	}
	p.ok()
	if p.cur != 675 {
		t.Fatalf("정상 응답 뒤 간격 = %d, 25%% 줄어 675 여야 함", p.cur)
	}
	for i := 0; i < 20; i++ {
		p.ok()
	}
	if p.cur != 90 {
		t.Fatalf("정상 응답이 이어지면 INTERVAL(90)까지만 줄어야 함, 지금 %d", p.cur)
	}
	if n := p.next(); n < 90 || n >= 90+jitterMaxSeconds {
		t.Fatalf("지터 범위 밖: %d", n)
	}
}

func TestFlexShapeOnly(t *testing.T) {
	if !(&Job{Shape: "VM.Standard.A1.Flex"}).flex() {
		t.Fatal("A1.Flex 는 ShapeConfig 가 필요")
	}
	if (&Job{Shape: "VM.Standard.E2.1.Micro"}).flex() {
		t.Fatal("E2.1.Micro 에 ShapeConfig 를 넣으면 안 됨")
	}
}

func TestNextSlotRoundRobinAndCooldown(t *testing.T) {
	a := &Job{ID: "a"}
	b := &Job{ID: "b"}
	e := &Engine{jobs: []*Job{a, b}, ads: []string{"AD-1"}}
	cur := 0

	s1, _ := e.nextSlot(&cur)
	s2, _ := e.nextSlot(&cur)
	if s1.job != a || s2.job != b {
		t.Fatal("작업을 번갈아 하나씩 골라야 함")
	}

	a.coolUntil = time.Now().Add(time.Hour)
	for i := 0; i < 3; i++ {
		if s, _ := e.nextSlot(&cur); s.job != b {
			t.Fatal("쉬는 중인 작업은 건너뛰어야 함")
		}
	}

	b.coolUntil = time.Now().Add(30 * time.Minute)
	s, wake := e.nextSlot(&cur)
	if s != nil || !wake.Equal(b.coolUntil) {
		t.Fatal("모두 쉬는 중이면 가장 먼저 깨는 시각을 돌려줘야 함")
	}

	b.done = true
	a.coolUntil = time.Time{}
	if s, _ := e.nextSlot(&cur); s.job != a {
		t.Fatal("끝난 작업은 빼야 함")
	}
}

func TestDiscordPayload(t *testing.T) {
	var got map[string]any
	var ctype string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ctype = r.Header.Get("Content-Type")
		_ = json.NewDecoder(r.Body).Decode(&got)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer srv.Close()

	e := &Engine{cfg: Config{DiscordWebhook: srv.URL}}
	e.discord("✅ a1-free 켜졌어요 · 1.2.3.4 @everyone")

	if ctype != "application/json" {
		t.Fatalf("Content-Type = %q", ctype)
	}
	if got["username"] != "Seatwatch" || got["content"] != "✅ a1-free 켜졌어요 · 1.2.3.4 @everyone" {
		t.Fatalf("본문이 다름: %v", got)
	}
	am, _ := got["allowed_mentions"].(map[string]any)
	if parse, ok := am["parse"].([]any); !ok || len(parse) != 0 {
		t.Fatalf("멘션을 막아야 함: %v", got["allowed_mentions"])
	}
}

func TestKeyHint(t *testing.T) {
	e := &Engine{cfg: Config{SSH: "/home/ubuntu/seatwatch/target_key.pub"}}
	if h := e.keyHint(); h != "~/.ssh/target_key" {
		t.Fatalf("힌트 없으면 ~/.ssh/<파일명>: %q", h)
	}
	e.cfg.SSHKeyHint = "~/.ssh/oci_ed25519"
	if h := e.keyHint(); h != "~/.ssh/oci_ed25519" {
		t.Fatalf("SSH_KEY_HINT 우선: %q", h)
	}
}

func TestSSHKeyOrder(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	dir := filepath.Join(home, ".ssh")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	find := func() string {
		e := &Engine{}
		e.ensureSSHKey(false)
		return filepath.Base(e.cfg.SSH)
	}
	if got := find(); got != "oci_ed25519.pub" {
		t.Fatalf("키가 없을 때 = %s, oci_ed25519.pub 여야 함", got)
	}
	write := func(name string) {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write("id_rsa.pub")
	write("id_ed25519.pub")
	if got := find(); got != "id_ed25519.pub" {
		t.Fatalf("기본 키만 있을 때 = %s, id_ed25519.pub 여야 함", got)
	}
	write("oci_ed25519.pub")
	if got := find(); got != "oci_ed25519.pub" {
		t.Fatalf("프로젝트 키도 있을 때 = %s, oci_ed25519.pub 여야 함", got)
	}
}
