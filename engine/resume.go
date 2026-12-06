package main

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"time"
)

// 엔진을 다시 켜면 직전 요청 시각을 몰라서 첫 요청을 바로 보내고, 그게 한도에 걸려 429 가 났다.
// 그래서 시작할 때 기록 파일(attempts.jsonl)의 마지막 시도를 읽어 간격을 이어받는다.

// 이보다 오래된 마지막 시도는 무시한다 (그 사이 한도는 이미 회복됐다).
const resumeWindow = 15 * time.Minute

// lastTry 는 기록 파일(과 .1)·간격 파일 끝부분에서 가장 최근 생성 요청(attempt·launched)을 찾는다.
func lastTry(path string) (record, bool) {
	var best record
	found := false
	for _, p := range []string{path, path + ".1", pacingPath(path)} {
		if r, ok := lastTryIn(p); ok && (!found || r.TS > best.TS) {
			best, found = r, true
		}
	}
	return best, found
}

// pacingPath 는 시도 기록을 꺼도(SEATWATCH_RECORD=0) 마지막 시도 한 줄만 남겨 두는 파일.
// 이게 없으면 기록을 끈 채로 다시 켤 때마다 첫 요청이 간격을 무시하고 바로 나가 429 가 난다.
func pacingPath(statsFile string) string {
	return filepath.Join(filepath.Dir(statsFile), "last-try.jsonl")
}

func lastTryIn(path string) (record, bool) {
	f, err := os.Open(path)
	if err != nil {
		return record{}, false
	}
	defer f.Close()
	// 10MB 파일 전체를 읽지 않도록 끝 64KB 만 본다
	const tail = 64 << 10
	if st, err := f.Stat(); err == nil && st.Size() > tail {
		_, _ = f.Seek(-tail, io.SeekEnd)
	}
	var last record
	found := false
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64<<10), 1<<20)
	for sc.Scan() {
		var r record
		if json.Unmarshal(sc.Bytes(), &r) == nil && r.TS > 0 && r.isTry() {
			last, found = r, true
		}
	}
	return last, found
}

// resumeWait 는 마지막 시도 r 을 이어받아 첫 요청 전에 기다릴 시간과 이어받을 공용 간격을 돌려준다.
func resumeWait(r record, now time.Time, base int) (wait time.Duration, interval int) {
	interval = base
	if r.Interval > base {
		interval = min(r.Interval, maxInterval) // 429 로 늘어난 간격도 이어받는다
	}
	since := now.Sub(time.Unix(r.TS, 0))
	if since < 0 || since > resumeWindow {
		return 0, base
	}
	if wait = time.Duration(interval)*time.Second - since; wait < 0 {
		wait = 0
	}
	return wait, interval
}

// resumePacing 은 마지막 시도로부터 간격이 덜 지났으면 그만큼 기다린다. 중간에 멈추면 false.
func (e *Engine) resumePacing(ctx context.Context) bool {
	r, ok := lastTry(e.cfg.StatsFile)
	if !ok {
		return true
	}
	wait, interval := resumeWait(r, time.Now(), e.cfg.Interval)
	if time.Since(time.Unix(r.TS, 0)) <= resumeWindow {
		e.pacer.cur = interval
		e.lastTry = time.Unix(r.TS, 0) // 첫 시도의 gap 도 재시작 전 요청부터 잰다
	}
	if wait <= 0 {
		return true
	}
	secs := int(wait.Seconds() + 0.999)
	e.log("직전 시도(%s)에서 공용 간격 %ds 가 안 지나 %ds 기다렸다가 시작", time.Unix(r.TS, 0).Format("15:04:05"), interval, secs)
	e.emit("wait", nil, map[string]any{"seconds": secs})
	return sleepCtx(ctx, wait)
}
