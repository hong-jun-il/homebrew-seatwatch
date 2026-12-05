package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 상한을 넘으면 .1 로 옮기고 새 파일을 시작하는지, 예전 파일은 1개만 남는지.
func TestRotFileCapsSize(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "a.jsonl")
	r := openRotFile(p, 100)
	line := strings.Repeat("x", 40)
	for i := 0; i < 10; i++ {
		r.WriteLine(line)
	}
	cur, err := os.Stat(p)
	if err != nil {
		t.Fatal(err)
	}
	if cur.Size() >= 100 {
		t.Fatalf("현재 파일이 상한을 넘음: %d", cur.Size())
	}
	old, err := os.Stat(p + ".1")
	if err != nil {
		t.Fatal("돌려쓴 파일(.1)이 있어야 함")
	}
	if old.Size() > 100+int64(len(line))+1 {
		t.Fatalf(".1 이 너무 큼: %d", old.Size())
	}
	if _, err := os.Stat(p + ".2"); err == nil {
		t.Fatal("예전 파일은 1개만 남아야 함")
	}
}

// 엔진이 남긴 기록을 집계가 읽어 429 비율과 확보를 세는지.
func TestStatsSummary(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "attempts.jsonl")
	e := &Engine{pacer: newPacer(90), rec: openRotFile(p, recordMaxBytes)}
	j := &Job{ID: "a1", DisplayName: "a1-free", Shape: "VM.Standard.A1.Flex"}
	e.emit("config", j, nil)
	e.emit("attempt", j, map[string]any{"result": "capacity", "code": "500"})
	e.emit("wait", nil, map[string]any{"seconds": 90}) // 기록에 남지 않아야 함
	e.emit("attempt", j, map[string]any{"result": "throttled", "code": "429"})
	e.emit("launched", j, map[string]any{"id": "x"})

	data, _ := os.ReadFile(p)
	if strings.Contains(string(data), `"wait"`) {
		t.Fatal("wait 는 기록하지 않아야 함")
	}
	var out bytes.Buffer
	if err := runStats(&out, p, false); err != nil {
		t.Fatal(err)
	}
	s := out.String()
	for _, want := range []string{"a1-free (A1.Flex)", "33.3%", "합계"} {
		if !strings.Contains(s, want) {
			t.Fatalf("요약에 %q 가 없음:\n%s", want, s)
		}
	}
	out.Reset()
	if err := runStats(&out, p, true); err != nil {
		t.Fatal(err)
	}
	if lines := strings.Count(out.String(), "\n"); lines != 5 { // 머리줄 + config·attempt·attempt·launched
		t.Fatalf("CSV 줄 수 %d:\n%s", lines, out.String())
	}
}

// 간격을 100초보다 짧게 설정해도 100초로 올리는지 (90초 미만은 측정에서 전부 429).
func TestIntervalFloor(t *testing.T) {
	t.Setenv("INTERVAL", "30")
	if got := loadConfig().Interval; got != minInterval {
		t.Fatalf("INTERVAL=30 → %d, 기대 %d", got, minInterval)
	}
	t.Setenv("INTERVAL", "150")
	if got := loadConfig().Interval; got != 150 {
		t.Fatalf("INTERVAL=150 → %d", got)
	}
}
