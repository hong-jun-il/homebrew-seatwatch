cask "seatwatch" do
  version "0.1.0"
  sha256 "REPLACE_WITH_ZIP_SHA256"

  url "https://github.com/hong-jun-il/homebrew-seatwatch/releases/download/v#{version}/Seatwatch-#{version}.zip"
  name "Seatwatch"
  desc "Menu bar app that grabs Oracle Cloud free-tier capacity when it frees up"
  homepage "https://github.com/hong-jun-il/homebrew-seatwatch"

  depends_on macos: ">= :sonoma"
  depends_on formula: "oci-cli" # 첫 설정(브라우저 로그인)에만 필요

  app "Seatwatch.app"

  # 지우기 전에 앱을 종료한다 (앱이 끝나면서 엔진도 같이 끈다)
  uninstall quit: "local.seatwatch"

  caveats <<~EOS
    처음 한 번 오라클 API 키를 설정하세요:
      #{appdir}/Seatwatch.app/Contents/Resources/seatwatch-setup.sh --region <지역>

    서명되지 않은 앱이라 첫 실행이 막히면
    시스템 설정 > 개인정보 보호 및 보안 > "그래도 열기"를 누르세요.
  EOS

  zap trash: [
    "~/Library/Logs/Seatwatch",
    "~/Library/Preferences/local.seatwatch.plist",
  ]
end
