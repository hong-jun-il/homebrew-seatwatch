// Seatwatch 엔진 (Go 버전): OCI 인스턴스 자리 잡기.
//
// engine/seatwatch-engine.sh 와 같은 환경변수·같은 JSON 이벤트를 쓴다. 그래서 맥 앱은 엔진 경로만 바꾸면 된다.
//
//	seatwatch-engine           재시도 시작
//	seatwatch-engine --check   설정만 확인 (아무것도 만들지 않음)
//
// SEATWATCH_JSON=1 이면 stdout 에 한 줄짜리 JSON 이벤트만 쓰고, 사람용 로그는 stderr 로 보낸다.
package main

import (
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
	"github.com/oracle/oci-go-sdk/v65/core"
	"github.com/oracle/oci-go-sdk/v65/identity"
)

// ---------- 설정 ----------

type Config struct {
	Profile, Shape, DisplayName, OSName, OSVersion string
	OCPUs, MemoryGB                                float32
	BootGB                                         int64
	Interval                                       int
	CompartmentID, SubnetID, ImageID, SSHKey       string
	LogFile                                        string
	JSON, ParentCheck                              bool
	Auth, TenancyID, NtfyTopic                     string
	ConfigFile                                     string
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
	return Config{
		Profile:       env("PROFILE", "seatwatch"),
		Shape:         env("SHAPE", "VM.Standard.A1.Flex"),
		OCPUs:         float32(envNum("OCPUS", 4)),
		MemoryGB:      float32(envNum("MEMORY_GB", 24)),
		BootGB:        int64(envNum("BOOT_GB", 50)),
		DisplayName:   env("DISPLAY_NAME", "a1-free"),
		OSName:        env("OS_NAME", "Canonical Ubuntu"),
		OSVersion:     env("OS_VERSION", "24.04"),
		Interval:      int(envNum("INTERVAL", 60)),
		CompartmentID: os.Getenv("COMPARTMENT_ID"),
		SubnetID:      os.Getenv("SUBNET_ID"),
		ImageID:       os.Getenv("IMAGE_ID"),
		SSHKey:        os.Getenv("SSH_KEY"),
		LogFile:       env("LOG_FILE", defLog),
		JSON:          os.Getenv("SEATWATCH_JSON") == "1",
		ParentCheck:   os.Getenv("SEATWATCH_PARENT_CHECK") == "1",
		Auth:          os.Getenv("OCI_AUTH"),
		TenancyID:     os.Getenv("TENANCY_ID"),
		NtfyTopic:     os.Getenv("NTFY_TOPIC"),
		ConfigFile:    env("OCI_CLI_CONFIG_FILE", filepath.Join(home, ".oci", "config")),
	}
}

// ---------- 출력 ----------

type Engine struct {
	cfg      Config
	logf     *os.File
	tenancy  string
	region   string
	compute  core.ComputeClient
	vnet     core.VirtualNetworkClient
	ident    identity.IdentityClient
	ads      []string
	sshUser  string
	attempts int
}

func (e *Engine) log(format string, a ...any) {
	line := time.Now().Format("2006-01-02 15:04:05") + " " + fmt.Sprintf(format, a...)
	if e.logf != nil {
		fmt.Fprintln(e.logf, line)
	}
	if e.cfg.JSON {
		fmt.Fprintln(os.Stderr, line)
	} else {
		fmt.Println(line)
	}
}

// emit 은 셸 엔진과 같은 모양의 이벤트를 쓴다: {"ts":..., "type":"attempt", ...}
func (e *Engine) emit(typ string, fields map[string]any) {
	if !e.cfg.JSON {
		return
	}
	m := map[string]any{"ts": time.Now().Unix(), "type": typ}
	for k, v := range fields {
		m[k] = v
	}
	b, _ := json.Marshal(m)
	fmt.Println(string(b))
}

func (e *Engine) notify(msg string) {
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
}

func (e *Engine) die(format string, a ...any) {
	msg := fmt.Sprintf(format, a...)
	e.log("중단: %s", msg)
	e.emit("error", map[string]any{"msg": msg})
	e.notify("중단: " + msg)
	os.Exit(1)
}

