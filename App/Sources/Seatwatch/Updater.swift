import AppKit
import Foundation
import Observation

/// 새 버전 알림과 업데이트 (시안 6a).
///
/// - 확인: GitHub 의 최신 릴리스 태그를 읽어 지금 버전과 비교한다. 켤 때, 그리고 팝오버를 열 때 6시간이 지났으면.
/// - 업데이트: brew 로 설치한 앱이면 "다시 시작"을 누를 때 앱을 끄고, 뒤에서 `brew upgrade --cask` 를 돌린 뒤 새 앱을 연다.
///   찾는 중이었다면 새 앱이 켜지자마자 이어서 찾는다. 사용자가 누르기 전에는 절대 스스로 재시작하지 않는다.
/// - brew 로 설치하지 않았으면(직접 빌드 등) 릴리스 페이지를 연다.
@MainActor @Observable
final class Updater {
    static let shared = Updater()

    static let repo = "hong-jun-il/homebrew-seatwatch"
    static let caskName = "hong-jun-il/seatwatch/seatwatch"
    static var releasesPage: URL { URL(string: "https://github.com/\(repo)/releases/latest")! }

    /// 최신 릴리스 버전 ("0.1.2"). 지금 버전보다 새것일 때만 알림을 띄운다.
    private(set) var latest: String?
    /// 지난 업데이트가 실패했으면 true (brew 가 0 이 아닌 값으로 끝남)
    private(set) var lastUpdateFailed = false
    /// "다시 시작"을 눌러 앱이 꺼지기 직전
    private(set) var restarting = false
    private var checkedAt: Date?

    var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    var available: Bool {
        guard let latest else { return false }
        return Self.isNewer(latest, than: current)
    }

    /// 설치된 진짜 앱에서만 확인한다 (개발 빌드·스냅샷 제외)
    private static let isRealRun: Bool = {
        Bundle.main.bundleIdentifier == "seatwatch" && ProcessInfo.processInfo.environment["SEATWATCH_SNAPSHOT"] == nil
    }()

    // MARK: 버전 확인

    /// 앱을 켤 때: 지난 업데이트 결과를 읽고, 최신 버전을 확인한다.
    func launch() {
        let d = AppSettings.defaults
        if d.object(forKey: Key.exitCode) != nil {
            lastUpdateFailed = d.integer(forKey: Key.exitCode) != 0
            d.removeObject(forKey: Key.exitCode)
        }
        checkIfStale()
    }

    /// 팝오버를 열 때 부른다. 6시간 안에 확인했으면 건너뛴다.
    func checkIfStale() {
        guard Self.isRealRun else { return }
        if let at = checkedAt, Date().timeIntervalSince(at) < 6 * 3600 { return }
        checkedAt = Date()
        Task {
            var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.timeoutInterval = 15
            struct Release: Decodable {
                let tag: String
                enum CodingKeys: String, CodingKey { case tag = "tag_name" }
            }
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                let rel = try? JSONDecoder().decode(Release.self, from: data)
            else { return }
            latest = rel.tag.hasPrefix("v") ? String(rel.tag.dropFirst()) : rel.tag
        }
    }

    /// "0.1.10" > "0.1.9" 처럼 숫자 단위로 비교한다
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: 업데이트

    /// brew 로 설치한 앱이면 brew 경로. Caskroom 에 seatwatch 가 있어야 brew 가 관리하는 설치다.
    var brew: String? {
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let fm = FileManager.default
            if fm.isExecutableFile(atPath: "\(prefix)/bin/brew"), fm.fileExists(atPath: "\(prefix)/Caskroom/seatwatch") {
                return "\(prefix)/bin/brew"
            }
        }
        return nil
    }

    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Seatwatch/update.log")
    }

    /// "다시 시작": 앱이 꺼진 뒤 brew 로 새 버전을 깔고 다시 연다.
    func installAndRestart() {
        guard let brew else {
            NSWorkspace.shared.open(Self.releasesPage)
            return
        }
        restarting = true
        let engine = EngineController.shared
        // 이 맥에서 찾던 중이면 새 앱에서 이어서 찾는다 (원격 러너는 앱과 상관없이 계속 돈다)
        let resume = !engine.isRemote && (engine.phase == .running || engine.phase == .preparing)
        AppSettings.defaults.set(resume, forKey: Key.resume)

        try? FileManager.default.createDirectory(at: Self.logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // 앱이 완전히 끝날 때까지 기다렸다가 업데이트 → 결과 기록 → 새 앱 열기.
        // brew 의 `uninstall quit:` 가 앱을 끄려 할 때 이미 꺼져 있어야 엔진이 깔끔히 정리된다.
        let script = """
            pid="$1"; brew="$2"; app="$3"; log="$4"; cask="$5"
            while kill -0 "$pid" 2>/dev/null; do sleep 0.3; done
            {
              echo "== $(date '+%Y-%m-%d %H:%M:%S') 업데이트"
              "$brew" update --quiet
              "$brew" upgrade --cask "$cask"
            } >>"$log" 2>&1
            code=$?
            defaults write seatwatch updateExitCode -int "$code"
            open "$app"
            """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [
            "-c", script, "seatwatch-update",
            String(ProcessInfo.processInfo.processIdentifier), brew, Bundle.main.bundlePath, Self.logURL.path, Self.caskName,
        ]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            restarting = false
            NSWorkspace.shared.open(Self.releasesPage)
            return
        }
        quitApp()
    }

    /// 새 앱이 켜질 때: 업데이트 전에 찾던 중이었으면 true 를 한 번만 돌려준다
    static func consumeResume() -> Bool {
        let d = AppSettings.defaults
        let v = d.bool(forKey: Key.resume)
        d.removeObject(forKey: Key.resume)
        return v
    }

    func dismissFailure() { lastUpdateFailed = false }

    /// 스냅샷용
    func preview(latest: String?, failed: Bool = false) {
        self.latest = latest
        lastUpdateFailed = failed
    }

    private enum Key {
        static let exitCode = "updateExitCode"
        static let resume = "resumeAfterUpdate"
    }
}
