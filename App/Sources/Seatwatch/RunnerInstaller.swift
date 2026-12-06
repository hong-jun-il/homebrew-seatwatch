import Foundation
import Observation

/// 원격 러너 원클릭 설치: 앱이 SSH 로 서버에 엔진·러너 전용 열쇠·설정·systemd 서비스를 올린다.
/// (예전에는 저장소와 Go 가 있는 맥에서 server/deploy.sh 를 직접 실행해야 했다)
///
/// 서버 조건: SSH 키로 접속되는 리눅스(systemd), 비밀번호 없이 sudo 되는 사용자 (GCP·OCI 의 ubuntu 기본값)
/// 설치만 하고 켜지는 않는다. 켜는 건 러너를 고를 때 (한 번에 한 러너만 요청하도록). 다시 설치할 때 이미 돌고 있었으면 다시 켠다.
@MainActor @Observable
final class RunnerInstaller {
    enum StepID: String, CaseIterable {
        case connect, engine, keys, service
        var title: String {
            switch self {
            case .connect: "서버 확인"
            case .engine: "엔진"
            case .keys: "오라클 키·설정"
            case .service: "자동 실행 등록"
            }
        }
    }
    typealias Step = OracleSetup.Step

    enum Phase: Equatable {
        case idle, running
        case finished(ok: Bool, msg: String)
    }
    var phase: Phase = .idle
    var steps: [StepID: Step] = [:]

    private var cancelled = false

    func reset() {
        if phase != .running {
            phase = .idle
            steps = [:]
        }
    }
    func cancel() { cancelled = true }

    func install(host: String, key: String) {
        guard phase != .running else { return }
        cancelled = false
        steps = Dictionary(uniqueKeysWithValues: StepID.allCases.map { ($0, Step()) })
        phase = .running
        Task { await run(host: host, key: (key as NSString).expandingTildeInPath) }
    }

    // MARK: 설치 순서

