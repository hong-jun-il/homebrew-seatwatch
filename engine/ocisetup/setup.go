// Package ocisetup 은 "오라클 계정 연결" 마법사를 oci-cli·jq·openssl 없이 Go 로 한다.
// 단계마다 한 줄 JSON 진행 상황을 내고, 앱이 그대로 읽는다.
//
//	login → region → user → key → network → profile → verify
//
// 설정 파일(profile)은 맨 끝에 쓴다: 앞 단계가 하나라도 실패하면 이 맥에는 아무것도 남지 않고,
// 그 사이 오라클에 올린 키도 지워서 다음에 처음부터 다시 할 수 있다.
package ocisetup

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/oracle/oci-go-sdk/v65/common"
	"github.com/oracle/oci-go-sdk/v65/core"
	"github.com/oracle/oci-go-sdk/v65/identity"
	"github.com/oracle/oci-go-sdk/v65/ospgateway"

	"seatwatch/engine/ocilogin"
)

// Options 는 마법사 옵션 (cmd/seatwatch-setup 의 플래그).
type Options struct {
	Region    string
	Profile   string // 기본 seatwatch (러너: seatwatch-runner)
	Config    string // 기본 ~/.oci/config
	KeyDir    string // 기본: 설정 파일과 같은 폴더
	Runner    bool
	NoNetwork bool
	NoWait    bool
	// Reset 은 이 프로필이 이미 있어도(키가 오라클에서 지워진 경우 등) 앱이 만든 설정 칸과 키 파일을 지우고 처음부터 한다.
	Reset bool
	// Ask 는 오라클 키 자리(사용자당 3개)가 찼을 때 지울 키를 사용자에게 묻는다. 지울 지문 목록을 돌려준다.
	// 비어 있거나 오류면 취소로 본다. nil 이면 묻지 않고 실패한다.
	Ask func(keys []KeyChoice) ([]string, error)

	// 테스트용
	Login       func(ctx context.Context, region string) (*ocilogin.Session, error)
	VerifyEvery time.Duration // 기본 20초
	VerifyTries int           // 기본 45 (15분)
}

// Event 는 한 줄 JSON 진행 상황.
type Event struct {
	Type  string `json:"type"` // step | result
	Step  string `json:"step,omitempty"`
	State string `json:"state,omitempty"` // running | done | skip | error
	Msg   string `json:"msg"`
	OK    *bool  `json:"ok,omitempty"`
	Home  string `json:"home,omitempty"`
	// Plan 은 계정 플랜 (FREE_TIER, PAYG …). 제한 사용자 키로는 못 읽어서 로그인 세션으로 한 번 읽어 둔다.
	Plan string `json:"plan,omitempty"`
	// Code 는 앱이 화면을 고르는 데 쓰는 실패 종류: auth_mismatch(설정은 있는데 키가 안 맞음)
	Code string `json:"code,omitempty"`
	// Saved 는 이 맥의 설정 파일에 프로필을 썼는지 (실패해도 false 면 아무것도 남지 않은 것)
	Saved bool `json:"saved,omitempty"`
	// Keys 는 type "keys" 이벤트: 키 자리가 찼을 때 고를 수 있는 키 목록
	Keys []KeyChoice `json:"keys,omitempty"`
}

// KeyChoice 는 지울지 고를 수 있는 오라클 API 키 하나.
type KeyChoice struct {
	Fingerprint string `json:"fingerprint"`
	Created     string `json:"created,omitempty"` // RFC3339
	// InUse 는 이 맥의 설정 파일이 쓰는 키 (고를 수 없게 잠근다)
	InUse bool `json:"inUse,omitempty"`
}

type runner struct {
	o    Options
	emit func(Event)
	cur  string
	home string
	plan string

	sess    *ocilogin.Session
	prov    common.ConfigurationProvider
	id      identity.IdentityClient
	userID  string
	keyPath string
	pubPath string

	code     string // 실패 종류 (Event.Code)
	uploaded string // 이번에 오라클에 올린 키 지문 (끝까지 못 가면 지운다)
	saved    bool   // 설정 파일에 프로필을 썼는지
}

type failure struct{ msg string }

func (f failure) Error() string { return f.msg }

func fail(format string, a ...any) error { return failure{fmt.Sprintf(format, a...)} }

