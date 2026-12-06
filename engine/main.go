// Seatwatch 엔진 (Go 버전): OCI 인스턴스 자리 잡기.
//
// 예전 셸 엔진(engine/seatwatch-engine.sh, 지금은 삭제)과 같은 환경변수·같은 JSON 이벤트를 쓴다.
//
//	seatwatch-engine           재시도 시작
//	seatwatch-engine --check   설정만 확인 (아무것도 만들지 않음)
//	seatwatch-engine --mock    오라클을 부르지 않는 가짜 클라우드로 실행 (앱 화면 시험용, SEATWATCH_MOCK=1 과 같음)
//	                           MOCK_WAIT(간격, 기본 5초) · MOCK_SUCCESS_AFTER(n번째에 성공, 기본 0=안 함) · MOCK_THROTTLE_EVERY(429 주기, 기본 4)
//	seatwatch-engine --servers 계정의 서버 목록·플랜을 JSON 한 줄로 (앱 서버 목록용)
//	seatwatch-engine --metrics <서버 ID>  최근 7일 회수 기준 지표를 JSON 한 줄로
//
// SEATWATCH_JSON=1 이면 stdout 에 한 줄짜리 JSON 이벤트만 쓰고, 사람용 로그는 stderr 로 보낸다.
//
// 여러 서버를 한 번에 찾으려면 JOBS_FILE 에 작업 목록(JSON 배열)을 준다. 예:
//
//	[{"id":"a1","shape":"VM.Standard.A1.Flex","ocpus":2,"memory":12,"name":"a1-free"},
//	 {"id":"runner","shape":"VM.Standard.E2.1.Micro","name":"seatwatch-runner","os_version":"24.04 Minimal"}]
//
// LaunchInstance 한도는 테넌시 전체에서 약 100초에 1건이라, 작업들은 공용 간격 조절기(pacer) 하나를 나눠 쓰며
// 번갈아 1건씩 요청한다. 성공했을 때만 끝나고, 그 밖의 오류는 쉬었다가 계속한다.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math/rand"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/oracle/oci-go-sdk/v65/common"
	"github.com/oracle/oci-go-sdk/v65/common/auth"
)

// 쉬는 시간 규칙 (bash 엔진과 같음)
const (
	maxInterval      = 900
	minInterval      = 100 // 90초 미만은 측정에서 전부 429 (docs/rate-limit.md). 더 짧게 설정해도 100초로 올린다
	authCooldown     = 10 * time.Minute
	limitCooldown    = 30 * time.Minute
	unknownCooldown  = 5 * time.Minute
	setupBackoffMin  = 60
	setupBackoffMax  = 900
	jitterMaxSeconds = 15 // 0~14초
)

// ---------- 설정 ----------

type Config struct {
	Profile                      string
	Interval                     int
	CompartmentID, SubnetID, SSH string
	LogFile, JobsFile            string
	StatsFile                    string // 수치 기록 attempts.jsonl (기본: 로그와 같은 폴더)
	Record                       bool   // 시도 기록을 남길지 (SEATWATCH_RECORD=0 이면 끔)
	JSON, ParentCheck            bool
	Auth, TenancyID, NtfyTopic   string
	DiscordWebhook, SSHKeyHint   string
	ConfigFile                   string
	DefaultJob                   Job
}

// Job 은 확보할 서버 하나.
type Job struct {
	ID          string  `json:"id"`
	Shape       string  `json:"shape"`
	OCPUs       float32 `json:"ocpus"`
	MemoryGB    float32 `json:"memory"`
	BootGB      int64   `json:"boot"`
	DisplayName string  `json:"name"`
	OSName      string  `json:"os_name"`
	OSVersion   string  `json:"os_version"`
	ImageID     string  `json:"image_id"`
	// Token 은 앱이 찾기마다 만든 고유 표식. 서버에 태그로 붙이고, 이미 잡았는지를 이 태그로 판단한다.
	Token string `json:"token"`

	done      bool
	coolUntil time.Time
}

func (j *Job) flex() bool { return strings.HasSuffix(j.Shape, "Flex") }

