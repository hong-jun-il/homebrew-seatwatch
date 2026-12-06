cask "seatwatch" do
  version "0.1.2"
  sha256 "8f5d2a2f4ee733f71a2e634a8ffe581b615346269ab8dd1a5c77f19176b782b8"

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

  zap trash: [
    "~/Library/Logs/Seatwatch",
    "~/Library/Preferences/seatwatch.plist",
    "~/Library/Preferences/local.seatwatch.plist",
  ]
end
