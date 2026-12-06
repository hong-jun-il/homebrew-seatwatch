// Package ocilogin 은 oci-cli 없이 브라우저로 오라클 클라우드에 로그인해 세션 토큰을 받는다.
//
// oci-cli 의 `oci session authenticate` (oci_cli/cli_setup_bootstrap.py) 와 같은 방식이다:
//  1. 맥에서 임시 RSA 키를 만든다
//  2. 공개키(JWK)를 담아 https://login.<region>.oraclecloud.com/v1/oauth2/authorize 를 브라우저로 연다
//  3. 로그인이 끝나면 오라클이 http://localhost:8181/#security_token=... 로 돌려보낸다
//  4. 그 페이지의 스크립트가 조각(#...)을 /token?security_token=... 로 다시 보내면 토큰을 받는다
//
// 받은 토큰(JWT)과 임시 키로 서명하면 로그인한 사용자 권한으로 OCI API 를 부를 수 있다 (약 1시간).
// 오라클이 공식 문서로 공개한 API 가 아니라 oci-cli 의 방식을 따른 것이라, 오라클이 바꾸면 깨질 수 있다.
package ocilogin

import (
	"context"
	"crypto/md5"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/oracle/oci-go-sdk/v65/common"
)

// Port 는 로그인 페이지가 돌려보내는 주소의 포트 (oci-cli 와 같음).
const Port = 8181

// Session 은 브라우저 로그인으로 받은 세션.
type Session struct {
	Key         *rsa.PrivateKey
	Token       string // JWT
	User        string // 로그인한 사용자 OCID (토큰의 sub)
	Tenancy     string // 테넌시 OCID (토큰의 tenant)
	Region      string
	Fingerprint string // 임시 키의 지문
	Expires     time.Time
}

// Options 는 로그인 설정. OpenBrowser 가 nil 이면 macOS 의 open 으로 연다.
type Options struct {
	Region      string
	Timeout     time.Duration // 기본 10분
	OpenBrowser func(url string) error
	AuthURL     string // 기본 https://login.<region>.oraclecloud.com/v1/oauth2/authorize (테스트용으로 바꿀 수 있음)
}

// ErrPortInUse 는 8181 포트를 이미 다른 프로그램(예전 로그인 창 등)이 쓰고 있을 때.
var ErrPortInUse = errors.New("8181 포트를 다른 로그인 창이 쓰고 있어요. 그 창을 닫고 다시 시도하세요")

// Login 은 브라우저 로그인을 하고 세션을 돌려준다.
func Login(ctx context.Context, opt Options) (*Session, error) {
	if opt.Region == "" {
		return nil, errors.New("리전이 필요해요")
	}
	if opt.Timeout == 0 {
		opt.Timeout = 10 * time.Minute
	}
	if opt.OpenBrowser == nil {
		opt.OpenBrowser = func(u string) error { return exec.Command("open", u).Start() }
	}
	if opt.AuthURL == "" {
		opt.AuthURL = fmt.Sprintf("https://login.%s.oraclecloud.com/v1/oauth2/authorize", opt.Region)
	}

	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		return nil, err
	}
	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", Port))
	if err != nil {
		return nil, ErrPortInUse
	}

	jwk, err := publicJWK(&key.PublicKey)
	if err != nil {
		_ = ln.Close() // 포트가 열리는지만 본 것이라 닫기 실패는 상관없다
		return nil, err
	}
	q := url.Values{
		"action":        {"login"},
		"client_id":     {"iaas_console"},
		"response_type": {"token id_token"},
		"nonce":         {randomUUID()},
		"scope":         {"openid"},
		"public_key":    {jwk},
		"redirect_uri":  {fmt.Sprintf("http://localhost:%d", Port)},
	}
	loginURL := opt.AuthURL + "?" + q.Encode()

	tokens := make(chan string, 1)
	mux := http.NewServeMux()
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/" {
			http.NotFound(w, r)
			return
		}
		// 토큰은 URL 조각(#...)에 오는데 조각은 서버로 오지 않으니, 페이지 스크립트가 /token 으로 다시 보낸다
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprint(w, loginDonePage)
	})
	mux.HandleFunc("/token", func(w http.ResponseWriter, r *http.Request) {
		tok := r.URL.Query().Get("security_token")
		if tok == "" {
			http.Error(w, "no token", http.StatusBadRequest)
			return
		}
		fmt.Fprint(w, "ok")
		select {
		case tokens <- tok:
		default:
		}
	})
	srv := &http.Server{Handler: mux, ReadHeaderTimeout: 10 * time.Second}
	go func() { _ = srv.Serve(ln) }() // Shutdown 하면 ErrServerClosed 로 끝난다
	defer func() {
		sctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		_ = srv.Shutdown(sctx) // 로그인은 이미 끝났고, 못 닫아도 프로세스가 끝나면 정리된다
	}()

	if err := opt.OpenBrowser(loginURL); err != nil {
		return nil, fmt.Errorf("브라우저를 열지 못했어요: %w", err)
	}

	var tok string
	select {
	case tok = <-tokens:
	case <-time.After(opt.Timeout):
		return nil, errors.New("로그인이 시간 안에 끝나지 않았어요")
	case <-ctx.Done():
		return nil, ctx.Err()
	}

	claims, err := jwtClaims(tok)
	if err != nil {
		return nil, fmt.Errorf("받은 토큰을 읽지 못했어요: %w", err)
	}
	s := &Session{Key: key, Token: tok, Region: opt.Region, Fingerprint: Fingerprint(&key.PublicKey)}
	s.User, _ = claims["sub"].(string)
	s.Tenancy, _ = claims["tenant"].(string)
	if exp, ok := claims["exp"].(float64); ok {
		s.Expires = time.Unix(int64(exp), 0)
	}
	if !strings.HasPrefix(s.User, "ocid1.user.") || !strings.HasPrefix(s.Tenancy, "ocid1.tenancy.") {
		return nil, errors.New("토큰에 사용자·테넌시 정보가 없어요")
	}
	return s, nil
}

