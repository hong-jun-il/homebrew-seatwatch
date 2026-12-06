package ocisetup

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"

	"github.com/oracle/oci-go-sdk/v65/common"
	"github.com/oracle/oci-go-sdk/v65/identity"
)

// DeleteOwnKey 는 프로필의 API 키로 접속해 그 키 자신을 오라클에서 지우고, 이 맥의 설정 칸과 키 파일도 지운다.
// 러너를 모두 지울 때 러너 전용 키(seatwatch-runner)를 정리하는 데 쓴다.
// 오라클 사용자는 정책 없이도 자기 API 키를 지울 수 있다. 이미 오라클에서 지워진 키면(404) 이 맥 쪽만 정리한다.
func DeleteOwnKey(ctx context.Context, configPath, profile string) error {
	cfg, err := readConfig(configPath)
	if err != nil {
		return fail("설정 파일을 읽지 못했어요: %v", err)
	}
	p, ok := cfg[profile]
	if !ok {
		return nil // 이미 없음
	}
	keyFile := p["key_file"]
	if pem, err := os.ReadFile(keyFile); err == nil && p["user"] != "" && p["fingerprint"] != "" {
		prov := common.NewRawConfigurationProvider(p["tenancy"], p["user"], p["region"], p["fingerprint"], string(pem), nil)
		id, err := identity.NewIdentityClientWithConfigurationProvider(prov)
		if err != nil {
			return err
		}
		user, fp := p["user"], p["fingerprint"]
		_, err = id.DeleteApiKey(ctx, identity.DeleteApiKeyRequest{UserId: &user, Fingerprint: &fp})
		var se common.ServiceError
		notFound := errors.As(err, &se) && se.GetHTTPStatusCode() == http.StatusNotFound
		if err != nil && !notFound {
			return fail("오라클에서 키를 지우지 못했어요: %v", err)
		}
	}
	if err := removeProfile(configPath, profile); err != nil {
		return fail("설정 파일을 고치지 못했어요: %v", err)
	}
	// 앱이 만든 키 파일만 지운다 (마법사가 만드는 이름: <프로필>_api_key.pem / _public.pem)
	dir := filepath.Dir(keyFile)
	if keyFile == filepath.Join(dir, profile+"_api_key.pem") {
		_ = os.Remove(keyFile)
		_ = os.Remove(filepath.Join(dir, profile+"_api_key_public.pem"))
	}
	return nil
}