func (j *Job) spec() string {
	if j.flex() {
		return fmt.Sprintf("%s (%g OCPU / %gGB, 부트 %dGB)", j.Shape, j.OCPUs, j.MemoryGB, j.BootGB)
	}
	return fmt.Sprintf("%s (부트 %dGB)", j.Shape, j.BootGB)
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func envNum(k string, def float64) float64 {
	if v, err := strconv.ParseFloat(os.Getenv(k), 64); err == nil {
		return v
	}
	return def
}

func loadConfig() Config {
	home, _ := os.UserHomeDir()
	defLog := filepath.Join(home, "seatwatch", "seatwatch.log")
	if runtime.GOOS == "darwin" {
		defLog = filepath.Join(home, "Library", "Logs", "Seatwatch", "seatwatch.log")
	}
	logFile := env("LOG_FILE", defLog)
	return Config{
		StatsFile:     env("STATS_FILE", filepath.Join(filepath.Dir(logFile), "attempts.jsonl")),
		Record:        os.Getenv("SEATWATCH_RECORD") != "0",
		Profile:       env("PROFILE", "seatwatch"),
		Interval:      max(minInterval, int(envNum("INTERVAL", 110))), // 근거: docs/rate-limit.md
		CompartmentID: os.Getenv("COMPARTMENT_ID"),
		SubnetID:      os.Getenv("SUBNET_ID"),
		SSH:           os.Getenv("SSH_KEY"),
		LogFile:       logFile,
		JobsFile:      os.Getenv("JOBS_FILE"),
		JSON:          os.Getenv("SEATWATCH_JSON") == "1",
		ParentCheck:   os.Getenv("SEATWATCH_PARENT_CHECK") == "1",
		Auth:          os.Getenv("OCI_AUTH"),
		TenancyID:     os.Getenv("TENANCY_ID"),
		NtfyTopic:     os.Getenv("NTFY_TOPIC"),
		// 디스코드 웹후크: 있으면 모든 알림을 디스코드 채널에도 보낸다
		DiscordWebhook: os.Getenv("DISCORD_WEBHOOK_URL"),
		// 러너에서는 키 경로가 러너 안이라, 알림에는 맥에서 쓸 경로(예: ~/.ssh/oci_ed25519)를 보여 준다
		SSHKeyHint: os.Getenv("SSH_KEY_HINT"),
		ConfigFile: env("OCI_CLI_CONFIG_FILE", filepath.Join(home, ".oci", "config")),
		DefaultJob: Job{
			ID:    env("JOB_ID", "default"),
			Shape: env("SHAPE", "VM.Standard.A1.Flex"),
			// Always Free A1 한도: 합계 2 OCPU / 12GB (넘으면 A1 이 모두 중지되고 30일 뒤 삭제된다고 문서에 경고돼 있음)
			OCPUs:       float32(envNum("OCPUS", 2)),
			MemoryGB:    float32(envNum("MEMORY_GB", 12)),
			BootGB:      int64(envNum("BOOT_GB", 50)),
			DisplayName: env("DISPLAY_NAME", "a1-free"),
			OSName:      env("OS_NAME", "Canonical Ubuntu"),
			OSVersion:   env("OS_VERSION", "24.04"),
			ImageID:     os.Getenv("IMAGE_ID"),
			Token:       os.Getenv("SEARCH_TOKEN"),
		},
	}
}

// 작업 목록: JOBS_FILE 이 있으면 그 목록, 없으면 환경변수로 만든 작업 하나.
func loadJobs(cfg Config) ([]*Job, error) {
	if cfg.JobsFile == "" {
		j := cfg.DefaultJob
		return []*Job{&j}, nil
	}
	data, err := os.ReadFile(cfg.JobsFile)
	if err != nil {
		return nil, err
	}
	var raw []Job
	if err := json.Unmarshal(data, &raw); err != nil {
		return nil, fmt.Errorf("%s: %w", cfg.JobsFile, err)
	}
	d := cfg.DefaultJob
	var jobs []*Job
	for i := range raw {
		j := raw[i]
		if j.ID == "" {
			j.ID = fmt.Sprintf("job%d", i+1)
		}
		if j.Shape == "" {
			j.Shape = d.Shape
		}
		if j.OCPUs == 0 {
			j.OCPUs = d.OCPUs
		}
		if j.MemoryGB == 0 {
			j.MemoryGB = d.MemoryGB
		}
		if j.BootGB == 0 {
			j.BootGB = d.BootGB
		}
		if j.DisplayName == "" {
			j.DisplayName = j.ID
		}
		if j.OSName == "" {
			j.OSName = d.OSName
		}
		if j.OSVersion == "" {
			j.OSVersion = d.OSVersion
		}
		jobs = append(jobs, &j)
	}
	if len(jobs) == 0 {
		return nil, errors.New("작업 목록이 비어 있습니다")
	}
	return jobs, nil
}

// ---------- 공용 간격 조절기 (AIMD) ----------

// Pacer 는 테넌시 전체가 나눠 쓰는 요청 간격이다.
// 429 → 2배 (최대 900초), 정상 응답 → 25%씩 줄여 INTERVAL 까지.
type Pacer struct {
	base, cur int
}

func newPacer(base int) *Pacer { return &Pacer{base: base, cur: base} }

func (p *Pacer) throttled() { p.cur = min(p.cur*2, maxInterval) }

func (p *Pacer) ok() { p.cur = max(p.base, p.cur*3/4) }

// next 는 다음 요청까지 기다릴 초. 지터는 0~14초인데, 기본 간격이 짧으면(--mock 등) 그에 맞게 줄인다.
func (p *Pacer) next() int { return p.cur + rand.Intn(min(jitterMaxSeconds, p.base/4+1)) }

// ---------- 출력 ----------

type Engine struct {
	cfg     Config
	logf    *rotFile // 사람용 로그 (10MB 넘으면 .1 로 돌려씀)
	rec     *rotFile // 수치 기록 attempts.jsonl (--stats 가 읽음)
	pacing  string   // 기록을 껐을 때 마지막 시도 한 줄만 남기는 파일 (pacingPath)
	jobs    []*Job
	pacer   *Pacer
	tenancy string
	region  string
	hint    string
	cloud   Cloud // 진짜 OCI(ociCloud) 또는 --mock(mockCloud)
	quiet   bool  // --mock: 맥 알림·디스코드·음성을 보내지 않는다
	ads     []string
	sshUser map[string]string
	attempt int
	lastTry time.Time // 직전 시도 시각: 기록의 gap(초) 계산용
}

func (e *Engine) log(format string, a ...any) {
	line := time.Now().Format("2006-01-02 15:04:05") + " " + fmt.Sprintf(format, a...)
	e.logf.WriteLine(line)
	if e.cfg.JSON {
		fmt.Fprintln(os.Stderr, line)
	} else {
		fmt.Println(line)
	}
}

// emit 은 셸 엔진과 같은 모양의 이벤트를 쓴다: {"ts":..., "type":"attempt", "job":"a1", ...}
// 같은 이벤트를 수치 기록(attempts.jsonl)에도 남긴다 (JSON 모드가 아니어도).
func (e *Engine) emit(typ string, job *Job, fields map[string]any) {
	now := time.Now()
	m := map[string]any{"ts": now.Unix(), "type": typ}
	if job != nil {
		m["job"] = job.ID
		m["name"] = job.DisplayName
		m["shape"] = job.Shape
	}
	for k, v := range fields {
		m[k] = v
	}
	if typ == "attempt" || typ == "launched" {
		m["interval"] = e.pacer.cur // 이 결과를 반영한 뒤의 공용 간격(초)
		if !e.lastTry.IsZero() {
			m["gap"] = int(now.Sub(e.lastTry).Seconds()) // 직전 시도와의 간격(초)
		}
		e.lastTry = now
	}
	e.record(m)
	if !e.cfg.JSON {
		return
	}
	b, _ := json.Marshal(m)
	fmt.Println(string(b))
}

func (e *Engine) notify(msg string) {
	if e.quiet {
		e.log("(알림 생략: --mock) %s", strings.ReplaceAll(msg, "\n", " / "))
		return
	}
	if _, err := exec.LookPath("osascript"); err == nil {
		_ = exec.Command("osascript", "-e",
			fmt.Sprintf(`display notification %q with title "Seatwatch" sound name "Glass"`, msg)).Run()
	}
	if e.cfg.NtfyTopic != "" {
		req, _ := http.NewRequest("POST", "https://ntfy.sh/"+e.cfg.NtfyTopic, strings.NewReader(msg))
		req.Header.Set("Title", "Seatwatch")
		c := http.Client{Timeout: 10 * time.Second}
		if resp, err := c.Do(req); err == nil {
			resp.Body.Close()
		}
	}
	if e.cfg.DiscordWebhook != "" {
		e.discord(msg)
	}
}

// discord 는 웹후크로 메시지를 보낸다. 실패해도 로그만 남기고 계속한다.
func (e *Engine) discord(msg string) {
	body, _ := json.Marshal(map[string]any{
		"username":         "Seatwatch",
		"content":          msg,
		"allowed_mentions": map[string]any{"parse": []string{}}, // @everyone 등 멘션 막기
	})
	req, err := http.NewRequest("POST", e.cfg.DiscordWebhook, bytes.NewReader(body))
	if err != nil {
		e.log("디스코드 알림 실패: %v", err)
		return
	}
	req.Header.Set("Content-Type", "application/json")
	c := http.Client{Timeout: 10 * time.Second}
	resp, err := c.Do(req)
	if err != nil {
		e.log("디스코드 알림 실패: %v", err)
		return
	}
	resp.Body.Close()
	if resp.StatusCode >= 300 {
		e.log("디스코드 알림 실패: HTTP %d", resp.StatusCode)
	}
}

// keyHint 는 알림에 보여 줄 SSH 개인키 경로.
func (e *Engine) keyHint() string {
	if e.cfg.SSHKeyHint != "" {
		return e.cfg.SSHKeyHint
	}
	return "~/.ssh/" + filepath.Base(strings.TrimSuffix(e.cfg.SSH, ".pub"))
}

// die 는 설정 자체가 잘못돼서 기다려도 소용없을 때만 쓴다.
func (e *Engine) die(format string, a ...any) {
	msg := fmt.Sprintf(format, a...)
	e.log("중단: %s", msg)
	e.emit("error", nil, map[string]any{"msg": msg})
	e.notify("중단: " + msg)
	os.Exit(1)
}

// ---------- 인증 ----------

func (e *Engine) provider() (common.ConfigurationProvider, error) {
	if e.cfg.Auth == "instance_principal" {
		e.hint = "러너 인스턴스의 동적 그룹과 정책(seatwatch-runner)을 확인하세요"
		return auth.InstancePrincipalConfigurationProvider()
	}
	e.hint = fmt.Sprintf("API 키 설정(%s [%s])과 콘솔에 등록한 공개키를 확인하세요", e.cfg.ConfigFile, e.cfg.Profile)
	if _, err := os.Stat(e.cfg.ConfigFile); err != nil {
		return nil, fmt.Errorf("%s 이 없습니다. 앱에서 오라클 계정 연결을 먼저 하세요", e.cfg.ConfigFile)
	}
	return common.CustomProfileConfigProvider(e.cfg.ConfigFile, e.cfg.Profile), nil
}

// ---------- OCI 오류 분류 ----------

type outcome int

const (
	noCapacity outcome = iota
	throttled
	unauthenticated
	limitExceeded
	transient
	unexpected
)

func classify(err error) (outcome, int, string) {
	if failure, ok := common.IsServiceError(err); ok {
		status, code, msg := failure.GetHTTPStatusCode(), failure.GetCode(), failure.GetMessage()
		lower := strings.ToLower(msg)
		switch {
		case strings.Contains(lower, "out of host capacity"), strings.Contains(lower, "out of capacity"):
			return noCapacity, status, msg
		case status == 429 || code == "TooManyRequests":
			return throttled, status, msg
		case status == 401 || code == "NotAuthenticated":
			return unauthenticated, status, msg
		case code == "LimitExceeded" || code == "QuotaExceeded":
			return limitExceeded, status, msg
		case status >= 500:
			return transient, status, msg
		default:
			return unexpected, status, msg
		}
	}
	return transient, 0, err.Error() // 네트워크 오류, 타임아웃 등
}

// ---------- 자동 설정 ----------

func ptr[T any](v T) *T { return &v }

// setup·findExisting·launch 는 Cloud 구현(진짜 OCI 또는 --mock)에 맡긴다.
func (e *Engine) setup(ctx context.Context) error { return e.cloud.Setup(ctx, e) }

func (e *Engine) findExisting(ctx context.Context, j *Job) string {
	return e.cloud.FindExisting(ctx, e, j)
}

func (e *Engine) launch(ctx context.Context, j *Job, ad string) (string, error) {
	return e.cloud.Launch(ctx, e, j, ad)
}

// setupWithRetry 는 준비가 될 때까지 60초부터 2배씩(최대 900초) 쉬며 다시 시도한다.
func (e *Engine) setupWithRetry(ctx context.Context, check bool) bool {
	backoff := setupBackoffMin
	for {
		err := e.setup(ctx)
		if err == nil {
			return true
		}
		if check {
			e.die("%v", err) // --check 는 한 번만 확인
		}
		e.log("준비 실패, %d초 뒤 다시 시도: %v", backoff, err)
		e.emit("attempt", nil, map[string]any{"result": "setup", "code": "SETUP", "msg": fmt.Sprintf("준비 실패 · %d초 쉬어감", backoff)})
		e.emit("wait", nil, map[string]any{"seconds": backoff})
		if !sleepCtx(ctx, time.Duration(backoff)*time.Second) {
			return false
		}
		backoff = min(backoff*2, setupBackoffMax)
	}
}

// sshKeyNames 는 ~/.ssh 에서 찾을 키 이름 순서. 이 프로젝트 키(oci_ed25519)를 먼저 보고, 없으면 OpenSSH 기본 이름을 최신 방식부터 본다.
// 맥 앱의 Runners.detectKey 와 같은 순서여야 한다.
var sshKeyNames = []string{"oci_ed25519", "id_ed25519", "id_rsa", "id_ecdsa"}

// SSH 공개키를 찾거나(없으면) 새로 만든다. 실제 시도할 때만 만든다.
func (e *Engine) ensureSSHKey(create bool) {
	home, _ := os.UserHomeDir()
	if e.cfg.SSH == "" {
		for _, name := range sshKeyNames {
			k := name + ".pub"
			p := filepath.Join(home, ".ssh", k)
			if _, err := os.Stat(p); err == nil {
				e.cfg.SSH = p
				return
			}
		}
		e.cfg.SSH = filepath.Join(home, ".ssh", "oci_ed25519.pub")
	}
	if _, err := os.Stat(e.cfg.SSH); err == nil || !create {
		return
	}
	_ = os.MkdirAll(filepath.Dir(e.cfg.SSH), 0o700)
	priv := strings.TrimSuffix(e.cfg.SSH, ".pub")
	if out, err := exec.Command("ssh-keygen", "-t", "ed25519", "-N", "", "-C", "oci-seatwatch", "-f", priv).CombinedOutput(); err != nil {
		e.die("SSH 키 생성 실패: %s", strings.TrimSpace(string(out)))
	}
	e.log("SSH 키를 새로 만들었습니다: %s", priv)
}

// ---------- 성공 처리 ----------

// 인스턴스가 RUNNING 이 될 때까지 기다린 뒤 공인 IP 를 알려준다.
// waitRunning 이 false 면(시작할 때 이미 있던 서버) 켜질 때까지 기다리지 않고 지금 상태로 바로 알린다.
// 콘솔에서 꺼 둔 서버를 15분 동안 기다리며 앱을 "찾는 중"에 묶어 두지 않으려고.
func (e *Engine) reportInstance(ctx context.Context, j *Job, id string, waitRunning bool) (ip, user string) {
	var created string
	deadline := time.Now()
	if waitRunning {
		deadline = deadline.Add(15 * time.Minute)
	}
	for {
		var running bool
		created, running, ip = e.cloud.Describe(ctx, e, id)
		if running || !time.Now().Before(deadline) {
			break
		}
		if !sleepCtx(ctx, 10*time.Second) {
			return "", ""
		}
	}
	key := strings.TrimSuffix(e.cfg.SSH, ".pub")
	user = e.sshUser[j.ID]
	if ip != "" {
		e.log("[%s] 공인 IP: %s", j.ID, ip)
		e.log("[%s] 접속: ssh -i %s %s@%s", j.ID, key, user, ip)
	} else {
		e.log("[%s] 공인 IP: 확인 실패 (콘솔에서 확인)", j.ID)
	}
	e.emit("success", j, map[string]any{
		"id": id, "name": j.DisplayName, "ip": ip, "user": user,
		"key": key, "created": created, "region": e.region,
	})
	j.done = true
	return ip, user
}

func (e *Engine) onSuccess(ctx context.Context, j *Job, id string) {
	e.log("🎉 [%s] 인스턴스 생성 성공: %s", j.ID, id)
	e.emit("launched", j, map[string]any{"id": id})
	e.notify(fmt.Sprintf("🎉 %s 서버를 확보했어요! (%s, %d번째 시도) 부팅 중…", j.DisplayName, j.Shape, e.attempt))
	ip, user := e.reportInstance(ctx, j, id, true)
	if ip != "" {
		e.notify(fmt.Sprintf("✅ %s 켜졌어요 · %s\n접속: ssh -i %s %s@%s", j.DisplayName, ip, e.keyHint(), user, ip))
	} else {
		e.notify(fmt.Sprintf("✅ %s 켜졌어요. 공인 IP는 콘솔에서 확인하세요", j.DisplayName))
	}
	if _, err := exec.LookPath("say"); err == nil && !e.quiet {
		_ = exec.Command("say", "Oracle instance ready").Run()
	}
}

// ---------- 재시도 루프 ----------

func sleepCtx(ctx context.Context, d time.Duration) bool {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-t.C:
		return true
	}
}

