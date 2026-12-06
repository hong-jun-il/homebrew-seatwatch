package ocisetup

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"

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

func TestExistingKeyNotOverwritten(t *testing.T) {
	d := t.TempDir()
	if err := os.WriteFile(filepath.Join(d, "seatwatch_api_key.pem"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	ev, err := collect(t, Options{Config: filepath.Join(d, "config"), Region: "ap-seoul-1"})
	if err == nil || ev[0].Step != "key" {
		t.Fatalf("%+v", ev)
	}
}