// ---------- 인증 ----------

func (e *Engine) provider() (common.ConfigurationProvider, string) {
	if e.cfg.Auth == "instance_principal" {
		p, err := auth.InstancePrincipalConfigurationProvider()
		if err != nil {
			e.die("인스턴스 주체 인증을 만들지 못했습니다: %v", err)
		}
		return p, "러너 인스턴스의 동적 그룹과 정책(seatwatch-runner)을 확인하세요"
	}
	if _, err := os.Stat(e.cfg.ConfigFile); err != nil {
		e.die("%s 이 없습니다. seatwatch-setup.sh 로 먼저 설정하세요", e.cfg.ConfigFile)
	}
	hint := fmt.Sprintf("API 키 설정(%s [%s])과 콘솔에 등록한 공개키를 확인하세요", e.cfg.ConfigFile, e.cfg.Profile)
	return common.CustomProfileConfigProvider(e.cfg.ConfigFile, e.cfg.Profile), hint
}

// ---------- OCI 오류 분류 ----------

type outcome int

const (
	noCapacity outcome = iota
	throttled
	unauthenticated
	limitExceeded
	transient
	fatal
)

func classify(err error) (outcome, int, string) {
	if failure, ok := common.IsServiceError(err); ok {
		status, code, msg := failure.GetHTTPStatusCode(), failure.GetCode(), failure.GetMessage()
		switch {
		case strings.Contains(strings.ToLower(msg), "out of host capacity"), strings.Contains(strings.ToLower(msg), "out of capacity"):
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
			return fatal, status, msg
		}
	}
	// 네트워크 오류, 타임아웃 등
	return transient, 0, err.Error()
}

// ---------- 자동 설정 ----------

func ptr[T any](v T) *T { return &v }

func (e *Engine) setup(ctx context.Context) {
	p, hint := e.provider()

	var err error
	if e.tenancy, err = p.TenancyOCID(); err != nil || e.tenancy == "" {
		if e.cfg.TenancyID == "" {
			e.die("테넌시 ID를 알 수 없습니다: %v", err)
		}
		e.tenancy = e.cfg.TenancyID
	}
	if e.region, err = p.Region(); err != nil {
		e.die("지역을 알 수 없습니다: %v", err)
	}
	if e.cfg.CompartmentID == "" {
		e.cfg.CompartmentID = e.tenancy
	}

	if e.compute, err = core.NewComputeClientWithConfigurationProvider(p); err != nil {
		e.die("컴퓨트 클라이언트: %v", err)
	}
	if e.vnet, err = core.NewVirtualNetworkClientWithConfigurationProvider(p); err != nil {
		e.die("네트워크 클라이언트: %v", err)
	}
	if e.ident, err = identity.NewIdentityClientWithConfigurationProvider(p); err != nil {
		e.die("IAM 클라이언트: %v", err)
	}

	adResp, err := e.ident.ListAvailabilityDomains(ctx, identity.ListAvailabilityDomainsRequest{CompartmentId: &e.tenancy})
	if err != nil || len(adResp.Items) == 0 {
		e.die("가용 도메인 목록을 못 가져왔습니다. %s", hint)
	}
	for _, ad := range adResp.Items {
		e.ads = append(e.ads, *ad.Name)
	}

	if e.cfg.SubnetID == "" {
		sr, err := e.vnet.ListSubnets(ctx, core.ListSubnetsRequest{CompartmentId: &e.cfg.CompartmentID})
		if err == nil {
			for _, s := range sr.Items {
				if s.LifecycleState == core.SubnetLifecycleStateAvailable && s.ProhibitPublicIpOnVnic != nil && !*s.ProhibitPublicIpOnVnic {
					e.cfg.SubnetID = *s.Id
					break
				}
			}
		}
		if e.cfg.SubnetID == "" {
			e.die("공인 서브넷이 없습니다. 콘솔 > Networking > VCN > 'Start VCN Wizard' (인터넷 연결 포함)로 먼저 만드세요")
		}
	}

	if e.cfg.ImageID == "" {
		ir, err := e.compute.ListImages(ctx, core.ListImagesRequest{
			CompartmentId:          &e.cfg.CompartmentID,
			OperatingSystem:        &e.cfg.OSName,
			OperatingSystemVersion: &e.cfg.OSVersion,
			Shape:                  &e.cfg.Shape,
			SortBy:                 core.ListImagesSortByTimecreated,
			SortOrder:              core.ListImagesSortOrderDesc,
		})
		if err == nil {
			for _, img := range ir.Items {
				if img.DisplayName != nil && !strings.Contains(*img.DisplayName, "Minimal") {
					e.cfg.ImageID = *img.Id
					break
				}
			}
		}
		if e.cfg.ImageID == "" {
			e.die("%s %s (%s) 이미지를 못 찾았습니다. OS_VERSION 이나 IMAGE_ID 를 지정하세요", e.cfg.OSName, e.cfg.OSVersion, e.cfg.Shape)
		}
	}

	e.sshUser = "ubuntu"
	if strings.Contains(e.cfg.OSName, "Oracle") {
		e.sshUser = "opc"
	}
}

