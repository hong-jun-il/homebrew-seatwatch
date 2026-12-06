// seatwatch-setup: "오라클 계정 연결" 마법사 (oci-cli·jq·openssl 필요 없음).
// 앱(OracleSetup.swift)이 --json 출력을 읽어 진행 상황을 그린다.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"seatwatch/engine/ocisetup"
)

func main() {
	var o ocisetup.Options
	jsonOut := flag.Bool("json", false, "한 줄 JSON 진행 상황")
	flag.StringVar(&o.Region, "region", "", "홈 리전")
	flag.StringVar(&o.Profile, "profile", "", "프로필 이름 (기본 seatwatch, 러너 seatwatch-runner)")
	flag.StringVar(&o.Config, "config", "", "설정 파일 (기본 ~/.oci/config)")
	flag.StringVar(&o.KeyDir, "key-dir", "", "키 폴더 (기본: 설정 파일 폴더)")
	flag.BoolVar(&o.Runner, "runner", false, "원격 러너 전용 사용자·키 만들기")
	flag.BoolVar(&o.NoNetwork, "no-network", false, "네트워크 확인·생성 안 함")
	flag.BoolVar(&o.NoWait, "no-wait", false, "키 적용을 기다리지 않음")
	flag.BoolVar(&o.Reset, "reset", false, "이 프로필이 이미 있어도 지우고 처음부터 (키가 안 맞을 때)")
	deleteKey := flag.Bool("delete-key", false, "프로필의 API 키를 오라클과 이 맥에서 지운다 (러너를 모두 지울 때)")
	flag.Parse()

	if *deleteKey {
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		cfg := o.Config
		if cfg == "" {
			cfg = os.Getenv("HOME") + "/.oci/config"
		}
		err := ocisetup.DeleteOwnKey(ctx, cfg, o.Profile)
		ok, msg := err == nil, "키를 지웠어요"
		if err != nil {
			msg = err.Error()
		}
		_ = json.NewEncoder(os.Stdout).Encode(ocisetup.Event{Type: "result", OK: &ok, Msg: msg})
		if err != nil {
			os.Exit(1)
		}
		return
	}

	if *jsonOut {
		// 키 자리가 찼을 때: 앱이 고른 결과를 표준 입력으로 한 줄 보낸다 {"delete":["지문",…]} (빈 목록이면 취소)
		in := bufio.NewScanner(os.Stdin)
		o.Ask = func([]ocisetup.KeyChoice) ([]string, error) {
			if !in.Scan() {
				return nil, errors.New("입력이 끊겼어요")
			}
			var ans struct {
				Delete []string `json:"delete"`
			}
			if err := json.Unmarshal(in.Bytes(), &ans); err != nil {
				return nil, err
			}
			return ans.Delete, nil
		}
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	enc := json.NewEncoder(os.Stdout)
	enc.SetEscapeHTML(false)
	err := ocisetup.Run(ctx, o, func(e ocisetup.Event) {
		if *jsonOut {
			_ = enc.Encode(e) // stdout 이 닫히면 앱이 이미 끝난 것이라 할 일이 없다
			return
		}
		switch {
		case e.Type == "result" && *e.OK, e.State == "done":
			fmt.Println("✓", e.Msg)
		case e.Type == "result", e.State == "error":
			fmt.Fprintln(os.Stderr, "✗", e.Msg)
		default:
			fmt.Println("▸", e.Msg)
		}
	})
	if err != nil {
		os.Exit(1)
	}
}
