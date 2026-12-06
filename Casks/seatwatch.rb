cask "seatwatch" do
  version "0.1.3"
  sha256 "22a0b1f03507243aa3cb979eaba38ecce632c574ff4b16647ace8e9b0980dfa4"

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
