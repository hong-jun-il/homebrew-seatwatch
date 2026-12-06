cask "seatwatch" do
  version "0.1.0"
  sha256 "REPLACE_WITH_ZIP_SHA256"

  url "https://github.com/hong-jun-il/homebrew-seatwatch/releases/download/v#{version}/Seatwatch-#{version}.zip"
  name "Seatwatch"
  desc "Menu bar app that grabs Oracle Cloud free-tier capacity when it frees up"
  homepage "https://github.com/hong-jun-il/homebrew-seatwatch"

  depends_on macos: ">= :sonoma"

  app "Seatwatch.app"

  # 지우기 전에 앱을 종료한다 (앱이 끝나면서 엔진도 같이 끈다)
  uninstall quit: "seatwatch"

  caveats <<~EOS
    메뉴 막대의 구름 아이콘을 누르고 "오라클 계정 연결"로 처음 설정을 마치세요.
    (브라우저로 로그인하면 API 키·네트워크를 앱이 알아서 만들어요)

    서명·공증되지 않은 앱이라 첫 실행이 막히면
    시스템 설정 > 개인정보 보호 및 보안 > "그래도 열기"를 누르세요.
  EOS

  zap trash: [
    "~/Library/Logs/Seatwatch",
    "~/Library/Preferences/seatwatch.plist",
    "~/Library/Preferences/local.seatwatch.plist",
  ]
end
