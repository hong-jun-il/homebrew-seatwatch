package main

import (
	"bufio"
	"encoding/csv"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"
)

// record 는 attempts.jsonl 한 줄. 엔진이 쓴 것과 예전 로그에서 옮긴 것(src="log") 모두 같은 모양이다.
type record struct {
	TS       int64  `json:"ts"`
	Type     string `json:"type"`
	Job      string `json:"job"`
	Name     string `json:"name"`
	Shape    string `json:"shape"`
	Result   string `json:"result"`
	Code     string `json:"code"`
	Gap      *int   `json:"gap"`
	Interval int    `json:"interval"`
	Src      string `json:"src"`
}

func (r record) result() string {
	if r.Result != "" {
		return r.Result
	}
	switch r.Code {
	case "429":
		return "throttled"
	case "500":
		return "capacity"
	}
	return "unknown"
}

// isTry 는 실제 생성 요청 1건인지 (준비 실패 같은 건 빼고).
func (r record) isTry() bool {
	return (r.Type == "attempt" && r.result() != "setup") || r.Type == "launched"
}

// loadRecords 는 <path>.1(예전 것)과 <path> 를 읽어 시각 순으로 돌려준다. 깨진 줄은 건너뛴다.
func loadRecords(path string) ([]record, error) {
	var out []record
	found := false
	for _, p := range []string{path + ".1", path} {
		f, err := os.Open(p)
		if err != nil {
			continue
		}
		found = true
		sc := bufio.NewScanner(f)
		sc.Buffer(make([]byte, 64*1024), 1<<20)
		for sc.Scan() {
			var r record
			if json.Unmarshal(sc.Bytes(), &r) == nil && r.TS > 0 && r.Type != "" {
				out = append(out, r)
			}
		}
		f.Close()
	}
	if !found {
		return nil, fmt.Errorf("기록 파일이 없습니다: %s", path)
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].TS < out[j].TS })
	return out, nil
}

func pct(a, b int) string {
	if b == 0 {
		return "-"
	}
	return fmt.Sprintf("%.1f%%", float64(a)*100/float64(b))
}

func fmtDur(d time.Duration) string {
	h := int(d.Hours())
	m := int(d.Minutes()) % 60
	if h >= 24 {
		return fmt.Sprintf("%d일 %d시간 %d분", h/24, h%24, m)
	}
	return fmt.Sprintf("%d시간 %d분", h, m)
}