// SSH 공개키를 찾거나(없으면) 새로 만든다. 실제 시도할 때만 만든다.
func (e *Engine) ensureSSHKey(create bool) {
	home, _ := os.UserHomeDir()
	if e.cfg.SSHKey == "" {
		for _, k := range []string{"id_ed25519.pub", "id_rsa.pub", "id_ecdsa.pub", "oci_ed25519.pub"} {
			p := filepath.Join(home, ".ssh", k)
			if _, err := os.Stat(p); err == nil {
				e.cfg.SSHKey = p
				return
			}
		}
		e.cfg.SSHKey = filepath.Join(home, ".ssh", "oci_ed25519.pub")
	}
	if _, err := os.Stat(e.cfg.SSHKey); err == nil || !create {
		return
	}
	_ = os.MkdirAll(filepath.Dir(e.cfg.SSHKey), 0o700)
	priv := strings.TrimSuffix(e.cfg.SSHKey, ".pub")
	if out, err := exec.Command("ssh-keygen", "-t", "ed25519", "-N", "", "-C", "oci-"+e.cfg.DisplayName, "-f", priv).CombinedOutput(); err != nil {
		e.die("SSH 키 생성 실패: %s", strings.TrimSpace(string(out)))
	}
	e.log("SSH 키를 새로 만들었습니다: %s", priv)
}

func (e *Engine) findExisting(ctx context.Context) string {
	r, err := e.compute.ListInstances(ctx, core.ListInstancesRequest{
		CompartmentId: &e.cfg.CompartmentID,
		DisplayName:   &e.cfg.DisplayName,
	})
	if err != nil {
		return ""
	}
	for _, in := range r.Items {
		if in.LifecycleState != core.InstanceLifecycleStateTerminating && in.LifecycleState != core.InstanceLifecycleStateTerminated {
			return *in.Id
		}
	}
	return ""
}

// ---------- 성공 처리 ----------

// 인스턴스가 RUNNING 이 될 때까지 기다린 뒤 공인 IP 를 알려준다.
func (e *Engine) reportInstance(ctx context.Context, id string) {
	var created string
	deadline := time.Now().Add(15 * time.Minute)
	for time.Now().Before(deadline) {
		r, err := e.compute.GetInstance(ctx, core.GetInstanceRequest{InstanceId: &id})
		if err == nil {
			if r.TimeCreated != nil {
				created = r.TimeCreated.Format(time.RFC3339)
			}
			if r.LifecycleState == core.InstanceLifecycleStateRunning {
				break
			}
		}
		if !sleepCtx(ctx, 10*time.Second) {
			return
		}
	}

	ip := ""
	if va, err := e.compute.ListVnicAttachments(ctx, core.ListVnicAttachmentsRequest{CompartmentId: &e.cfg.CompartmentID, InstanceId: &id}); err == nil && len(va.Items) > 0 && va.Items[0].VnicId != nil {
		if v, err := e.vnet.GetVnic(ctx, core.GetVnicRequest{VnicId: va.Items[0].VnicId}); err == nil && v.PublicIp != nil {
			ip = *v.PublicIp
		}
	}
	key := strings.TrimSuffix(e.cfg.SSHKey, ".pub")
	if ip != "" {
		e.log("공인 IP: %s", ip)
		e.log("접속: ssh -i %s %s@%s", key, e.sshUser, ip)
	} else {
		e.log("공인 IP: 확인 실패 (콘솔에서 확인)")
	}
	e.emit("success", map[string]any{
		"id": id, "name": e.cfg.DisplayName, "ip": ip, "user": e.sshUser,
		"key": key, "created": created, "region": e.region,
	})
}

