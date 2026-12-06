package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
)

// 로그·기록 파일 하나의 최대 크기. 넘으면 <이름>.1 로 옮기고 새로 시작한다 (예전 파일은 1개만 남김).
// 시도 기록은 하루 약 150KB 라 10MB 면 두 달치 이상, 예전 파일까지 합쳐 최대 약 20MB.
const recordMaxBytes = 10 << 20

// rotFile 은 끝에 한 줄씩 붙이기만 하는 파일. 크기 상한을 넘으면 돌려쓴다.
type rotFile struct {
	mu   sync.Mutex
	path string
	max  int64
	f    *os.File
}

func openRotFile(path string, max int64) *rotFile {
	_ = os.MkdirAll(filepath.Dir(path), 0o755)
	r := &rotFile{path: path, max: max}
	r.f, _ = os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	return r
}

// WriteLine 은 줄 하나를 붙이고, 상한을 넘었으면 <이름>.1 로 옮긴 뒤 새 파일을 연다.
func (r *rotFile) WriteLine(line string) {
	if r == nil {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.f == nil {
		return
	}
	_, _ = r.f.WriteString(line + "\n")
	if st, err := r.f.Stat(); err == nil && st.Size() >= r.max {
		_ = r.f.Close()
		_ = os.Rename(r.path, r.path+".1") // 예전 .1 은 덮어써진다
		r.f, _ = os.OpenFile(r.path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	}
}

// 수치 기록(attempts.jsonl)에 남기는 이벤트. 대기(wait)는 남기지 않는다.
var recordTypes = map[string]bool{
	"config": true, "attempt": true, "launched": true, "success": true, "stopped": true, "error": true,
}

func (e *Engine) record(m map[string]any) {
	t, _ := m["type"].(string)
	if !recordTypes[t] {
		return
	}
	b, err := json.Marshal(m)
	if err != nil {
		return
	}
	if e.rec != nil {
		e.rec.WriteLine(string(b))
		return
	}
	// 기록을 껐어도 다음 시작 때 간격을 이어받도록 마지막 생성 요청 한 줄만 덮어써 둔다 (pacingPath)
	if e.pacing != "" && (t == "attempt" || t == "launched") {
		_ = os.WriteFile(e.pacing, append(b, '\n'), 0o644)
	}
}
