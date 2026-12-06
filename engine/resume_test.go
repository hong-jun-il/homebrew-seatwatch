package main

import (
	"path/filepath"
	"testing"
	"time"
)

func TestResumeWait(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	at := func(ago time.Duration, interval int) record {
		return record{TS: now.Add(-ago).Unix(), Type: "attempt", Result: "capacity", Interval: interval}
	}
	cases := []struct {
		name         string
		r            record
		wantWait     time.Duration
		wantInterval int
	}{
		{"30초 전 시도 → 남은 80초 기다림", at(30*time.Second, 110), 80 * time.Second, 110},
		{"429 로 200초가 된 간격도 이어받음", at(50*time.Second, 200), 150 * time.Second, 200},
		{"간격이 이미 지났으면 바로", at(3*time.Minute, 110), 0, 110},
		{"15분 넘게 지난 기록은 무시", at(20*time.Minute, 400), 0, 110},
	}
	for _, c := range cases {
		w, iv := resumeWait(c.r, now, 110)
		if w != c.wantWait || iv != c.wantInterval {
			t.Errorf("%s: wait=%v interval=%d, 기대 %v/%d", c.name, w, iv, c.wantWait, c.wantInterval)
		}
	}
}

// 기록 파일 끝의 마지막 시도를 찾되, wait·config 같은 건 건너뛰는지.
func TestLastTry(t *testing.T) {
	p := filepath.Join(t.TempDir(), "attempts.jsonl")
	e := &Engine{pacer: newPacer(110), rec: openRotFile(p, recordMaxBytes)}
	j := &Job{ID: "a1"}
	e.emit("config", j, nil)
	e.emit("attempt", j, map[string]any{"result": "capacity", "code": "500"})
	e.emit("stopped", nil, nil)
	r, ok := lastTry(p)
	if !ok || r.Type != "attempt" || r.Interval != 110 {
		t.Fatalf("마지막 시도를 못 찾음: %+v ok=%v", r, ok)
	}
	if _, ok := lastTry(filepath.Join(t.TempDir(), "없음.jsonl")); ok {
		t.Fatal("파일이 없으면 false")
	}
}

// 기록을 꺼도(rec == nil) 마지막 시도 한 줄은 간격 파일에 남고, lastTry 가 가장 최근 것을 고른다
func TestPacingFileWhenRecordingOff(t *testing.T) {
	dir := t.TempDir()
	stats := filepath.Join(dir, "attempts.jsonl")
	e := &Engine{pacing: pacingPath(stats)}
	e.record(map[string]any{"type": "attempt", "ts": int64(100), "result": "capacity", "interval": 110})
	e.record(map[string]any{"type": "wait", "ts": int64(150)}) // 대기는 남기지 않는다
	e.record(map[string]any{"type": "attempt", "ts": int64(200), "result": "capacity", "interval": 220})
	r, ok := lastTry(stats)
	if !ok || r.TS != 200 || r.Interval != 220 {
		t.Fatalf("간격 파일의 마지막 시도를 읽어야 함: %+v %v", r, ok)
	}
	// 예전 기록 파일이 더 오래됐으면 간격 파일 쪽이 이긴다
	old := &Engine{rec: openRotFile(stats, recordMaxBytes)}
	old.record(map[string]any{"type": "attempt", "ts": int64(50), "result": "capacity", "interval": 110})
	if r, _ := lastTry(stats); r.TS != 200 {
		t.Fatalf("가장 최근 시도를 골라야 함: %d", r.TS)
	}
}
