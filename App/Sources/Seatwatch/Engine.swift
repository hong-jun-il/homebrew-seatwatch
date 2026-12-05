import AppKit
import Foundation
import Observation

struct EngineConfig: Equatable {
    var region = ""
    var ad = ""
    var shape = "VM.Standard.A1.Flex"
    var ocpus = 4.0
    var memory = 24.0
    var name = ""
    var interval = 60
}

struct LogEntry: Identifiable, Equatable {
    let id = UUID()
    let time: Date
    let code: String
    let msg: String
}

struct InstanceInfo: Equatable {
    var id = ""
    var name = ""
    var ip = ""
    var user = "ubuntu"
    var keyPath = ""
    var region = ""
    var createdAt: Date?

    var sshCommand: String {
        let key = keyPath.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        let target = "\(user)@\(ip.isEmpty ? "<IP>" : ip)"
        return key.isEmpty ? "ssh \(target)" : "ssh -i \(key) \(target)"
    }

    var consoleURL: URL? {
        URL(string: "https://cloud.oracle.com/compute/instances/\(id)?region=\(region)")
    }
}

enum Phase: Equatable {
    case idle        // 아직 시작 안 함
    case preparing   // 엔진이 설정을 읽는 중
    case running     // 자리 찾는 중
    case paused      // 사용자가 일시정지
    case success     // 서버 확보
    case failed(String)
}

/// seatwatch-engine.sh 를 자식 프로세스로 돌리고, 엔진이 stdout 으로 내보내는 JSON 이벤트를 상태로 바꾼다.
@MainActor @Observable
final class EngineController {
    static let shared = EngineController()

    var phase: Phase = .idle
    var config = EngineConfig()
    var attempts = 0
    var logs: [LogEntry] = []
    var instance: InstanceInfo?
    var now = Date()
    var firstStart: Date?
    var nextAt: Date?
    var waitSeconds = 60
    var successAttempt = 0

    private var runStart: Date?
    private var accumulated: TimeInterval = 0
    private var process: Process?
    private var stopping = false
    private var lineBuffer = Data()
    private var lastError: String?
    private var stderrTail: [String] = []
    private var ticker: Timer?

