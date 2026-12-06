import CryptoKit
import Foundation
import Observation

/// 원격 러너의 엔진·서비스 설정을 앱과 같은 버전으로 맞춘다 (시안 7a~7c).
///
/// 앱을 업데이트해도 서버에 복사해 둔 엔진은 그대로라, 러너에 연결할 때마다 확인한다.
///  1. 확인: 서버 엔진의 지문(sha256)을 앱 안 엔진과 비교하고, 서비스 설정(systemd)·로그 정리 설정도 지금 앱이 만들 내용과 비교한다
///  2. 다르면: 새 엔진을 임시 이름으로 복사한 뒤, 돌고 있었으면 잠깐 끄고 → 바꾸고 → 다시 켠다.
///     엔진은 다시 켜질 때 직전 요청 시각을 보고 간격을 지켜서 429 가 나지 않는다.
///  오라클 키·설정 파일(seatwatch.env)·시도 기록은 건드리지 않는다. 같으면 아무것도 보여 주지 않는다.
@MainActor @Observable
final class RunnerUpdater {
    static let shared = RunnerUpdater()

    enum State: Equatable { case idle, updating, failed }
    private(set) var state: State = .idle
    /// 엔진을 갈아 끼우는 동안 들어오는 "멈춤" 기록은 사용자가 멈춘 게 아니라 화면에 반영하지 않는다
    private(set) var quietUntil = Date.distantPast
    /// 마지막 확인 결과 한 줄 (개발용 출력·디버깅)
    private(set) var lastNote = ""

    private var busy = false
    /// 이번 실행에서 이미 맞춰 둔 러너 (연결이 끊겼다 다시 붙을 때마다 확인하지 않게)
    private var settled: Set<String> = []

    /// 러너에 연결할 때 부른다. 이번 실행에서 이미 맞췄으면 건너뛴다.
    func checkIfNeeded(_ r: RemoteRunner) {
        guard !settled.contains(r.host) else { return }
        Task { await update(r) }
    }

    /// 실패 띠의 "다시 시도"
    func retry() {
        guard let r = Runners.active else { return }
        settled.remove(r.host)
        Task { await update(r) }
    }

    /// 개발용: 지금 바로 확인·업데이트하고 끝날 때까지 기다린다 (SEATWATCH_TEST_UPDATE)
    func updateNow(_ r: RemoteRunner) async { await update(r) }

    // MARK: 확인·바꾸기

    private func update(_ r: RemoteRunner) async {
        guard !busy, let amd = Self.localHash("amd64"), let arm = Self.localHash("arm64") else { return }
        busy = true
        defer { busy = false }
        let ssh = Self.sshArgs(r)

        let check = await RunnerInstaller.exec("/usr/bin/ssh", ssh + [r.host, "bash -s"], stdin: Self.checkScript(amd: amd, arm: arm))
        // 접속이 안 되면 조용히 넘어간다 (연결 끊김 화면이 따로 있고, 다시 붙을 때 다시 확인한다)
        guard check.status == 0, let arch = Self.value("ARCH", in: check.out) else {
            lastNote = "확인하지 못함 (접속 안 됨 등) · \(check.lastErr)"
            return
        }
        let want = arch == "arm64" ? arm : amd
        let engineSame = check.out.contains("ENGINE_SAME")
        if engineSame && check.out.contains("UNIT_SAME") && check.out.contains("ROT_SAME") {
            Self.remember(r.host, want)
            settled.insert(r.host)
            if state == .failed { state = .idle }
            lastNote = "이미 같음 (\(arch))"
            return
        }

        state = .updating
        if !engineSame {
            guard let engine = RunnerInstaller.enginePath(arch) else { return fail("앱에 \(arch) 엔진이 없음") }
            let up = await RunnerInstaller.exec("/usr/bin/scp", ["-q"] + ssh + [engine, "\(r.host):seatwatch/seatwatch-engine.new"])
            guard up.status == 0 else { return fail("엔진 복사 실패 · \(up.lastErr)") }
        }
        quietUntil = Date().addingTimeInterval(20)
        let apply = await RunnerInstaller.exec("/usr/bin/ssh", ssh + [r.host, "bash -s"], stdin: Self.applyScript)
        guard apply.status == 0, apply.out.contains("UPDATE_OK") else { return fail("바꾸기 실패 · \(apply.lastErr)") }
        Self.remember(r.host, want)
        settled.insert(r.host)
        quietUntil = Date().addingTimeInterval(5)
        state = .idle
        lastNote =
            "바꿈 (\(arch)) · 엔진 \(engineSame ? "그대로" : "새로") · 서비스 설정 \(check.out.contains("UNIT_SAME") && check.out.contains("ROT_SAME") ? "그대로" : "새로")"
    }