type slot struct {
	job *Job
	ad  string
}

// nextSlot 은 쉬는 중이 아닌 작업 × 가용 도메인을 차례로 하나씩 돌려준다.
// 모두 쉬는 중이면 가장 먼저 깨어나는 시각을 돌려준다.
func (e *Engine) nextSlot(cursor *int) (*slot, time.Time) {
	var slots []slot
	for _, j := range e.jobs {
		if j.done {
			continue
		}
		for _, ad := range e.ads {
			slots = append(slots, slot{j, ad})
		}
	}
	var earliest time.Time
	now := time.Now()
	for i := 0; i < len(slots); i++ {
		s := slots[(*cursor+i)%len(slots)]
		if !s.job.coolUntil.After(now) {
			*cursor = (*cursor + i + 1) % len(slots)
			return &s, time.Time{}
		}
		if earliest.IsZero() || s.job.coolUntil.Before(earliest) {
			earliest = s.job.coolUntil
		}
	}
	return nil, earliest
}

func (e *Engine) pending() int {
	n := 0
	for _, j := range e.jobs {
		if !j.done {
			n++
		}
	}
	return n
}

func (e *Engine) run(ctx context.Context) {
	names := make([]string, 0, len(e.jobs))
	for _, j := range e.jobs {
		names = append(names, j.ID)
	}
	e.log("시작: 작업 %d개(%s) × 가용 도메인 %d개, 공용 간격 %ds", len(e.jobs), strings.Join(names, ", "), len(e.ads), e.cfg.Interval)
	if !e.resumePacing(ctx) { // 재시작 직후 첫 요청이 429 에 걸리지 않게 직전 시도 간격을 이어받는다
		return
	}

	cursor := 0
	for e.pending() > 0 {
		if e.cfg.ParentCheck && os.Getppid() == 1 { // 맥 앱이 사라졌으면 같이 끝낸다
			os.Exit(0)
		}

		s, wakeAt := e.nextSlot(&cursor)
		if s == nil { // 모든 작업이 쉬는 중
			d := time.Until(wakeAt)
			e.emit("wait", nil, map[string]any{"seconds": int(d.Seconds())})
			if !sleepCtx(ctx, d) {
				return
			}
			continue
		}

		e.attempt++
		j, ad := s.job, s.ad
		adShort := ad[strings.LastIndex(ad, ":")+1:]

		id, err := e.launch(ctx, j, ad)
		if ctx.Err() != nil {
			return
		}
		if err == nil {
			e.pacer.ok()
			e.onSuccess(ctx, j, id)
			continue
		}

		kind, status, msg := classify(err)
		code := strconv.Itoa(status)
		if status == 0 {
			code = "ERR"
		}
		switch kind {
		case noCapacity:
			e.pacer.ok()
			e.log("#%d [%s] %s 자리 없음", e.attempt, j.ID, adShort)
			e.emit("attempt", j, map[string]any{"result": "capacity", "code": code, "msg": "Out of host capacity"})
		case throttled:
			e.pacer.throttled()
			e.log("#%d [%s] 요청 과다(429) → 공용 간격 %ds", e.attempt, j.ID, e.pacer.cur)
			e.emit("attempt", j, map[string]any{"result": "throttled", "code": "429", "msg": fmt.Sprintf("요청 과다 · %d초 쉬어감", e.pacer.cur)})
		case unauthenticated:
			// 인증은 모든 작업이 같이 쓰므로 전부 쉰다
			until := time.Now().Add(authCooldown)
			for _, other := range e.jobs {
				other.coolUntil = until
			}
			e.log("#%d 인증 실패 → %s 쉬어감. %s", e.attempt, authCooldown, e.hint)
			e.emit("attempt", j, map[string]any{"result": "auth", "code": "401", "msg": "인증 실패 · 10분 쉬어감"})
			e.notify("인증 실패: 10분 쉬었다가 다시 시도해요. " + e.hint)
		case limitExceeded:
			j.coolUntil = time.Now().Add(limitCooldown)
			e.log("#%d [%s] 한도 초과 → %s 쉬어감: %s", e.attempt, j.ID, limitCooldown, msg)
			e.emit("attempt", j, map[string]any{"result": "limit", "code": code, "msg": "한도 초과 · 30분 쉬어감"})
			e.notify(fmt.Sprintf("%s 한도 초과: 30분 쉬었다가 다시 시도해요. %s", j.DisplayName, msg))
		case transient:
			// 일시 오류: 혹시 실제로는 만들어졌는지 확인해서 중복 생성을 막는다
			if existing := e.findExisting(ctx, j); existing != "" {
				e.onSuccess(ctx, j, existing)
				continue
			}
			e.log("#%d [%s] 일시 오류, 계속 재시도: %s", e.attempt, j.ID, msg)
			e.emit("attempt", j, map[string]any{"result": "transient", "code": code, "msg": "일시 오류 · " + msg})
		default:
			j.coolUntil = time.Now().Add(unknownCooldown)
			e.log("#%d [%s] 예상하지 못한 오류 → %s 쉬어감: %s", e.attempt, j.ID, unknownCooldown, msg)
			e.emit("attempt", j, map[string]any{"result": "unknown", "code": code, "msg": "예상 못한 오류 · 5분 쉬어감 · " + msg})
		}

		if e.pending() == 0 {
			break
		}
		next := e.pacer.next()
		e.emit("wait", nil, map[string]any{"seconds": next})
		if !sleepCtx(ctx, time.Duration(next)*time.Second) {
			return
		}
	}
}