// runStats 는 수치 기록을 사람이 읽기 좋게 요약하거나(csvOut=false) CSV 로 내보낸다.
func runStats(w io.Writer, path string, csvOut bool) error {
	recs, err := loadRecords(path)
	if err != nil {
		return err
	}
	if csvOut {
		return writeCSV(w, recs)
	}
	if len(recs) == 0 {
		fmt.Fprintf(w, "기록이 아직 없어요: %s\n", path)
		return nil
	}

	first, last := time.Unix(recs[0].TS, 0), time.Unix(recs[len(recs)-1].TS, 0)
	fmt.Fprintf(w, "기록 파일   %s\n", path)
	fmt.Fprintf(w, "기간        %s ~ %s (%s)\n\n", first.Format("01/02 15:04"), last.Format("01/02 15:04"), fmtDur(last.Sub(first)))

	// 서버(작업)별
	type agg struct {
		tries, capacity, throttled, other, launched int
		firstLaunch                                 time.Time
		triesBeforeLaunch                           int
	}
	byServer := map[string]*agg{}
	var order []string
	key := func(r record) string {
		n := r.Name
		if n == "" {
			n = r.Job
		}
		if r.Shape != "" {
			n += " (" + strings.TrimPrefix(r.Shape, "VM.Standard.") + ")"
		}
		return n
	}
	for _, r := range recs {
		if !r.isTry() {
			continue
		}
		k := key(r)
		a := byServer[k]
		if a == nil {
			a = &agg{}
			byServer[k] = a
			order = append(order, k)
		}
		a.tries++
		if r.Type == "launched" {
			a.launched++
			if a.firstLaunch.IsZero() {
				a.firstLaunch = time.Unix(r.TS, 0)
				a.triesBeforeLaunch = a.tries
			}
			continue
		}
		switch r.result() {
		case "capacity":
			a.capacity++
		case "throttled":
			a.throttled++
		default:
			a.other++
		}
	}
	fmt.Fprintln(w, "서버별")
	fmt.Fprintf(w, "  %-34s %6s %8s %6s %6s %7s  %s\n", "서버", "시도", "자리없음", "429", "기타", "429비율", "확보")
	total := agg{}
	for _, k := range order {
		a := byServer[k]
		got := "-"
		if a.launched > 0 {
			got = fmt.Sprintf("%s (%d번째)", a.firstLaunch.Format("01/02 15:04"), a.triesBeforeLaunch)
		}
		fmt.Fprintf(w, "  %-34s %6d %8d %6d %6d %7s  %s\n", k, a.tries, a.capacity, a.throttled, a.other, pct(a.throttled, a.tries), got)
		total.tries += a.tries
		total.capacity += a.capacity
		total.throttled += a.throttled
		total.other += a.other
		total.launched += a.launched
	}
	fmt.Fprintf(w, "  %-34s %6d %8d %6d %6d %7s  %d건\n\n", "합계", total.tries, total.capacity, total.throttled, total.other, pct(total.throttled, total.tries), total.launched)

	// 직전 시도와의 간격별 429 비율: 한도가 몇 초인지 보여 주는 표
	buckets := []struct {
		label  string
		lo, hi int
	}{{"60초 미만", 0, 60}, {"60~89초", 60, 90}, {"90~109초", 90, 110}, {"110~129초", 110, 130}, {"130~179초", 130, 180}, {"180초 이상", 180, 1 << 30}}
	fmt.Fprintln(w, "직전 시도와의 간격별 429 비율")
	for _, b := range buckets {
		n, t := 0, 0
		for _, r := range recs {
			if r.Type != "attempt" || r.Gap == nil || r.result() == "setup" || *r.Gap < b.lo || *r.Gap >= b.hi {
				continue
			}
			n++
			if r.result() == "throttled" {
				t++
			}
		}
		if n > 0 {
			fmt.Fprintf(w, "  %-12s %5d회  429 %4d회  %7s\n", b.label, n, t, pct(t, n))
		}
	}
	fmt.Fprintln(w)

	// 날짜별·시간대별
	type cnt struct{ tries, throttled, launched int }
	byDay, byHour := map[string]*cnt{}, map[int]*cnt{}
	var days []string
	for _, r := range recs {
		if !r.isTry() {
			continue
		}
		t := time.Unix(r.TS, 0)
		d := t.Format("01/02")
		if byDay[d] == nil {
			byDay[d] = &cnt{}
			days = append(days, d)
		}
		if byHour[t.Hour()] == nil {
			byHour[t.Hour()] = &cnt{}
		}
		for _, c := range []*cnt{byDay[d], byHour[t.Hour()]} {
			c.tries++
			if r.Type == "launched" {
				c.launched++
			} else if r.result() == "throttled" {
				c.throttled++
			}
		}
	}
	fmt.Fprintln(w, "날짜별")
	for _, d := range days {
		c := byDay[d]
		fmt.Fprintf(w, "  %s  시도 %4d  429 %7s  확보 %d\n", d, c.tries, pct(c.throttled, c.tries), c.launched)
	}
	fmt.Fprintln(w, "\n시간대별 (정각 가설 확인용)")
	for h := 0; h < 24; h++ {
		if c := byHour[h]; c != nil {
			fmt.Fprintf(w, "  %02d시  시도 %4d  429 %7s  확보 %d\n", h, c.tries, pct(c.throttled, c.tries), c.launched)
		}
	}
	return nil
}

func writeCSV(w io.Writer, recs []record) error {
	cw := csv.NewWriter(w)
	_ = cw.Write([]string{"ts", "local_time", "src", "type", "job", "name", "shape", "result", "code", "gap_s", "interval_s"})
	for _, r := range recs {
		gap := ""
		if r.Gap != nil {
			gap = strconv.Itoa(*r.Gap)
		}
		res := ""
		if r.Type == "attempt" {
			res = r.result()
		}
		src := r.Src
		if src == "" {
			src = "engine"
		}
		_ = cw.Write([]string{
			strconv.FormatInt(r.TS, 10), time.Unix(r.TS, 0).Format("2006-01-02 15:04:05"), src, r.Type,
			r.Job, r.Name, r.Shape, res, r.Code, gap, strconv.Itoa(r.Interval),
		})
	}
	cw.Flush()
	return cw.Error()
}