// Run 은 마법사를 끝까지 돌리고 마지막 result 이벤트까지 emit 한다. 성공이면 nil.
func Run(ctx context.Context, o Options, emit func(Event)) error {
	if o.Profile == "" {
		o.Profile = "seatwatch"
		if o.Runner {
			o.Profile = "seatwatch-runner"
		}
	}
	if o.Runner {
		o.NoNetwork = true
	}
	if o.Config == "" {
		o.Config = os.Getenv("OCI_CLI_CONFIG_FILE")
	}
	if o.Config == "" {
		o.Config = filepath.Join(os.Getenv("HOME"), ".oci", "config")
	}
	if o.KeyDir == "" {
		o.KeyDir = filepath.Dir(o.Config)
	}
	if o.Login == nil {
		o.Login = func(ctx context.Context, region string) (*ocilogin.Session, error) {
			return ocilogin.Login(ctx, ocilogin.Options{Region: region})
		}
	}
	if o.VerifyEvery == 0 {
		o.VerifyEvery = 20 * time.Second
	}
	if o.VerifyTries == 0 {
		o.VerifyTries = 45
	}
	r := &runner{o: o, emit: emit,
		keyPath: filepath.Join(o.KeyDir, o.Profile+"_api_key.pem"),
		pubPath: filepath.Join(o.KeyDir, o.Profile+"_api_key_public.pem")}
	msg, err := r.run(ctx)
	ok := err == nil
	if err != nil {
		if ctx.Err() != nil {
			err = fail("취소했어요")
		}
		var f failure
		if !errors.As(err, &f) {
			err = fail("%v", err)
		}
		msg = err.Error()
		step := r.cur
		if step == "" {
			step = "setup"
		}
		emit(Event{Type: "step", Step: step, State: "error", Msg: msg})
		r.undoKey()
	}
	emit(Event{Type: "result", OK: &ok, Msg: msg, Home: r.home, Plan: r.plan, Code: r.code, Saved: r.saved})
	return err
}