// Provider 는 세션으로 OCI Go SDK 를 쓰기 위한 설정 공급자.
// SDK 는 세션 토큰을 설정 파일(security_token_file)로만 받아서, 임시 폴더에 설정·키·토큰을 쓰고 읽게 한다.
// 돌려주는 cleanup 을 부르면 임시 파일을 지운다.
func (s *Session) Provider() (common.ConfigurationProvider, func(), error) {
	dir, err := os.MkdirTemp("", "seatwatch-login-*")
	if err != nil {
		return nil, nil, err
	}
	cleanup := func() { _ = os.RemoveAll(dir) } // 임시 폴더라 못 지워도 OS 가 정리한다
	keyPath := filepath.Join(dir, "key.pem")
	tokPath := filepath.Join(dir, "token")
	cfgPath := filepath.Join(dir, "config")
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(s.Key)})
	cfg := fmt.Sprintf("[DEFAULT]\nfingerprint=%s\nkey_file=%s\ntenancy=%s\nregion=%s\nsecurity_token_file=%s\n",
		s.Fingerprint, keyPath, s.Tenancy, s.Region, tokPath)
	for p, b := range map[string][]byte{keyPath: keyPEM, tokPath: []byte(s.Token), cfgPath: []byte(cfg)} {
		if err := os.WriteFile(p, b, 0o600); err != nil {
			cleanup()
			return nil, nil, err
		}
	}
	p, err := common.ConfigurationProviderForSessionTokenWithProfile(cfgPath, "DEFAULT", "")
	if err != nil {
		cleanup()
		return nil, nil, err
	}
	return p, cleanup, nil
}

// Fingerprint 는 OCI 형식 공개키 지문 (DER 의 MD5, 콜론 구분).
func Fingerprint(pub *rsa.PublicKey) string {
	der, _ := x509.MarshalPKIXPublicKey(pub)
	sum := md5.Sum(der)
	parts := make([]string, len(sum))
	for i, b := range sum {
		parts[i] = fmt.Sprintf("%02x", b)
	}
	return strings.Join(parts, ":")
}

// publicJWK 는 oci-cli 의 to_jwk 와 같은 모양을 base64url 로 감싼 값.
func publicJWK(pub *rsa.PublicKey) (string, error) {
	b, err := json.Marshal(struct {
		Kty string `json:"kty"`
		N   string `json:"n"`
		E   string `json:"e"`
		Kid string `json:"kid"`
	}{"RSA", b64(pub.N.Bytes()), b64(big.NewInt(int64(pub.E)).Bytes()), "Ignored"})
	if err != nil {
		return "", err
	}
	return base64.URLEncoding.EncodeToString(b), nil // oci-cli: urlsafe_b64encode (패딩 있음)
}

func jwtClaims(tok string) (map[string]any, error) {
	parts := strings.Split(tok, ".")
	if len(parts) != 3 {
		return nil, errors.New("JWT 형식이 아니에요")
	}
	raw, err := base64.RawURLEncoding.DecodeString(strings.TrimRight(parts[1], "="))
	if err != nil {
		return nil, err
	}
	var m map[string]any
	return m, json.Unmarshal(raw, &m)
}

func b64(b []byte) string { return base64.RawURLEncoding.EncodeToString(b) }

func randomUUID() string {
	var b [16]byte
	rand.Read(b[:])
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:])
}

const loginDonePage = `<!doctype html><meta charset="utf-8"><title>Seatwatch</title>
<body style="font-family:-apple-system,sans-serif;padding:40px;color:#24211e">
<p id="m">로그인 정보를 Seatwatch 로 보내는 중…</p>
<script>
  var h = location.hash.charAt(0) === '#' ? location.hash.substr(1) : location.hash;
  fetch('/token?' + h).then(function (r) {
    document.getElementById('m').textContent = r.ok
      ? '로그인했어요. 이 창을 닫고 Seatwatch 로 돌아가세요.'
      : '로그인 정보를 받지 못했어요. Seatwatch 에서 다시 시도해 주세요.';
  });
</script>`
