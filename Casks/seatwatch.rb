cask "seatwatch" do
  version "0.1.0"
  sha256 "1f34695d424127d4d2bf3260d897f9eb3db12f91187dd7f3205f697d2e6b40fc"

  url "https://github.com/hong-jun-il/homebrew-seatwatch/releases/download/v#{version}/Seatwatch-#{version}.zip"
  name "Seatwatch"
  desc "Menu bar app that grabs Oracle Cloud free-tier capacity when it frees up"
  homepage "https://github.com/hong-jun-il/homebrew-seatwatch"

  depends_on macos: :sonoma

  app "Seatwatch.app"

  # 막 설치한 앱은 macOS 가 아직 몰라서 `open -a seatwatch` 가 "찾을 수 없음"이 된다. 바로 등록해 둔다.
  postflight do
    system_command "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                   args: ["-f", "#{appdir}/Seatwatch.app"]
  end

  # 지우기 전에 앱을 종료한다 (앱이 끝나면서 엔진도 같이 끈다)
  uninstall quit: "seatwatch"

  caveats <<~EOS
    실행: open -a seatwatch
    열리지 않으면: 시스템 설정 > 개인정보 보호 및 보안 > 그래도 열기
  EOS

  zap trash: [
    "~/Library/Logs/Seatwatch",
    "~/Library/Preferences/seatwatch.plist",
    "~/Library/Preferences/local.seatwatch.plist",
  ]
end