// undoKey 는 끝까지 못 갔을 때(설정 파일을 쓰기 전 실패·취소) 이번에 올린 키를 오라클과 이 맥에서 지운다.
// 취소로 ctx 가 끝났을 수 있어서 새 ctx 로 한다.
func (r *runner) undoKey() {
	if r.uploaded == "" || r.saved {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	_, err := r.id.DeleteApiKey(ctx, identity.DeleteApiKeyRequest{UserId: &r.userID, Fingerprint: &r.uploaded})
	_ = os.Remove(r.keyPath)
	_ = os.Remove(r.pubPath)
	if err != nil {
		r.step("key", "skip", "올린 키를 지우지 못했어요. 콘솔 > 사용자 > API 키에서 지워 주세요")
		return
	}
	r.step("key", "skip", "끝까지 못 가서 올린 키를 지웠어요")
}

func (r *runner) step(step, state, msg string) {
	r.cur = step
	r.emit(Event{Type: "step", Step: step, State: state, Msg: msg})
}

func (r *runner) run(ctx context.Context) (string, error) {
	o := r.o
	cfg, _ := readConfig(o.Config)

	// 0. 이미 설정돼 있으면 확인만. 키가 안 맞으면(콘솔에서 지움 등) 앱이 "처음부터 다시 연결"을 보여 준다.
	if p, ok := cfg[o.Profile]; ok && !o.Reset {
		r.step("verify", "running", fmt.Sprintf("[%s] 프로필이 이미 있어요. 인증을 확인하고 있어요", o.Profile))
		if r.authOK(ctx) {
			r.home = p["region"]
			r.step("verify", "done", "이미 연결돼 있어요")
			return "이미 연결돼 있어요", nil
		}
		r.cur = "verify"
		r.code = "auth_mismatch"
		return "", fail("오라클이 이 키를 받아 주지 않아요. 콘솔에서 키를 지웠다면 다시 만들어야 해요")
	} else if ok {
		// 처음부터 다시: 앱이 만든 설정 칸과 그 키 파일만 지운다 (다른 프로필은 그대로)
		if err := removeProfile(o.Config, o.Profile); err != nil {
			return "", fail("설정 파일을 고치지 못했어요: %v", err)
		}
		if p["key_file"] == r.keyPath {
			_ = os.Remove(r.keyPath)
			_ = os.Remove(r.pubPath)
		}
		cfg, _ = readConfig(o.Config)
	}
	region := o.Region
	if o.Runner && region == "" {
		region = cfg["seatwatch"]["region"]
	}
	if region == "" {
		r.cur = "region"
		return "", fail("홈 리전을 골라 주세요")
	}
	// 지난번에 중간에 끝나서(앱 강제 종료 등) 키 파일만 남았으면 지우고 이어서 한다.
	// 다른 프로필이 쓰는 파일이면 건드리지 않는다.
	leftover := false
	if _, err := os.Stat(r.keyPath); err == nil {
		for _, p := range cfg {
			if p["key_file"] == r.keyPath {
				r.cur = "key"
				return "", fail("키 파일을 다른 프로필이 쓰고 있어요: %s (덮어쓰지 않아요)", r.keyPath)
			}
		}
		_ = os.Remove(r.keyPath)
		_ = os.Remove(r.pubPath)
		leftover = true
	}

	// 1. 브라우저 로그인
	r.step("login", "running", "브라우저가 열리면 오라클 클라우드에 로그인하세요")
	s, err := o.Login(ctx, region)
	if errors.Is(err, ocilogin.ErrPortInUse) {
		return "", fail("%v", err)
	}
	if err != nil {
		return "", fail("로그인하지 못했어요: %v", err)
	}
	r.sess = s
	prov, cleanup, err := s.Provider()
	if err != nil {
		return "", err
	}
	defer cleanup()
	r.prov = prov
	if r.id, err = identity.NewIdentityClientWithConfigurationProvider(prov); err != nil {
		return "", err
	}
	r.userID = s.User
	r.step("login", "done", "로그인했어요")

	// 2. 홈 리전
	r.step("region", "running", "홈 리전을 확인하고 있어요")
	subs, err := r.id.ListRegionSubscriptions(ctx, identity.ListRegionSubscriptionsRequest{TenancyId: &s.Tenancy})
	if err == nil {
		for _, x := range subs.Items {
			if x.IsHomeRegion != nil && *x.IsHomeRegion && x.RegionName != nil {
				r.home = *x.RegionName
			}
		}
	}
	if r.home != "" && r.home != region {
		return "", fail("이 계정의 홈 리전은 %s 이에요. 무료 서버는 홈 리전에서만 만들 수 있으니 리전을 바꿔서 다시 시도하세요", r.home)
	}
	if r.home == "" {
		r.home = region
	}
	r.step("region", "done", "홈 리전 "+r.home)

	r.plan = r.accountPlan(ctx)

	// 2-1. 전용 제한 사용자: 관리자(로그인한 본인) 키는 만들지 않는다.
	// 앱·러너 모두 서버 만들기·조회만 되고 삭제는 못 하는 사용자의 키로 돈다.
	spec := appUser
	if o.Runner {
		spec = runnerUser
	}
	r.step("user", "running", spec.label+"를 준비하고 있어요")
	if _, err := r.limitedUser(ctx, spec); err != nil {
		return "", err
	}
	r.step("user", "done", spec.label+"를 준비했어요 (서버 만들기·조회만 가능, 삭제 불가)")

	// 3. 키
	r.cur = "key"
	if leftover {
		r.step("key", "running", "지난번에 남은 키 파일을 지우고 새로 만들고 있어요")
	} else {
		r.step("key", "running", "API 키를 만들어 등록하고 있어요")
	}
	fp, err := r.makeKey(ctx, cfg)
	if err != nil {
		return "", err
	}
	r.uploaded = fp
	r.step("key", "done", fmt.Sprintf("API 키를 등록했어요 (지문 %s…)", fp[:min(11, len(fp))]))

	// 4. 네트워크 (설정 파일보다 먼저: 실패하면 아무것도 저장하지 않는다)
	r.cur = "network"
	if o.NoNetwork {
		r.step("network", "skip", "네트워크 확인을 건너뛰었어요")
	} else if err := r.network(ctx); err != nil {
		return "", err
	}

	// 5. 프로필 (맨 마지막에 저장)
	r.cur = "profile"
	if err := appendProfile(o.Config, o.Profile, map[string]string{
		"user": r.userID, "fingerprint": fp, "key_file": r.keyPath, "tenancy": s.Tenancy, "region": region,
	}); err != nil {
		return "", fail("설정 파일을 쓰지 못했어요: %v", err)
	}
	r.saved = true
	r.step("profile", "done", fmt.Sprintf("%s 에 [%s] 프로필을 만들었어요", o.Config, o.Profile))

	// 6. 키 적용 대기
	if o.NoWait {
		r.step("verify", "skip", "키 적용 확인을 건너뛰었어요")
		return "설정을 마쳤어요 (키 적용까지 몇 분 걸릴 수 있어요)", nil
	}
	r.cur = "verify"
	r.step("verify", "running", "키가 적용되기를 기다리고 있어요 (보통 1~10분)")
	for i := 0; i < o.VerifyTries; i++ {
		if r.authOK(ctx) {
			r.step("verify", "done", "새 키로 접속했어요")
			return "오라클 계정을 연결했어요", nil
		}
		select {
		case <-time.After(o.VerifyEvery):
		case <-ctx.Done():
			return "", ctx.Err()
		}
	}
	return "", fail("15분이 지나도 키가 적용되지 않았어요. 잠시 뒤 다시 연결을 눌러 확인하세요")
}

// authOK 는 설정 파일의 API 키 프로필로 접속되는지 본다.
func (r *runner) authOK(ctx context.Context) bool {
	p := common.CustomProfileConfigProvider(r.o.Config, r.o.Profile)
	c, err := identity.NewIdentityClientWithConfigurationProvider(p)
	if err != nil {
		return false
	}
	ten, err := p.TenancyOCID()
	if err != nil {
		return false
	}
	cctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	// 앱·러너 사용자 모두 권한이 좁아서 가용 도메인 조회로 확인한다
	_, err = c.ListAvailabilityDomains(cctx, identity.ListAvailabilityDomainsRequest{CompartmentId: &ten})
	return err == nil
}

func (r *runner) makeKey(ctx context.Context, cfg map[string]map[string]string) (string, error) {
	keys, err := r.id.ListApiKeys(ctx, identity.ListApiKeysRequest{UserId: &r.userID})
	if err != nil {
		return "", fail("API 키 목록을 읽지 못했어요")
	}
	var active []identity.ApiKey
	for _, k := range keys.Items {
		if k.LifecycleState == identity.ApiKeyLifecycleStateActive {
			active = append(active, k)
		}
	}
	if len(active) >= 3 {
		if err := r.freeKeySlot(ctx, active, cfg); err != nil {
			return "", err
		}
	}
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(r.o.KeyDir, 0o700); err != nil {
		return "", err
	}
	der, _ := x509.MarshalPKIXPublicKey(&key.PublicKey)
	pubPEM := pem.EncodeToMemory(&pem.Block{Type: "PUBLIC KEY", Bytes: der})
	if err := os.WriteFile(r.keyPath, pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(key)}), 0o600); err != nil {
		return "", err
	}
	if err := os.WriteFile(r.pubPath, pubPEM, 0o644); err != nil {
		_ = os.Remove(r.keyPath)
		return "", err
	}
	pub := string(pubPEM)
	res, err := r.id.UploadApiKey(ctx, identity.UploadApiKeyRequest{UserId: &r.userID,
		CreateApiKeyDetails: identity.CreateApiKeyDetails{Key: &pub}})
	if err != nil || res.Fingerprint == nil {
		_ = os.Remove(r.keyPath) // 등록 실패: 쓸모없는 키 파일 정리 (없어도 상관없음)
		_ = os.Remove(r.pubPath)
		return "", fail("공개키를 등록하지 못했어요")
	}
	return *res.Fingerprint, nil
}