    /// 스냅샷용
    func preview(_ s: State) { state = s }

    private func fail(_ why: String) {
        quietUntil = .distantPast
        state = .failed
        lastNote = why
    }

    // MARK: 서버에서 돌리는 스크립트

    /// 확인만: ARCH=… / ENGINE_SAME|DIFF / UNIT_SAME|DIFF / ROT_SAME|DIFF
    static func checkScript(amd: String, arm: String) -> String {
        RunnerInstaller.serviceFiles + """
            cd ~/seatwatch || exit 1
            case "$(uname -m)" in
              x86_64 | amd64) echo ARCH=amd64; WANT=\(amd) ;;
              aarch64 | arm64) echo ARCH=arm64; WANT=\(arm) ;;
              *) exit 1 ;;
            esac
            HAVE=$(sha256sum seatwatch-engine 2>/dev/null | cut -c1-64)
            [ "$HAVE" = "$WANT" ] && echo ENGINE_SAME || echo ENGINE_DIFF
            render_unit | cmp -s - /etc/systemd/system/seatwatch.service && echo UNIT_SAME || echo UNIT_DIFF
            render_rot | cmp -s - /etc/logrotate.d/seatwatch && echo ROT_SAME || echo ROT_DIFF

            """
    }

    /// 바꾸기: 서비스 설정을 새로 쓰고, 새 엔진이 올라와 있으면 갈아 끼운다. 돌고 있었으면 다시 켠다.
    static let applyScript =
        RunnerInstaller.serviceFiles + """
            set -e
            cd ~/seatwatch
            WAS=0; systemctl is-active --quiet seatwatch && WAS=1
            [ "$WAS" = 1 ] && sudo systemctl stop seatwatch
            if [ -f seatwatch-engine.new ]; then mv -f seatwatch-engine.new seatwatch-engine && chmod 755 seatwatch-engine; fi
            render_unit | sudo tee /etc/systemd/system/seatwatch.service >/dev/null
            render_rot | sudo tee /etc/logrotate.d/seatwatch >/dev/null
            sudo systemctl daemon-reload
            [ "$WAS" = 1 ] && sudo systemctl start seatwatch
            echo UPDATE_OK

            """

    // MARK: 도우미

    private static func sshArgs(_ r: RemoteRunner) -> [String] {
        [
            "-i", (r.key as NSString).expandingTildeInPath, "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=10",
        ]
    }

    private static func value(_ key: String, in out: String) -> String? {
        out.split(separator: "\n").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
    }

    private static var hashes: [String: String] = [:]

    /// 앱 안에 든 리눅스용 엔진의 지문
    static func localHash(_ arch: String) -> String? {
        if let h = hashes[arch] { return h }
        guard let path = RunnerInstaller.enginePath(arch), let data = FileManager.default.contents(atPath: path) else { return nil }
        let h = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        hashes[arch] = h
        return h
    }

    // MARK: 러너 목록 표시용 (시안 7c)

    private static let key = "runnerEngineHashes"

    private static func remember(_ host: String, _ hash: String) {
        var m = AppSettings.defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        m[host] = hash
        AppSettings.defaults.set(m, forKey: key)
    }

    /// 마지막으로 확인했을 때 이 러너의 엔진이 앱과 같았는지. 확인한 적이 없으면 nil.
    static func isUpToDate(_ host: String) -> Bool? {
        guard let h = (AppSettings.defaults.dictionary(forKey: key) as? [String: String])?[host] else { return nil }
        return h == localHash("amd64") || h == localHash("arm64")
    }
}
