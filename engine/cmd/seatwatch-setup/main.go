// seatwatch-setup: "오라클 계정 연결" 마법사 (oci-cli·jq·openssl 필요 없음).
// 앱(OracleSetup.swift)이 --json 출력을 읽어 진행 상황을 그린다.
package main

import (
	"context"
	"encoding/json"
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
	flag.Parse()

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
