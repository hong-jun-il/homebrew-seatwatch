package ocisetup

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/oracle/oci-go-sdk/v65/common"
	"github.com/oracle/oci-go-sdk/v65/identity"

	"seatwatch/engine/ocilogin"
)

func collect(t *testing.T, o Options) ([]Event, error) {
	var ev []Event
	err := Run(context.Background(), o, func(e Event) { ev = append(ev, e) })
	return ev, err
}

func TestConfigRoundTrip(t *testing.T) {
	p := filepath.Join(t.TempDir(), "config")
	if err := os.WriteFile(p, []byte("[DEFAULT]\nregion=x\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := appendProfile(p, "seatwatch", map[string]string{"user": "u", "fingerprint": "f", "key_file": "k", "tenancy": "t", "region": "r"}); err != nil {
		t.Fatal(err)
	}
	c, _ := readConfig(p)
	if c["seatwatch"]["region"] != "r" || c["DEFAULT"]["region"] != "x" || c["seatwatch"]["key_file"] != "k" {
		t.Fatalf("%v", c)
	}
}

func TestMissingRegion(t *testing.T) {
	ev, err := collect(t, Options{Config: filepath.Join(t.TempDir(), "config")})
	last := ev[len(ev)-1]
	if err == nil || last.Type != "result" || *last.OK || ev[0].Step != "region" {
		t.Fatalf("%+v", ev)
	}
}

func TestRunnerRegionFromMainProfile(t *testing.T) {
	p := filepath.Join(t.TempDir(), "config")
	if err := os.WriteFile(p, []byte("[seatwatch]\nregion=ap-singapore-2\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	var got string
	ev, _ := collect(t, Options{Config: p, Runner: true, Login: func(_ context.Context, r string) (*ocilogin.Session, error) {
		got = r
		return nil, errors.New("stop")
	}})
	if got != "ap-singapore-2" || ev[0].Step != "login" {
		t.Fatalf("region %q %+v", got, ev)
	}
}

// 지난번에 중간에 끝나 키 파일만 남았으면 지우고 이어서 한다 (여기선 로그인에서 멈춤)
func TestLeftoverKeyFileRemoved(t *testing.T) {
	d := t.TempDir()
	key := filepath.Join(d, "seatwatch_api_key.pem")
	if err := os.WriteFile(key, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	ev, err := collect(t, Options{Config: filepath.Join(d, "config"), Region: "ap-seoul-1",
		Login: func(context.Context, string) (*ocilogin.Session, error) { return nil, errors.New("stop") }})
	if err == nil || ev[0].Step != "login" {
		t.Fatalf("로그인까지 가야 함: %+v", ev)
	}
	if _, err := os.Stat(key); !os.IsNotExist(err) {
		t.Fatal("남은 키 파일을 지워야 함")
	}
	if last := ev[len(ev)-1]; last.Saved {
		t.Fatal("실패했으니 아무것도 저장하지 않아야 함")
	}
	if _, err := os.Stat(filepath.Join(d, "config")); !os.IsNotExist(err) {
		t.Fatal("설정 파일을 만들면 안 됨")
	}
}

// 다른 프로필이 쓰는 키 파일은 지우지 않는다
func TestKeyFileUsedByOtherProfileKept(t *testing.T) {
	d := t.TempDir()
	key := filepath.Join(d, "seatwatch_api_key.pem")
	if err := os.WriteFile(key, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	cfg := filepath.Join(d, "config")
	if err := os.WriteFile(cfg, []byte("[other]\nkey_file="+key+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	ev, err := collect(t, Options{Config: cfg, Region: "ap-seoul-1"})
	if err == nil || ev[0].Step != "key" {
		t.Fatalf("%+v", ev)
	}
	if _, err := os.Stat(key); err != nil {
		t.Fatal("다른 프로필의 키 파일은 남겨야 함")
	}
}

func TestRemoveProfileKeepsOthers(t *testing.T) {
	p := filepath.Join(t.TempDir(), "config")
	text := "# 메모\n[DEFAULT]\nregion=x\n\n[seatwatch]\nuser=u\nkey_file=k\n\n[other]\nregion=y\n"
	if err := os.WriteFile(p, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := removeProfile(p, "seatwatch"); err != nil {
		t.Fatal(err)
	}
	c, _ := readConfig(p)
	if _, ok := c["seatwatch"]; ok || c["DEFAULT"]["region"] != "x" || c["other"]["region"] != "y" {
		t.Fatalf("%v", c)
	}
	b, _ := os.ReadFile(p)
	if !strings.Contains(string(b), "# 메모") {
		t.Fatal("주석은 남겨야 함")
	}
}

func TestKeyChoicesMarkInUse(t *testing.T) {
	a, b := "aa:bb", "cc:dd"
	now := time.Date(2026, 12, 6, 0, 0, 0, 0, time.UTC)
	cs := keyChoices([]identity.ApiKey{{Fingerprint: &a, TimeCreated: &common.SDKTime{Time: now}}, {Fingerprint: &b}}, map[string]bool{b: true})
	if len(cs) != 2 || cs[0].InUse || !cs[1].InUse || cs[0].Created == "" {
		t.Fatalf("%+v", cs)
	}
	if !hasKey(cs, a) || hasKey(cs, "zz") {
		t.Fatal("hasKey")
	}
}

// 프로필이 없으면 할 일이 없다
func TestDeleteOwnKeyNoProfile(t *testing.T) {
	p := filepath.Join(t.TempDir(), "config")
	if err := os.WriteFile(p, []byte("[seatwatch]\nregion=x\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := DeleteOwnKey(context.Background(), p, "seatwatch-runner"); err != nil {
		t.Fatal(err)
	}
}

// 키 파일이 이미 없으면(오라클에 접속할 수 없으면) 이 맥 쪽만 정리한다: 설정 칸만 지우고 다른 칸은 그대로
func TestDeleteOwnKeyLocalOnly(t *testing.T) {
	d := t.TempDir()
	p := filepath.Join(d, "config")
	text := "[seatwatch]\nregion=x\n\n[seatwatch-runner]\nuser=u\nfingerprint=f\nkey_file=" + filepath.Join(d, "seatwatch-runner_api_key.pem") + "\n"
	if err := os.WriteFile(p, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := DeleteOwnKey(context.Background(), p, "seatwatch-runner"); err != nil {
		t.Fatal(err)
	}
	c, _ := readConfig(p)
	if _, ok := c["seatwatch-runner"]; ok || c["seatwatch"]["region"] != "x" {
		t.Fatalf("%v", c)
	}
}