func (e *Engine) onSuccess(ctx context.Context, id string) {
	e.log("🎉 인스턴스 생성 성공: %s", id)
	e.emit("launched", map[string]any{"id": id})
	e.notify("인스턴스를 잡았습니다! 부팅 중...")
	e.reportInstance(ctx, id)
	e.notify("서버가 켜졌습니다. Seatwatch에서 접속 정보를 확인하세요")
	if _, err := exec.LookPath("say"); err == nil {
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

func (e *Engine) launch(ctx context.Context, ad string) (string, error) {
	key, err := os.ReadFile(e.cfg.SSHKey)
	if err != nil {
		e.die("SSH 공개키를 읽지 못했습니다: %s", e.cfg.SSHKey)
	}
	noRetry := common.NoRetryPolicy() // SDK 자체 재시도 끔: 간격은 이 루프가 관리한다
	r, err := e.compute.LaunchInstance(ctx, core.LaunchInstanceRequest{
		LaunchInstanceDetails: core.LaunchInstanceDetails{
			AvailabilityDomain: &ad,
			CompartmentId:      &e.cfg.CompartmentID,
			Shape:              &e.cfg.Shape,
			DisplayName:        &e.cfg.DisplayName,
			ShapeConfig:        &core.LaunchInstanceShapeConfigDetails{Ocpus: &e.cfg.OCPUs, MemoryInGBs: &e.cfg.MemoryGB},
			SourceDetails:      core.InstanceSourceViaImageDetails{ImageId: &e.cfg.ImageID, BootVolumeSizeInGBs: &e.cfg.BootGB},
			CreateVnicDetails:  &core.CreateVnicDetails{SubnetId: &e.cfg.SubnetID, AssignPublicIp: ptr(true)},
			Metadata:           map[string]string{"ssh_authorized_keys": strings.TrimSpace(string(key))},
		},
		RequestMetadata: common.RequestMetadata{RetryPolicy: &noRetry},
	})
	if err != nil {
		return "", err
	}
	return *r.Id, nil
}

func (e *Engine) run(ctx context.Context) {
	wait := e.cfg.Interval
	e.log("시작: %d개 가용 도메인에서 %ds 간격으로 재시도", len(e.ads), e.cfg.Interval)

	for {
		for _, ad := range e.ads {
			e.attempts++
			if e.cfg.ParentCheck && os.Getppid() == 1 { // 맥 앱이 사라졌으면 같이 끝낸다
				os.Exit(0)
			}
			adShort := ad[strings.LastIndex(ad, ":")+1:]

			id, err := e.launch(ctx, ad)
			if ctx.Err() != nil {
				return
			}
			if err == nil {
				e.onSuccess(ctx, id)
				os.Exit(0)
			}

			kind, status, msg := classify(err)
			code := strconv.Itoa(status)
			if status == 0 {
				code = "ERR"
			}
			switch kind {
			case noCapacity:
				wait = e.cfg.Interval
				e.log("#%d %s 자리 없음", e.attempts, adShort)
				e.emit("attempt", map[string]any{"code": code, "msg": "Out of host capacity"})
			case throttled:
				wait = min(wait*2, 600)
				e.log("#%d 요청 과다(429) → 간격을 %ds 로 늘림", e.attempts, wait)
				e.emit("attempt", map[string]any{"code": "429", "msg": fmt.Sprintf("요청 과다 · %d초 쉬어감", wait)})
			case unauthenticated:
				e.emit("attempt", map[string]any{"code": "401", "msg": "인증 실패"})
				_, hint := e.provider()
				e.die("인증 실패. %s", hint)
			case limitExceeded:
				e.emit("attempt", map[string]any{"code": code, "msg": "한도 초과"})
				e.die("한도 초과: %s (이미 무료 한도만큼 쓰고 있거나, OCPU/메모리를 줄여야 함)", msg)
			case transient:
				// 일시 오류: 혹시 실제로는 만들어졌는지 확인해서 중복 생성을 막는다
				if existing := e.findExisting(ctx); existing != "" {
					e.onSuccess(ctx, existing)
					os.Exit(0)
				}
				e.log("#%d 일시 오류, 계속 재시도: %s", e.attempts, msg)
				e.emit("attempt", map[string]any{"code": code, "msg": "일시 오류 · " + msg})
			default:
				e.emit("attempt", map[string]any{"code": code, "msg": msg})
				e.die("예상하지 못한 오류: %s", msg)
			}
		}

		next := wait + rand.Intn(15)
		e.emit("wait", map[string]any{"seconds": next})
		if !sleepCtx(ctx, time.Duration(next)*time.Second) {
			return
		}
	}
}

func main() {
	cfg := loadConfig()
	check := len(os.Args) > 1 && os.Args[1] == "--check"

	_ = os.MkdirAll(filepath.Dir(cfg.LogFile), 0o755)
	logf, _ := os.OpenFile(cfg.LogFile, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	e := &Engine{cfg: cfg, logf: logf}

	// 일시정지(SIGTERM)·Ctrl+C 를 받으면 기다리던 중이라도 바로 멈춘다
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	e.setup(ctx)
	e.ensureSSHKey(!check)

	if cfg.JSON {
		e.emit("config", map[string]any{
			"region": e.region, "ad": e.ads[0], "shape": cfg.Shape,
			"ocpus": e.cfg.OCPUs, "memory": e.cfg.MemoryGB, "os": cfg.OSName + " " + cfg.OSVersion,
			"name": cfg.DisplayName, "interval": cfg.Interval, "profile": cfg.Profile,
		})
	} else {
		authLabel := "API 키 인증"
		if cfg.Auth == "instance_principal" {
			authLabel = "인스턴스 주체 인증"
		}
		fmt.Printf("프로필      : %s (%s), %s\n", cfg.Profile, e.region, authLabel)
		fmt.Printf("가용 도메인 : %s\n", strings.Join(e.ads, " "))
		fmt.Printf("셰이프      : %s  (%g OCPU / %gGB, 부트 %dGB)\n", cfg.Shape, cfg.OCPUs, cfg.MemoryGB, cfg.BootGB)
		fmt.Printf("이미지      : %s %s  %s\n", cfg.OSName, cfg.OSVersion, e.cfg.ImageID)
		fmt.Printf("서브넷      : %s\n", e.cfg.SubnetID)
		fmt.Printf("SSH 공개키  : %s\n", e.cfg.SSHKey)
		fmt.Printf("이름        : %s\n", cfg.DisplayName)
		fmt.Printf("간격        : %ds (+랜덤 0~14s)\n", cfg.Interval)
		fmt.Printf("로그        : %s\n", cfg.LogFile)
	}

	if existing := e.findExisting(ctx); existing != "" {
		e.log("이미 '%s' 인스턴스가 있습니다: %s", cfg.DisplayName, existing)
		if !check {
			e.reportInstance(ctx, existing)
		}
		return
	}
	if check {
		if !cfg.JSON {
			fmt.Println("설정 확인 끝 (--check: 아무것도 만들지 않음)")
		}
		return
	}

	e.run(ctx)
	if errors.Is(ctx.Err(), context.Canceled) {
		e.log("중단됨 (총 %d회 시도)", e.attempts)
		e.emit("stopped", nil)
		os.Exit(130)
	}
}