// freeKeySlot 은 키 자리(3개)가 찼을 때 지울 키를 사용자에게 묻고 지운다.
// 이 맥의 설정 파일이 쓰는 키는 고를 수 없다. 다른 맥이 같은 계정을 쓸 수 있어서 알아서 지우지 않는다.
func (r *runner) freeKeySlot(ctx context.Context, active []identity.ApiKey, cfg map[string]map[string]string) error {
	full := fail("API 키가 이미 3개라 더 등록할 수 없어요. 콘솔 > 사용자 > API 키에서 안 쓰는 키를 지우고 다시 시도하세요")
	if r.o.Ask == nil {
		return full
	}
	inUse := map[string]bool{}
	for _, p := range cfg {
		if fp := p["fingerprint"]; fp != "" {
			inUse[fp] = true
		}
	}
	choices := keyChoices(active, inUse)
	r.emit(Event{Type: "keys", Step: "key", Msg: "키 자리가 꽉 찼어요", Keys: choices})
	picked, err := r.o.Ask(choices)
	if err != nil || len(picked) == 0 {
		return fail("취소했어요")
	}
	n := 0
	for _, fp := range picked {
		if inUse[fp] || !hasKey(choices, fp) {
			continue // 이 맥이 쓰는 키·목록에 없는 키는 지우지 않는다
		}
		if _, err := r.id.DeleteApiKey(ctx, identity.DeleteApiKeyRequest{UserId: &r.userID, Fingerprint: &fp}); err != nil {
			return fail("키를 지우지 못했어요: %s", fp)
		}
		n++
	}
	if n == 0 {
		return full
	}
	r.step("key", "running", fmt.Sprintf("안 쓰는 키 %d개를 지웠어요. 새 키를 만들고 있어요", n))
	return nil
}