    private init() {
        let t = Timer(timeInterval: 1, repeats: true) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { EngineController.shared.now = Date() } }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        config.interval = AppSettings.interval
    }

    // MARK: 파생 값

    var elapsed: TimeInterval {
        accumulated + (runStart.map { now.timeIntervalSince($0) } ?? 0)
    }

    var isLive: Bool { phase == .running || phase == .preparing }

    var secondsToNext: Int? {
        guard phase == .running, let nextAt else { return nil }
        return max(0, Int(ceil(nextAt.timeIntervalSince(now))))
    }

    var nextProgress: Double {
        guard let left = secondsToNext, waitSeconds > 0 else { return 0 }
        return min(1, max(0, 1 - Double(left) / Double(waitSeconds)))
    }

    // MARK: 제어

    /// 원격 러너 모드: 엔진은 클라우드의 systemd 서비스로 돌고, 앱은 SSH 로 이벤트 파일을 따라 읽는다.
    private(set) var isRemote = false
    private var reconnect: DispatchWorkItem?

    func start() {
        isRemote = !AppSettings.remoteHost.isEmpty
        if isRemote { connectRemote(); return }
        guard process == nil, phase != .success else { return }
        stopping = false
        lastError = nil
        stderrTail = []
        lineBuffer = Data()
        nextAt = nil
        phase = .preparing
        let start = Date()
        if firstStart == nil { firstStart = start }
        runStart = start

        guard let script = Self.enginePath() else {
            fail("엔진 스크립트(seatwatch-engine.sh)를 찾지 못했어요")
            return
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script]
        var env = ProcessInfo.processInfo.environment
        // GUI 앱은 PATH 가 짧아서 Homebrew 의 oci 를 못 찾는다
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["SEATWATCH_JSON"] = "1"
        env["SEATWATCH_PARENT_CHECK"] = "1"
        env["SUPPRESS_LABEL_WARNING"] = "True"
        env.merge(AppSettings.engineEnvironment) { _, new in new }
        p.environment = env
        attach(p)
    }

    /// 러너의 events.jsonl 을 처음부터 다시 읽어 상태를 재구성하고, 이후 이벤트를 계속 따라간다.
    private func connectRemote() {
        guard process == nil else { return }
        reconnect?.cancel()
        stopping = false
        lastError = nil
        stderrTail = []
        lineBuffer = Data()
        attempts = 0
        logs = []
        instance = nil
        nextAt = nil
        firstStart = nil
        runStart = nil
        accumulated = 0
        successAttempt = 0
        phase = .preparing

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = Self.sshArgs() + ["tail -n +1 -F ~/seatwatch/events.jsonl"]
        attach(p)
    }

    static func sshArgs() -> [String] {
        ["-i", AppSettings.remoteKey,
         "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new",
         "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3",
         AppSettings.remoteHost]
    }

    /// 러너에서 명령 하나 실행 (서비스 시작/중지)
    private func remoteRun(_ command: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = Self.sshArgs() + [command]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    private func attach(_ p: Process) {

        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        out.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { EngineController.shared.consume(data) } }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { MainActor.assumeIsolated { EngineController.shared.noteStderr(text) } }
        }
        p.terminationHandler = { proc in
            let status = proc.terminationStatus
            // stdout 에 남은 이벤트가 먼저 처리되도록 한 박자 늦춘다
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated { EngineController.shared.didTerminate(status: status) }
            }
        }

        do {
            try p.run()
            process = p
        } catch {
            fail("엔진을 실행하지 못했어요: \(error.localizedDescription)")
        }
    }

    func pause() {
        guard isLive else { return }
        if isRemote {
            // 서비스가 멈추면 엔진이 "stopped" 이벤트를 남기고, 그게 tail 로 들어와 화면이 바뀐다
            remoteRun("sudo systemctl stop seatwatch")
            return
        }
        stopping = true
        stopClock()
        nextAt = nil
        phase = .paused
        process?.terminate()
    }

    func toggle() {
        if isLive { pause(); return }
        if isRemote {
            if process == nil { connectRemote() }
            remoteRun("sudo systemctl start seatwatch")
            return
        }
        start()
    }

    /// 앱 종료: 로컬 엔진은 같이 끄고, 원격 러너는 그대로 둔다 (SSH 연결만 끊는다).
    func shutdown() {
        stopping = true
        reconnect?.cancel()
        process?.terminate()
        process = nil
    }

    // MARK: 엔진 이벤트

    private func consume(_ data: Data) {
        lineBuffer.append(data)
        while let nl = lineBuffer.firstIndex(of: 0x0A) {
            let line = lineBuffer[lineBuffer.startIndex..<nl]
            lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            handle(type: type, obj)
        }
    }

    private func handle(type: String, _ e: [String: Any]) {
        let ts = (e["ts"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
        switch type {
        case "config":
            config.region = e["region"] as? String ?? ""
            config.ad = e["ad"] as? String ?? ""
            config.shape = e["shape"] as? String ?? config.shape
            config.ocpus = e["ocpus"] as? Double ?? config.ocpus
            config.memory = e["memory"] as? Double ?? config.memory
            config.name = e["name"] as? String ?? ""
            config.interval = e["interval"] as? Int ?? config.interval
            if isRemote {
                // 원격은 이벤트 시각으로 시계를 맞춘다 (다시 연결해서 처음부터 읽어도 같은 결과)
                if firstStart == nil { firstStart = ts }
                if runStart == nil { runStart = ts }
                if phase != .success { phase = .running }
            } else if phase == .preparing {
                phase = .running
            }
        case "attempt":
            attempts += 1
            appendLog(LogEntry(time: ts, code: e["code"] as? String ?? "?", msg: e["msg"] as? String ?? ""))
        case "wait":
            let s = e["seconds"] as? Int ?? config.interval
            waitSeconds = max(1, s)
            nextAt = (isRemote ? ts : Date()).addingTimeInterval(TimeInterval(s))
        case "stopped":
            if isRemote, phase != .success {
                stopClock(at: ts)
                nextAt = nil
                phase = .paused
            }
        case "launched":
            attempts += 1
            appendLog(LogEntry(time: ts, code: "200", msg: "인스턴스 생성 중"))
            nextAt = nil
        case "success":
            var info = InstanceInfo()
            info.id = e["id"] as? String ?? ""
            info.name = e["name"] as? String ?? config.name
            info.ip = e["ip"] as? String ?? ""
            info.user = e["user"] as? String ?? "ubuntu"
            info.keyPath = e["key"] as? String ?? ""
            info.region = e["region"] as? String ?? config.region
            if let c = e["created"] as? String { info.createdAt = Self.parseISO(c) }
            // 원격 엔진이 알려 주는 키 경로는 러너 안의 경로라, 맥의 키로 바꿔 보여 준다
            if isRemote { info.keyPath = AppSettings.remoteKey }
            instance = info
            successAttempt = attempts
            stopClock(at: isRemote ? ts : Date())
            nextAt = nil
            phase = .success
        case "error":
            lastError = e["msg"] as? String
            if isRemote, phase != .success, let msg = lastError {
                stopClock(at: ts)
                nextAt = nil
                phase = .failed(msg + " (러너가 5분 뒤 다시 시도해요)")
            }
        default:
            break
        }
    }

    private func noteStderr(_ text: String) {
        stderrTail.append(contentsOf: text.split(separator: "\n").map(String.init))
        if stderrTail.count > 20 { stderrTail.removeFirst(stderrTail.count - 20) }
    }

    private func didTerminate(status: Int32) {
        process = nil
        if isRemote {
            if stopping { return }
            // SSH 가 끊겼다: 잠시 뒤 다시 연결 (맥이 잠들었다 깨는 경우 등)
            let reason = stderrTail.last ?? "연결이 끊겼어요"
            phase = .failed("러너에 연결하지 못했어요: \(reason). 15초 뒤 다시 연결해요")
            let work = DispatchWorkItem { MainActor.assumeIsolated { EngineController.shared.connectRemote() } }
            reconnect = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
            return
        }
        if phase == .success || stopping { return }
        stopClock()
        nextAt = nil
        let fallback = stderrTail.last.map { $0.replacingOccurrences(of: #"^\S+ \S+ "#, with: "", options: .regularExpression) }
        fail(lastError ?? fallback ?? "엔진이 멈췄어요 (종료 코드 \(status))")
    }

    private func fail(_ message: String) {
        stopClock()
        phase = .failed(message)
    }

    private func stopClock(at end: Date = Date()) {
        if let runStart { accumulated += max(0, end.timeIntervalSince(runStart)) }
        runStart = nil
    }

    private func appendLog(_ entry: LogEntry) {
        logs.insert(entry, at: 0)
        if logs.count > 50 { logs.removeLast(logs.count - 50) }
    }

    // MARK: 미리보기 (스냅샷 확인용 가짜 상태)

    func loadPreview(_ kind: String) {
        shutdown()
        config = EngineConfig(region: "ap-singapore-2", ad: "iZiP:AP-SINGAPORE-2-AD-1", shape: "VM.Standard.A1.Flex",
                              ocpus: 4, memory: 24, name: "a1-free", interval: 60)
        let base = Date()
        now = base
        accumulated = TimeInterval(6 * 3600 + 19 * 60 + 42)
        runStart = nil
        firstStart = base.addingTimeInterval(-accumulated)
        attempts = 319
        waitSeconds = 60
        func ago(_ m: Double) -> Date { base.addingTimeInterval(-m * 60) }
        logs = [
            LogEntry(time: ago(1), code: "500", msg: "Out of host capacity"),
            LogEntry(time: ago(2), code: "500", msg: "Out of host capacity"),
            LogEntry(time: ago(3), code: "429", msg: "요청 과다 · 120초 쉬어감"),
            LogEntry(time: ago(4), code: "500", msg: "Out of host capacity"),
        ]
        instance = nil
        nextAt = nil
        switch kind {
        case "success":
            logs.insert(LogEntry(time: base, code: "200", msg: "인스턴스 생성 중"), at: 0)
            instance = InstanceInfo(id: "ocid1.instance.preview", name: "a1-free", ip: "158.180.71.24", user: "ubuntu",
                                    keyPath: NSHomeDirectory() + "/.ssh/oci_ed25519", region: "ap-singapore-2",
                                    createdAt: base.addingTimeInterval(-60))
            successAttempt = 383
            phase = .success
        case "failed":
            phase = .failed("인증 실패. API 키 설정(~/.oci/config [seatwatch])과 콘솔에 등록한 공개키를 확인하세요")
        case "preparing":
            logs = []
            attempts = 0
            accumulated = 3
            firstStart = base.addingTimeInterval(-3)
            phase = .preparing
        default:
            phase = .running
            nextAt = base.addingTimeInterval(23)
        }
    }

    // MARK: 도우미

    /// 개발 중에는 SEATWATCH_ENGINE 으로 다른 엔진(예: mock)을 지정할 수 있다.
    static func enginePath() -> String? {
        let fm = FileManager.default
        if let custom = ProcessInfo.processInfo.environment["SEATWATCH_ENGINE"], fm.fileExists(atPath: custom) {
            return custom
        }
        if let bundled = Bundle.main.path(forResource: "seatwatch-engine", ofType: "sh") { return bundled }
        let dev = NSHomeDirectory() + "/project/seatwatch/engine/seatwatch-engine.sh"
        return fm.fileExists(atPath: dev) ? dev : nil
    }

    private static func parseISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
