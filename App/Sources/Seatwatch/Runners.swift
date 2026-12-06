import Foundation

/// 원격 러너 하나: 엔진이 systemd 서비스로 도는 서버. 앱은 SSH 로 이벤트를 따라 읽는다.
struct RemoteRunner: Codable, Identifiable, Equatable, Hashable {
    var name: String
    var host: String  // user@주소
    var key: String  // SSH 개인키 경로
    var id: String { host }
}

/// 러너 목록과 지금 요청을 보내는 러너. 활성 러너 주소가 비어 있으면 "이 맥".
/// (예전 설정 키 remoteHost·remoteKey 를 그대로 활성 러너로 쓴다)
@MainActor
enum Runners {
    private static let listKey = "remoteRunners"
    private static var d: UserDefaults { AppSettings.defaults }

    static var list: [RemoteRunner] {
        get {
            guard let data = d.data(forKey: listKey),
                let v = try? JSONDecoder().decode([RemoteRunner].self, from: data)
            else { return [] }
            return v
        }
        set {
            d.set(try? JSONEncoder().encode(newValue), forKey: listKey)
            CleanupKit.refresh(newValue)  // brew uninstall --zap 때 쓸 러너 목록도 맞춘다
        }
    }

    /// 지금 활성 러너 (nil 이면 이 맥)
    static var active: RemoteRunner? {
        let host = AppSettings.remoteHost
        guard !host.isEmpty else { return nil }
        return list.first { $0.host == host } ?? RemoteRunner(name: "원격 러너", host: host, key: AppSettings.remoteKey)
    }

    static func setActive(_ r: RemoteRunner?) {
        d.set(r?.host ?? "", forKey: AppSettings.Key.remoteHost)
        if let r { d.set(r.key, forKey: AppSettings.Key.remoteIdentity) }
    }

    static func add(_ r: RemoteRunner) {
        var l = list.filter { $0.host != r.host }
        l.append(r)
        list = l
    }

    /// 같은 자리에서 바꾼다 (목록 순서 유지). 주소가 바뀌어도 된다.
    static func replace(_ old: RemoteRunner, with new: RemoteRunner) {
        var l = list
        if let i = l.firstIndex(where: { $0.host == old.host }) {
            l.removeAll { $0.host == new.host && $0.host != old.host }
            if let j = l.firstIndex(where: { $0.host == old.host }) { l[j] = new } else { l.insert(new, at: min(i, l.count)) }
        } else {
            l.append(new)
        }
        list = l
    }

    /// 러너 서버의 엔진을 끄고 자동 실행도 꺼 둔다 (재부팅 때 혼자 켜지지 않게). SSH 가 안 되면 false.
    static func stopEngine(on r: RemoteRunner) async -> Bool {
        let res = await RunnerInstaller.exec(
            "/usr/bin/ssh",
            [
                "-i", (r.key as NSString).expandingTildeInPath, "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                r.host, "sudo systemctl disable --now seatwatch 2>/dev/null; true",
            ])
        return res.status == 0
    }

    /// 러너 서버에서 Seatwatch 를 완전히 지운다: 서비스를 끄고 서비스 설정·엔진·키·기록이 든 ~/seatwatch 를 지운다.
    /// 서버(가상머신) 자체는 지우지 않는다. SSH 가 안 되면 false.
    /// 러너 서버에서 돌릴 정리 스크립트 (앱의 "서버에서도 지우기"와 brew uninstall --zap 이 같이 쓴다)
    nonisolated static let purgeScript = """
        sudo systemctl disable --now seatwatch 2>/dev/null
        sudo rm -f /etc/systemd/system/seatwatch.service /etc/logrotate.d/seatwatch
        sudo systemctl daemon-reload
        rm -rf ~/seatwatch
        echo PURGED
        """

    static func purgeServer(_ r: RemoteRunner) async -> Bool {
        let script = purgeScript
        let res = await RunnerInstaller.exec(
            "/usr/bin/ssh",
            [
                "-i", (r.key as NSString).expandingTildeInPath, "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                r.host, "bash -s",
            ], stdin: script)
        return res.status == 0 && res.out.contains("PURGED")
    }

    /// 러너 전용 오라클 키(seatwatch-runner)를 오라클과 이 맥에서 지운다. 남은 러너가 없을 때만 부른다
    /// (모든 러너가 같은 키를 쓴다). 다음에 러너를 추가하면 키를 새로 만든다.
    static func deleteRunnerKey() async -> Bool {
        guard OracleSetup.runnerKey.isReady else { return true }
        guard let tool = await MainActor.run(body: { OracleSetup.setupPath() }) else { return false }
        let res = await RunnerInstaller.exec(tool, ["--delete-key", "--profile", "seatwatch-runner", "--json"])
        return res.status == 0
    }

    static func remove(_ r: RemoteRunner) {
        list = list.filter { $0.host != r.host }
    }

    /// 예전 버전에서 defaults 로만 켜 둔 원격 러너를 목록에 올린다
    static func migrate() {
        let host = AppSettings.remoteHost
        if !host.isEmpty, !list.contains(where: { $0.host == host }) {
            add(RemoteRunner(name: "GCP 러너", host: host, key: AppSettings.remoteKey))
        }
    }

    /// SSH 개인키 자동 감지: 이 프로젝트 키(oci_ed25519)를 먼저 보고, 없으면 OpenSSH 기본 이름을 최신 방식부터 본다.
    /// 엔진의 sshKeyNames(engine/main.go)와 같은 순서여야 한다.
    static func detectKey() -> String {
        let home = NSHomeDirectory()
        for k in ["oci_ed25519", "id_ed25519", "id_rsa", "id_ecdsa"] {
            let p = "\(home)/.ssh/\(k)"
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return "\(home)/.ssh/id_ed25519"
    }

    /// 연결 테스트 결과
    enum TestResult: Equatable {
        case idle, running
        case ok(String)
        case fail(String)
    }

    /// SSH 로 붙어서 엔진 서비스 상태를 본다 (BatchMode: 비밀번호를 묻지 않음)
    static func test(host: String, key: String) async -> TestResult {
        let started = Date()
        let script = "systemctl is-active seatwatch 2>/dev/null; test -f ~/seatwatch/seatwatch-engine && echo ENGINE_OK"
        let r = await RunnerInstaller.exec(
            "/usr/bin/ssh",
            [
                "-i", (key as NSString).expandingTildeInPath,
                "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=8",
                host, script,
            ])
        let status = r.status
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        let o = r.out
        let e = r.err
        if status == 255 {
            let last = e.split(separator: "\n").last.map(String.init) ?? "연결 실패"
            return .fail("연결하지 못했어요 · \(RunnerInstaller.Result.friendly(last))")
        }
        if !o.contains("ENGINE_OK") {
            return .fail("연결은 됐지만 엔진이 설치돼 있지 않아요")
        }
        let active = o.split(separator: "\n").first == "active"
        return .ok("연결됨 · 엔진 \(active ? "실행 중" : "멈춤") · 응답 \(ms)ms")
    }
}