func keyChoices(active []identity.ApiKey, inUse map[string]bool) []KeyChoice {
	out := make([]KeyChoice, 0, len(active))
	for _, k := range active {
		c := KeyChoice{Fingerprint: deref(k.Fingerprint), InUse: inUse[deref(k.Fingerprint)]}
		if k.TimeCreated != nil {
			c.Created = k.TimeCreated.Format(time.RFC3339)
		}
		out = append(out, c)
	}
	return out
}

func hasKey(cs []KeyChoice, fp string) bool {
	for _, c := range cs {
		if c.Fingerprint == fp {
			return true
		}
	}
	return false
}

func deref(s *string) string {
	if s == nil {
		return ""
	}
	return *s
}

// ---------- 전용 제한 사용자 (ID 도메인 SCIM) ----------

// userSpec 은 만들 제한 사용자·그룹·정책.
type userSpec struct {
	label, user, group, family, desc, policyDesc string
	// statements 의 %s 자리에 그룹 이름이 들어간다
	statements []string
}

// 서버 만들기·디스크·네트워크 사용만 (인스턴스 삭제는 막는다)
var launchOnly = []string{
	"Allow group %s to manage instance-family in tenancy where request.permission != 'INSTANCE_DELETE'",
	"Allow group %s to use volume-family in tenancy",
	"Allow group %s to use virtual-network-family in tenancy",
	"Allow group %s to inspect compartments in tenancy",
}

var (
	// 원격 러너: 서버 만들기만
	runnerUser = userSpec{
		label: "러너 전용 사용자", user: "seatwatch-runner", group: "seatwatch-runners", family: "Runner",
		desc: "Seatwatch runner - API key only, launch instances", policyDesc: "Seatwatch runner: launch Always Free instances (no delete)",
		statements: launchOnly,
	}
	// 맥 앱: 서버 만들기 + 회수 지표(모니터링) 읽기
	appUser = userSpec{
		label: "앱 전용 사용자", user: "seatwatch-app", group: "seatwatch-app", family: "App",
		desc: "Seatwatch app - API key only, launch instances and read metrics", policyDesc: "Seatwatch app: launch Always Free instances (no delete), read metrics",
		statements: append(append([]string{}, launchOnly...), "Allow group %s to read metrics in tenancy"),
	}
)

// RunnerIDs 는 러너 전용 사용자 준비로 만들거나 찾은 것들 (테스트에서 지울 때 쓴다).
type RunnerIDs struct{ Domain, GroupID, UserID, UserOCID, PolicyID string }