func main() {
	cfg := loadConfig()
	check, mock, stats, csvOut := false, os.Getenv("SEATWATCH_MOCK") == "1", false, false
	query, queryID := "", ""
	args := os.Args[1:]
	for i := 0; i < len(args); i++ {
		switch a := args[i]; a {
		case "--check":
			check = true
		case "--mock":
			mock = true
		case "--stats":
			stats = true
		case "--csv":
			csvOut = true
		case "--servers":
			query = "servers"
		case "--metrics":
			query = "metrics"
			if i+1 < len(args) {
				i++
				queryID = args[i]
			}
		default:
			fmt.Fprintf(os.Stderr, "알 수 없는 옵션: %s (쓸 수 있는 것: --check, --mock, --stats [--csv], --servers, --metrics <서버 ID>)\n", a)
			os.Exit(2)
		}
	}
	if query != "" {
		// 앱 서버 목록·회수 지표용 일회성 조회: 엔진을 돌리지 않고 결과 JSON 한 줄만 낸다
		if err := runQuery(os.Stdout, &Engine{cfg: cfg}, query, queryID); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	var cloud Cloud = &ociCloud{}
	if mock {
		// 오라클을 부르지 않는 가짜 클라우드: 앱 화면·엔진 흐름 시험용
		m := newMockCloud()
		cloud = m
		cfg.Interval = m.wait
		if os.Getenv("LOG_FILE") == "" {
			cfg.LogFile = filepath.Join(filepath.Dir(cfg.LogFile), "seatwatch-mock.log")
		}
		if os.Getenv("STATS_FILE") == "" {
			cfg.StatsFile = filepath.Join(filepath.Dir(cfg.StatsFile), "attempts-mock.jsonl")
		}
	}
	if stats || csvOut {
		// 수치 기록 집계: 엔진을 돌리지 않고 attempts.jsonl(.1 포함)만 읽는다
		if err := runStats(os.Stdout, cfg.StatsFile, csvOut); err != nil {
			fmt.Fprintln(os.Stderr, "집계 실패:", err)
			os.Exit(1)
		}
		return
	}

	e := &Engine{cfg: cfg, pacer: newPacer(cfg.Interval), cloud: cloud, quiet: mock,
		logf: openRotFile(cfg.LogFile, recordMaxBytes)}
	if !check && cfg.Record { // --check 는 아무것도 기록하지 않고, 설정에서 끄면(SEATWATCH_RECORD=0) 남기지 않는다
		e.rec = openRotFile(cfg.StatsFile, recordMaxBytes)
	} else if !check {
		e.pacing = pacingPath(cfg.StatsFile) // 기록을 꺼도 간격 조절용 마지막 시도 시각은 남긴다
	}

	jobs, err := loadJobs(cfg)
	if err != nil {
		e.die("작업 목록을 읽지 못했습니다: %v", err)
	}
	e.jobs = jobs

	// 일시정지(SIGTERM)·Ctrl+C 를 받으면 기다리던 중이라도 바로 멈춘다
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	stopped := func() {
		e.log("중단됨 (총 %d회 시도)", e.attempt)
		e.emit("stopped", nil, nil)
		os.Exit(130)
	}

	if !e.setupWithRetry(ctx, check) {
		stopped()
	}
	e.ensureSSHKey(!check && !mock)

	first := e.jobs[0]
	if cfg.JSON {
		// 앱은 config 이벤트 하나를 기준으로 화면을 그린다 (작업이 여럿이면 첫 작업 기준 + jobs 목록)
		ids := make([]string, 0, len(e.jobs))
		for _, j := range e.jobs {
			ids = append(ids, j.ID)
		}
		e.emit("config", first, map[string]any{
			"region": e.region, "ad": e.ads[0], "shape": first.Shape,
			"ocpus": first.OCPUs, "memory": first.MemoryGB, "os": first.OSName + " " + first.OSVersion,
			"name": first.DisplayName, "interval": cfg.Interval, "profile": cfg.Profile, "jobs": ids,
			// 앱은 표식이 바뀐 config 를 새 찾기의 시작으로 보고 수치를 새로 센다 (원격 기록을 다시 읽을 때 앞 찾기와 섞이지 않게)
			"token": first.Token,
		})
	} else {
		authLabel := "API 키 인증"
		if cfg.Auth == "instance_principal" {
			authLabel = "인스턴스 주체 인증"
		}
		fmt.Printf("프로필      : %s (%s), %s\n", cfg.Profile, e.region, authLabel)
		fmt.Printf("가용 도메인 : %s\n", strings.Join(e.ads, " "))
		fmt.Printf("서브넷      : %s\n", e.cfg.SubnetID)
		fmt.Printf("SSH 공개키  : %s\n", e.cfg.SSH)
		fmt.Printf("간격        : 공용 %ds (429면 2배, 최대 %ds, +랜덤 0~14s)\n", cfg.Interval, maxInterval)
		fmt.Printf("로그        : %s\n", cfg.LogFile)
		for _, j := range e.jobs {
			fmt.Printf("작업 [%s]  : %s · %s %s · 이름 %s\n            이미지 %s\n", j.ID, j.spec(), j.OSName, j.OSVersion, j.DisplayName, j.ImageID)
		}
	}

	for _, j := range e.jobs {
		if existing := e.findExisting(ctx, j); existing != "" {
			if j.Token != "" {
				e.log("[%s] 이번 찾기로 이미 만든 인스턴스가 있습니다: %s", j.ID, existing)
			} else {
				e.log("[%s] 이미 '%s' 인스턴스가 있습니다: %s", j.ID, j.DisplayName, existing)
			}
			if check {
				j.done = true
			} else {
				e.reportInstance(ctx, j, existing, false)
			}
		}
	}
	if check {
		if !cfg.JSON {
			fmt.Println("설정 확인 끝 (--check: 아무것도 만들지 않음)")
		}
		return
	}

	e.run(ctx)
	if errors.Is(ctx.Err(), context.Canceled) {
		stopped()
	}
	e.log("모든 작업 완료 (총 %d회 시도)", e.attempt)
}