    private func run(host: String, key: String) async {
        let ssh = ["-i", key, "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=10"]

        // 1. 접속·아키텍처·sudo 확인
        set(.connect, .running, "접속하는 중…")
        let probe = await Self.exec(
            "/usr/bin/ssh",
            ssh + [
                host,
                "uname -m; echo \"$HOME\"; id -un; (. /etc/os-release 2>/dev/null; echo \"${NAME:-Linux}\"); test -f ~/seatwatch/seatwatch-engine && echo HAD_ENGINE; sudo -n true 2>/dev/null && echo SUDO_OK; command -v systemctl >/dev/null && echo SYSTEMD_OK; mkdir -p ~/seatwatch/oci && chmod 700 ~/seatwatch/oci && echo DIR_OK",
            ])
        guard probe.status == 0 else { return fail(.connect, "접속하지 못했어요 · \(probe.lastErr)") }
        let lines = probe.out.split(separator: "\n").map(String.init)
        guard lines.count >= 4 else { return fail(.connect, "서버 정보를 읽지 못했어요") }
        let arch = lines[0]
        let home = lines[1]
        let user = lines[2]
        let os = lines[3]
        let reinstall = lines.contains("HAD_ENGINE")
        guard lines.contains("SYSTEMD_OK") else { return fail(.connect, "systemd 가 없는 서버예요 (Ubuntu 같은 리눅스가 필요해요)") }
        guard lines.contains("SUDO_OK") else { return fail(.connect, "\(user) 사용자가 비밀번호 없이 sudo 를 쓸 수 없어요") }
        guard lines.contains("DIR_OK") else { return fail(.connect, "~/seatwatch 폴더를 만들지 못했어요") }
        let goArch: String
        switch arch {
        case "x86_64", "amd64": goArch = "amd64"
        case "aarch64", "arm64": goArch = "arm64"
        default: return fail(.connect, "지원하지 않는 CPU 예요: \(arch)")
        }
        let archLabel = goArch == "arm64" ? "ARM64" : "x86-64"
        set(.connect, .done, "\(user) · \(os) · \(archLabel)")
        if cancelled { return finish(false, "취소했어요") }

        // 2. 엔진 (번들에 든 리눅스용)
        guard let engine = Self.enginePath(goArch) else { return fail(.engine, "앱에 이 서버용(\(archLabel)) 엔진이 들어 있지 않아요") }
        let mb = ((try? FileManager.default.attributesOfItem(atPath: engine)[.size] as? Int) ?? 0) / 1_000_000
        set(.engine, .running, "복사하는 중… (\(mb)MB)")
        let up = await Self.exec("/usr/bin/scp", ["-q"] + ssh + [engine, "\(host):seatwatch/seatwatch-engine.new"])
        guard up.status == 0 else { return fail(.engine, "엔진을 복사하지 못했어요 · \(up.lastErr)") }
        set(.engine, .done, "Seatwatch 엔진 · \(archLabel)용")
        if cancelled { return finish(false, "취소했어요") }

        // 3. 러너 전용 열쇠 + 설정 + 시도 기록
        set(.keys, .running, "복사하는 중…")
        guard let prof = Self.ociProfile("seatwatch-runner") else {
            return fail(.keys, "러너 전용 키가 아직 없어요. 먼저 만들어 주세요")
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("seatwatch-install-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try FileManager.default.createDirectory(
                at: tmp, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let remote = "\(home)/seatwatch"
            let config = """
                [seatwatch-runner]
                user=\(prof["user"] ?? "")
                fingerprint=\(prof["fingerprint"] ?? "")
                key_file=\(remote)/oci/key.pem
                tenancy=\(prof["tenancy"] ?? "")
                region=\(prof["region"] ?? "")

                """
            try write(config, tmp.appendingPathComponent("config"))
            try FileManager.default.copyItem(
                atPath: (prof["key_file"] ?? "").expandingTilde,
                toPath: tmp.appendingPathComponent("key.pem").path)
            // 확보할 서버에 넣을 SSH 공개키 = 지금 러너에 접속한 키의 공개키 (맥에서 그대로 접속하려고)
            let pub = key + ".pub"
            guard FileManager.default.fileExists(atPath: pub) else { return fail(.keys, "SSH 공개키가 없어요: \(pub)") }
            try FileManager.default.copyItem(atPath: pub, toPath: tmp.appendingPathComponent("target_key.pub").path)
            let envText = Self.envFile(
                base: AppSettings.engineEnvironment, target: EngineController.shared.target, remote: remote, key: key)
            try write(envText, tmp.appendingPathComponent("seatwatch.env"))
            // 이 맥의 시도 기록: 서버에 기록이 없을 때만 쓰여서 간격·통계가 이어진다
            let local = AppSettings.logsFolder.appendingPathComponent("attempts.jsonl")
            if FileManager.default.fileExists(atPath: local.path) {
                try FileManager.default.copyItem(at: local, to: tmp.appendingPathComponent("attempts.upload"))
            }
        } catch {
            return fail(.keys, "올릴 파일을 준비하지 못했어요 · \(error.localizedDescription)")
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        let ups = await Self.exec("/usr/bin/scp", ["-q"] + ssh + files.map { tmp.appendingPathComponent($0).path } + ["\(host):seatwatch/"])
        guard ups.status == 0 else { return fail(.keys, "키·설정을 복사하지 못했어요 · \(ups.lastErr)") }
        let target = EngineController.shared.target
        set(.keys, .done, "서버 만들기 전용 키 · \(target.name) \(target.specLine) · \(AppSettings.interval)초 간격")
        if cancelled { return finish(false, "취소했어요") }

        // 4. 서비스 등록 (설치만. 이미 돌고 있었으면 새 엔진으로 다시 켠다)
        set(.service, .running, "등록하는 중…")
        let script =
            Self.serviceFiles + """
                set -e
                cd ~/seatwatch
                WAS=0; systemctl is-active --quiet seatwatch && WAS=1
                sudo systemctl stop seatwatch 2>/dev/null || true
                mv -f seatwatch-engine.new seatwatch-engine && chmod 755 seatwatch-engine
                mv -f config key.pem oci/ && chmod 600 oci/config oci/key.pem seatwatch.env
                [ -f attempts.jsonl ] || { [ -f attempts.upload ] && mv attempts.upload attempts.jsonl; }; rm -f attempts.upload
                touch events.jsonl
                render_unit | sudo tee /etc/systemd/system/seatwatch.service >/dev/null
                render_rot | sudo tee /etc/logrotate.d/seatwatch >/dev/null
                sudo systemctl daemon-reload
                # 켜 둘지는 러너를 고를 때 정한다. 설치만 한 러너가 재부팅 때 혼자 켜지지 않게 enable 하지 않는다
                if [ "$WAS" = 1 ]; then sudo systemctl enable --now seatwatch >/dev/null 2>&1 && echo RESTARTED; else sudo systemctl disable seatwatch >/dev/null 2>&1 || true; fi
                echo INSTALL_OK
                """
        let svc = await Self.exec("/usr/bin/ssh", ssh + [host, "bash -s"], stdin: script)
        guard svc.status == 0, svc.out.contains("INSTALL_OK") else { return fail(.service, "자동 실행을 등록하지 못했어요 · \(svc.lastErr)") }
        set(.service, .done, svc.out.contains("RESTARTED") ? "새 엔진으로 다시 시작함" : "등록됨 · 이 러너를 고르면 시작해요")
        finish(true, reinstall ? "업데이트 완료 · 엔진과 설정을 새로 바꿨어요" : "설치 완료")
    }

    // MARK: 도우미

    private func set(_ id: StepID, _ st: OracleSetup.StepState, _ msg: String) {
        steps[id] = Step(state: st, msg: msg)
    }
    private func fail(_ id: StepID, _ msg: String) {
        set(id, .error, msg)
        finish(false, msg)
    }
    private func finish(_ ok: Bool, _ msg: String) { phase = .finished(ok: ok, msg: msg) }

    private func write(_ text: String, _ url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// 러너의 seatwatch.env 내용. 공통 설정 위에 지금 찾는 대상(서버 목록에서 고른 사양)을 덮어쓴다.
    /// 대상을 빠뜨리면 엔진이 기본값(ARM a1-free)으로 찾다가 이미 있는 서버를 보고 멈춘다.
    nonisolated static func envFile(base: [String: String], target: SearchTarget, remote: String, key: String) -> String {
        var env = base
        env.merge(target.environment) { _, new in new }
        env["PROFILE"] = "seatwatch-runner"
        env["OCI_CLI_CONFIG_FILE"] = "\(remote)/oci/config"
        env["SSH_KEY"] = "\(remote)/target_key.pub"
        env["LOG_FILE"] = "\(remote)/seatwatch.log"
        env["SSH_KEY_HINT"] = "~/.ssh/" + (key as NSString).lastPathComponent
        return env.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n") + "\n"
    }

    /// 서버에 둘 서비스 설정(systemd)과 로그 정리 설정을 그리는 셸 함수. 설치와 자동 업데이트(RunnerUpdater)가 같이 쓴다.
    /// 내용이 바뀌면 다음에 러너에 연결할 때 자동 업데이트가 서버 쪽도 새로 쓴다.
    static let serviceFiles = """
        render_unit() {
        cat <<UNIT
        [Unit]
        Description=Seatwatch - OCI capacity watcher
        After=network-online.target
        Wants=network-online.target

        [Service]
        User=$(id -un)
        WorkingDirectory=$HOME/seatwatch
        EnvironmentFile=$HOME/seatwatch/seatwatch.env
        Environment=SEATWATCH_JSON=1
        ExecStart=$HOME/seatwatch/seatwatch-engine
        StandardOutput=append:$HOME/seatwatch/events.jsonl
        StandardError=journal
        Restart=on-failure
        RestartSec=300

        [Install]
        WantedBy=multi-user.target
        UNIT
        }
        render_rot() {
        cat <<ROT
        $HOME/seatwatch/events.jsonl {
            size 10M
            rotate 1
            copytruncate
            missingok
            notifempty
        }
        ROT
        }

        """

    static func enginePath(_ arch: String) -> String? {
        if let p = Bundle.main.path(forResource: "seatwatch-engine", ofType: nil, inDirectory: "runner/linux-\(arch)") { return p }
        let dev = NSHomeDirectory() + "/project/seatwatch/build/Seatwatch.app/Contents/Resources/runner/linux-\(arch)/seatwatch-engine"
        return FileManager.default.fileExists(atPath: dev) ? dev : nil
    }

    /// ~/.oci/config 의 [프로필] 값들
    static func ociProfile(_ name: String) -> [String: String]? {
        guard let text = try? String(contentsOfFile: NSHomeDirectory() + "/.oci/config", encoding: .utf8) else { return nil }
        var inSection = false
        var out: [String: String] = [:]
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inSection = line == "[\(name)]"
                continue
            }
            guard inSection, let eq = line.firstIndex(of: "=") else { continue }
            out[String(line[..<eq]).trimmingCharacters(in: .whitespaces)] = String(line[line.index(after: eq)...]).trimmingCharacters(
                in: .whitespaces)
        }
        return out["user"] == nil ? nil : out
    }

    struct Result {
        var status: Int32
        var out: String
        var err: String
        var lastErr: String { Self.friendly(err.split(separator: "\n").last.map(String.init) ?? "종료 코드 \(status)") }

        /// 같은 네트워크 주소(192.168.x 등)에 닿지 못할 때: 대개 macOS 로컬 네트워크 권한이 꺼져 있어서다.
        /// 권한은 앱마다 한 번만 묻고, 거절하면 다시 묻지 못하므로 설정을 열어 주는 수밖에 없다.
        static let localNetworkHint = "서버에 닿지 않아요. 같은 네트워크의 서버라면 Seatwatch 의 로컬 네트워크 권한이 꺼져 있을 수 있어요"

        /// 자주 나는 SSH 오류를 알아듣기 쉽게
        static func friendly(_ e: String) -> String {
            if e.contains("Permission denied") { return "사용자 이름이나 SSH 키가 맞지 않아요 (주소의 @ 앞 사용자 이름을 확인하세요)" }
            if e.contains("Connection refused") { return "서버가 SSH 접속을 받지 않아요 (sshd 가 꺼져 있을 수 있어요)" }
            if e.contains("No route to host") { return localNetworkHint }
            if e.contains("timed out") { return "서버에 닿지 않아요 (주소·방화벽을 확인하세요)" }
            if e.contains("Could not resolve hostname") { return "주소를 찾지 못했어요" }
            if e.contains("Identity file") || e.contains("No such file") { return "SSH 키 파일을 찾지 못했어요" }
            return e
        }
    }

    static func exec(_ tool: String, _ args: [String], stdin: String? = nil) async -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let inPipe = stdin.map { _ in Pipe() }
        if let inPipe { p.standardInput = inPipe }
        return await withCheckedContinuation { c in
            // 종료 알림을 실행 전에 걸어 둔다 (빨리 끝나는 명령의 종료를 놓치지 않게)
            p.terminationHandler = { proc in
                c.resume(
                    returning: Result(
                        status: proc.terminationStatus,
                        out: String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                        err: String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)))
            }
            do { try p.run() } catch {
                p.terminationHandler = nil
                c.resume(returning: Result(status: -1, out: "", err: error.localizedDescription))
                return
            }
            if let inPipe, let stdin {
                inPipe.fileHandleForWriting.write(Data(stdin.utf8))
                try? inPipe.fileHandleForWriting.close()
            }
        }
    }
}

extension String {
    fileprivate var expandingTilde: String { (self as NSString).expandingTildeInPath }
}