func (r *runner) limitedUser(ctx context.Context, spec userSpec) (ids RunnerIDs, err error) {
	userName, groupName := spec.user, spec.group
	ten := r.sess.Tenancy
	doms, err := r.id.ListDomains(ctx, identity.ListDomainsRequest{CompartmentId: &ten, DisplayName: common.String("Default")})
	if err != nil || len(doms.Items) == 0 || doms.Items[0].Url == nil {
		return ids, fail("계정의 기본 ID 도메인을 찾지 못했어요")
	}
	base := *doms.Items[0].Url
	ids.Domain = base

	// 그룹
	var gl struct {
		Resources []struct {
			ID string `json:"id"`
		}
	}
	q := url.QueryEscape(fmt.Sprintf(`displayName eq "%s"`, groupName))
	if err := r.scim(ctx, "GET", base+"/admin/v1/Groups?attributes=id&filter="+q, nil, &gl); err != nil {
		return ids, fail("그룹 목록을 읽지 못했어요")
	}
	gid := ""
	if len(gl.Resources) > 0 {
		gid = gl.Resources[0].ID
	} else {
		var g struct {
			ID string `json:"id"`
		}
		err := r.scim(ctx, "POST", base+"/admin/v1/Groups", map[string]any{
			"schemas": []string{"urn:ietf:params:scim:schemas:core:2.0:Group"}, "displayName": groupName}, &g)
		if err != nil || g.ID == "" {
			return ids, fail("그룹을 만들지 못했어요 (계정 관리자 권한이 필요해요)")
		}
		gid = g.ID
	}
	ids.GroupID = gid

	// 정책: 서버 만들기·디스크·네트워크 사용만. 인스턴스 삭제는 막는다
	pols, err := r.id.ListPolicies(ctx, identity.ListPoliciesRequest{CompartmentId: &ten, Name: common.String(groupName)})
	if err != nil {
		return ids, fail("정책 목록을 읽지 못했어요")
	}
	if len(pols.Items) > 0 {
		ids.PolicyID = *pols.Items[0].Id
	} else {
		statements := make([]string, len(spec.statements))
		for i, st := range spec.statements {
			statements[i] = fmt.Sprintf(st, groupName)
		}
		pol, err := r.id.CreatePolicy(ctx, identity.CreatePolicyRequest{CreatePolicyDetails: identity.CreatePolicyDetails{
			CompartmentId: &ten, Name: common.String(groupName),
			Description: common.String(spec.policyDesc),
			Statements:  statements}})
		if err != nil {
			return ids, fail("정책을 만들지 못했어요 (계정 관리자 권한이 필요해요)")
		}
		ids.PolicyID = *pol.Id
	}

	// 사용자 (기본 이메일이 필수인 계정이 있어서 로그인한 본인 이메일을 쓴다)
	type scimUser struct {
		ID   string `json:"id"`
		OCID string `json:"ocid"`
	}
	var ul struct{ Resources []scimUser }
	q = url.QueryEscape(fmt.Sprintf(`userName eq "%s"`, userName))
	if err := r.scim(ctx, "GET", base+"/admin/v1/Users?attributes=id,ocid&filter="+q, nil, &ul); err != nil {
		return ids, fail("사용자 목록을 읽지 못했어요")
	}
	var u scimUser
	if len(ul.Resources) > 0 {
		u = ul.Resources[0]
	} else {
		body := map[string]any{
			"schemas":     []string{"urn:ietf:params:scim:schemas:core:2.0:User"},
			"userName":    userName,
			"name":        map[string]string{"givenName": "Seatwatch", "familyName": spec.family},
			"description": spec.desc,
		}
		if me, err := r.id.GetUser(ctx, identity.GetUserRequest{UserId: &r.sess.User}); err == nil && me.Email != nil && *me.Email != "" {
			body["emails"] = []map[string]any{{"value": *me.Email, "type": "work", "primary": true}}
		}
		if err := r.scim(ctx, "POST", base+"/admin/v1/Users", body, &u); err != nil || u.OCID == "" {
			return ids, fail("%s를 만들지 못했어요", spec.label)
		}
	}
	ids.UserID, ids.UserOCID = u.ID, u.OCID
	// 그룹에 넣기 (이미 있으면 오류가 나도 무시)
	_ = r.scim(ctx, "PATCH", base+"/admin/v1/Groups/"+gid, map[string]any{
		"schemas":    []string{"urn:ietf:params:scim:api:messages:2.0:PatchOp"},
		"Operations": []map[string]any{{"op": "add", "path": "members", "value": []map[string]string{{"value": u.ID, "type": "User"}}}},
	}, nil)

	// API 키만 쓰고 콘솔 로그인 등은 끈다
	t, f := true, false
	if _, err := r.id.UpdateUserCapabilities(ctx, identity.UpdateUserCapabilitiesRequest{UserId: &u.OCID,
		UpdateUserCapabilitiesDetails: identity.UpdateUserCapabilitiesDetails{
			CanUseApiKeys: &t, CanUseConsolePassword: &f, CanUseAuthTokens: &f, CanUseCustomerSecretKeys: &f,
			CanUseSmtpCredentials: &f, CanUseDBCredentials: &f, CanUseOAuth2ClientCredentials: &f,
		}}); err != nil {
		return ids, fail("%s 권한을 설정하지 못했어요", spec.label)
	}
	r.userID = u.OCID // 아래 키·프로필은 이 제한 사용자 기준
	return ids, nil
}

