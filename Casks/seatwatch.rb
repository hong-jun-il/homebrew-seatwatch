cask "seatwatch" do
  version "0.1.5"
  sha256 "f788b10e954970ece33e1fd39f6dd6faf57de9cbccdbdfbcc3b1eaa4a68011f0"

  url "https://github.com/hong-jun-il/homebrew-seatwatch/releases/download/v#{version}/Seatwatch-#{version}.zip"
  name "Seatwatch"
  desc "Menu bar app that grabs Oracle Cloud free-tier capacity when it frees up"
  homepage "https://github.com/hong-jun-il/homebrew-seatwatch"

  depends_on macos: :sonoma

  app "Seatwatch.app"

  # 지우기 전에 앱을 종료한다 (앱이 끝나면서 엔진도 같이 끈다)
  uninstall quit: "seatwatch"

  caveats <<~EOS
    실행: open /Applications/Seatwatch.app
    열리지 않으면: 시스템 설정 > 개인정보 보호 및 보안 > 그래도 열기
  EOS

  # --zap 으로 완전히 지울 때만: 앱이 미리 놓아둔 정리 스크립트로 등록된 원격 러너에서도 Seatwatch 를 지운다
  # (일반 uninstall·업데이트 때는 돌지 않는다). 스크립트가 없으면(러너를 안 썼으면) 그냥 넘어간다.
  zap script: {
        executable:   "/bin/bash",
        args:         ["-c", '[ -x "$1" ] && "$1"; exit 0', "seatwatch-zap",
                       "#{Dir.home}/Library/Application Support/Seatwatch/purge-runners.sh"],
        must_succeed: false,
      },
      trash:  [
        "~/Library/Application Support/Seatwatch",
        "~/Library/Logs/Seatwatch",
        "~/Library/Preferences/local.seatwatch.plist",
        "~/Library/Preferences/seatwatch.plist",
      ]
end
