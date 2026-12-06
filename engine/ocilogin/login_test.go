package ocilogin

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"
)

func fakeJWT(claims map[string]any) string {
	h := base64.RawURLEncoding.EncodeToString([]byte(`{"alg":"RS256"}`))
	b, _ := json.Marshal(claims)
	return h + "." + base64.RawURLEncoding.EncodeToString(b) + ".sig"
}

// 가짜 브라우저: 로그인 URL 을 확인하고, 오라클이 돌려보내는 것처럼 localhost:8181 로 토큰을 보낸다.
func TestLoginFlow(t *testing.T) {
	tok := fakeJWT(map[string]any{"sub": "ocid1.user.oc1..me", "tenant": "ocid1.tenancy.oc1..t", "exp": float64(time.Now().Add(time.Hour).Unix())})
	var opened string
	s, err := Login(context.Background(), Options{
		Region:  "ap-singapore-2",
		Timeout: 5 * time.Second,
		OpenBrowser: func(u string) error {
			opened = u
			go func() {
				// 1) 돌아온 페이지 (스크립트가 조각을 /token 으로 보냄)
				r, err := http.Get("http://localhost:8181/")
				if err == nil {
					_, _ = io.ReadAll(r.Body)
					r.Body.Close()
				}
				// 2) 스크립트가 하는 일
				if res, err := http.Get("http://localhost:8181/token?security_token=" + url.QueryEscape(tok) + "&id_token=x"); err == nil {
					_ = res.Body.Close()
				}
			}()
			return nil
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if s.User != "ocid1.user.oc1..me" || s.Tenancy != "ocid1.tenancy.oc1..t" || s.Token != tok {
		t.Fatalf("세션 값이 다름: %+v", s)
	}
	u, _ := url.Parse(opened)
	q := u.Query()
	if u.Host != "login.ap-singapore-2.oraclecloud.com" || q.Get("client_id") != "iaas_console" ||
		q.Get("redirect_uri") != "http://localhost:8181" || q.Get("response_type") != "token id_token" {
		t.Fatalf("로그인 URL 이 다름: %s", opened)
	}
	// 공개키(JWK) 가 base64url 로 담겼고 RSA 모양인지
	raw, err := base64.URLEncoding.DecodeString(q.Get("public_key"))
	if err != nil || !strings.Contains(string(raw), `"kty":"RSA"`) || !strings.Contains(string(raw), `"kid":"Ignored"`) {
		t.Fatalf("public_key JWK 이상: %s %v", raw, err)
	}
	if len(strings.Split(s.Fingerprint, ":")) != 16 {
		t.Fatalf("지문 형식: %s", s.Fingerprint)
	}
	// SDK 공급자가 만들어지는지 (세션 토큰 설정 파일)
	p, cleanup, err := s.Provider()
	if err != nil {
		t.Fatal(err)
	}
	defer cleanup()
	if ten, _ := p.TenancyOCID(); ten != s.Tenancy {
		t.Fatalf("공급자 테넌시: %s", ten)
	}
}

func TestPortInUse(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:8181")
	if err != nil {
		t.Skip("8181 을 열 수 없어 건너뜀")
	}
	defer func() { _ = ln.Close() }()
	_, err = Login(context.Background(), Options{Region: "ap-seoul-1", OpenBrowser: func(string) error { return nil }})
	if err != ErrPortInUse {
		t.Fatalf("포트 사용 중 오류가 나야 함: %v", err)
	}
}