// scim 은 로그인 세션으로 서명한 ID 도메인 REST 요청.
func (r *runner) scim(ctx context.Context, method, u string, body any, out any) error {
	var rd io.Reader
	var raw []byte
	if body != nil {
		raw, _ = json.Marshal(body)
		rd = bytes.NewReader(raw)
	}
	req, err := http.NewRequestWithContext(ctx, method, u, rd)
	if err != nil {
		return err
	}
	req.Header.Set("Date", time.Now().UTC().Format(http.TimeFormat))
	req.Header.Set("Accept", "application/json")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
		req.ContentLength = int64(len(raw))
	}
	if err := common.DefaultRequestSigner(r.prov).Sign(req); err != nil {
		return err
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	if res.StatusCode >= 300 {
		return fmt.Errorf("%s %s: %d %s", method, u, res.StatusCode, b)
	}
	if out != nil {
		return json.Unmarshal(b, out)
	}
	return nil
}

// ---------- 네트워크: 공인 서브넷이 없으면 만든다 (무료) ----------

func (r *runner) network(ctx context.Context) error {
	r.step("network", "running", "서버를 붙일 네트워크를 확인하고 있어요")
	vn, err := core.NewVirtualNetworkClientWithConfigurationProvider(r.prov)
	if err != nil {
		return err
	}
	ten := r.sess.Tenancy
	subs, err := vn.ListSubnets(ctx, core.ListSubnetsRequest{CompartmentId: &ten})
	if err != nil {
		return fail("네트워크 목록을 읽지 못했어요")
	}
	for _, s := range subs.Items {
		if s.LifecycleState == core.SubnetLifecycleStateAvailable && s.ProhibitPublicIpOnVnic != nil && !*s.ProhibitPublicIpOnVnic {
			r.step("network", "skip", "이미 쓸 수 있는 네트워크가 있어요")
			return nil
		}
	}
	r.step("network", "running", "네트워크(VCN)를 만들고 있어요")
	if _, err := createNetwork(ctx, vn, ten, "seatwatch"); err != nil {
		return err
	}
	r.step("network", "done", "네트워크를 만들었어요 (VCN·공인 서브넷, 무료)")
	return nil
}

// Network 은 마법사가 만든 네트워크 자원들 (테스트에서 지울 때 쓴다).
type Network struct{ VCN, IGW, RouteTable, Subnet string }

// createNetwork 는 VCN·인터넷 게이트웨이·기본 경로 규칙·공인 서브넷을 만든다 (모두 무료).
// 중간에 실패하면 그때까지 만든 것의 ID 가 담긴 n 을 함께 돌려준다.
func createNetwork(ctx context.Context, vn core.VirtualNetworkClient, ten, prefix string) (n Network, err error) {
	vcn, err := vn.CreateVcn(ctx, core.CreateVcnRequest{CreateVcnDetails: core.CreateVcnDetails{
		CompartmentId: &ten, DisplayName: common.String(prefix + "-vcn"),
		CidrBlocks: []string{"10.0.0.0/16"}, DnsLabel: common.String(dnsLabel(prefix))}})
	if err != nil {
		return n, fail("VCN 을 만들지 못했어요")
	}
	if err := waitFor(ctx, func() (bool, error) {
		g, err := vn.GetVcn(ctx, core.GetVcnRequest{VcnId: vcn.Id})
		return err == nil && g.LifecycleState == core.VcnLifecycleStateAvailable, err
	}); err != nil {
		return n, fail("VCN 이 준비되지 않았어요")
	}
	n.VCN, n.RouteTable = *vcn.Id, *vcn.DefaultRouteTableId
	igw, err := vn.CreateInternetGateway(ctx, core.CreateInternetGatewayRequest{CreateInternetGatewayDetails: core.CreateInternetGatewayDetails{
		CompartmentId: &ten, VcnId: vcn.Id, DisplayName: common.String(prefix + "-igw"), IsEnabled: common.Bool(true)}})
	if err != nil {
		return n, fail("인터넷 게이트웨이를 만들지 못했어요")
	}
	if err := waitFor(ctx, func() (bool, error) {
		g, err := vn.GetInternetGateway(ctx, core.GetInternetGatewayRequest{IgId: igw.Id})
		return err == nil && g.LifecycleState == core.InternetGatewayLifecycleStateAvailable, err
	}); err != nil {
		return n, fail("인터넷 게이트웨이가 준비되지 않았어요")
	}
	n.IGW = *igw.Id
	if _, err := vn.UpdateRouteTable(ctx, core.UpdateRouteTableRequest{RtId: vcn.DefaultRouteTableId,
		UpdateRouteTableDetails: core.UpdateRouteTableDetails{RouteRules: []core.RouteRule{{
			Destination: common.String("0.0.0.0/0"), DestinationType: core.RouteRuleDestinationTypeCidrBlock, NetworkEntityId: igw.Id}}}}); err != nil {
		return n, fail("라우팅 규칙을 넣지 못했어요")
	}
	sn, err := vn.CreateSubnet(ctx, core.CreateSubnetRequest{CreateSubnetDetails: core.CreateSubnetDetails{
		CompartmentId: &ten, VcnId: vcn.Id, DisplayName: common.String(prefix + "-public"),
		CidrBlock: common.String("10.0.0.0/24"), DnsLabel: common.String("pub"), ProhibitPublicIpOnVnic: common.Bool(false),
		RouteTableId: vcn.DefaultRouteTableId, SecurityListIds: []string{*vcn.DefaultSecurityListId}}})
	if err != nil {
		return n, fail("서브넷을 만들지 못했어요")
	}
	n.Subnet = *sn.Id
	if err := waitFor(ctx, func() (bool, error) {
		g, err := vn.GetSubnet(ctx, core.GetSubnetRequest{SubnetId: sn.Id})
		return err == nil && g.LifecycleState == core.SubnetLifecycleStateAvailable, err
	}); err != nil {
		return n, fail("서브넷이 준비되지 않았어요")
	}
	return n, nil
}

