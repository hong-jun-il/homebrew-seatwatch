// seatwatch-setup: "오라클 계정 연결" 마법사 (oci-cli·jq·openssl 필요 없음).
// seatwatch-setup.sh 와 같은 옵션·같은 --json 출력이라 앱은 실행 파일만 바꿔 쓴다.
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
			enc.Encode(e)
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