func dnsLabel(prefix string) string {
	s := strings.ReplaceAll(prefix, "-", "")
	if len(s) > 15 {
		s = s[:15]
	}
	return s
}

func waitFor(ctx context.Context, ready func() (bool, error)) error {
	for i := 0; i < 60; i++ {
		if ok, _ := ready(); ok {
			return nil
		}
		select {
		case <-time.After(3 * time.Second):
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	return errors.New("timeout")
}

// ---------- ~/.oci/config ----------

func readConfig(path string) (map[string]map[string]string, error) {
	out := map[string]map[string]string{}
	f, err := os.Open(path)
	if err != nil {
		return out, err
	}
	defer f.Close()
	var cur map[string]string
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			cur = map[string]string{}
			out[line[1:len(line)-1]] = cur
			continue
		}
		if k, v, ok := strings.Cut(line, "="); ok && cur != nil {
			cur[strings.TrimSpace(k)] = strings.TrimSpace(v)
		}
	}
	return out, sc.Err()
}

// removeProfile 은 설정 파일에서 [profile] 칸만 지운다 (다른 칸과 주석은 그대로).
func removeProfile(path, profile string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var out []string
	skip := false
	for _, line := range strings.Split(string(data), "\n") {
		t := strings.TrimSpace(line)
		if strings.HasPrefix(t, "[") && strings.HasSuffix(t, "]") {
			skip = t == "["+profile+"]"
		}
		if !skip {
			out = append(out, line)
		}
	}
	text := strings.TrimRight(strings.Join(out, "\n"), "\n") + "\n"
	return os.WriteFile(path, []byte(text), 0o600)
}

func appendProfile(path, profile string, kv map[string]string) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer f.Close()
	fmt.Fprintf(f, "\n[%s]\n", profile)
	for _, k := range []string{"user", "fingerprint", "key_file", "tenancy", "region"} {
		fmt.Fprintf(f, "%s=%s\n", k, kv[k])
	}
	return os.Chmod(path, 0o600)
}

// accountPlan 은 계정 플랜(FREE_TIER, PAYG …)을 로그인 세션으로 읽는다. 못 읽으면 빈 값.
// 구독 조회는 홈 리전에만 있다.
func (r *runner) accountPlan(ctx context.Context) string {
	sc, err := ospgateway.NewSubscriptionServiceClientWithConfigurationProvider(r.prov)
	if err != nil {
		return ""
	}
	sc.SetRegion(r.home)
	res, err := sc.ListSubscriptions(ctx, ospgateway.ListSubscriptionsRequest{OspHomeRegion: &r.home, CompartmentId: &r.sess.Tenancy})
	if err != nil || len(res.Items) == 0 {
		return ""
	}
	return string(res.Items[0].PlanType)
}
