import AppKit
import Foundation
import Observation

struct EngineConfig: Equatable {
    var region = ""
    var ad = ""
    var shape = "VM.Standard.A1.Flex"
    var ocpus = 2.0
    var memory = 12.0
    var name = ""
    var interval = 110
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
    case idle  // 아직 시작 안 함
    case preparing  // 엔진이 설정을 읽는 중
    case running  // 자리 찾는 중
    case paused  // 사용자가 일시정지
    case success  // 서버 확보
    case failed(String)
}

/// Go 엔진(seatwatch-engine)을 자식 프로세스로 돌리고, 엔진이 stdout 으로 내보내는 JSON 이벤트를 상태로 바꾼다.
@MainActor @Observable
final class EngineController {
    static let shared = EngineController()

    var phase: Phase = .idle {
        didSet {
            settleToggle()
            reportStats()
        }
    }

    /// 익명 사용 통계에 지금 상태를 알린다 (바뀐 게 있거나 6시간이 지났을 때만 실제로 보낸다)
    func reportStats() {
        StatsReporter.shared.update(phase: phase, region: config.region, kind: target.kind)
    }

    /// 일시정지·다시 시작을 누른 뒤 실제로 바뀔 때까지 (버튼에 로딩 표시)
    enum ToggleWait: Equatable { case pausing, resuming }
    private(set) var toggleWait: ToggleWait?
    private var toggleTimeout: DispatchWorkItem?

    /// 기다리던 상태에 닿으면 로딩을 끈다. 시작은 엔진이 설정을 읽고 첫 대기에 들어가야(running) 끝난 것으로 본다.
    private func settleToggle() {
        guard let w = toggleWait else { return }
        let done: Bool
        switch (w, phase) {
        case (.pausing, .paused), (.pausing, .idle), (.pausing, .failed), (.pausing, .success),
            (.resuming, .running), (.resuming, .failed), (.resuming, .success):
            done = true
        default:
            done = false
        }
        if done { endToggleWait() }
    }

    private func beginToggleWait(_ w: ToggleWait) {
        toggleWait = w
        toggleTimeout?.cancel()
        // 원격 러너가 응답하지 않아도 버튼이 영영 잠기지 않게 30초 뒤에는 푼다
        let work = DispatchWorkItem { MainActor.assumeIsolated { EngineController.shared.endToggleWait() } }
        toggleTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    private func endToggleWait() {
        toggleWait = nil
        toggleTimeout?.cancel()
        toggleTimeout = nil
    }
    var config = EngineConfig()
    var attempts = 0
    var logs: [LogEntry] = []
    var instance: InstanceInfo?
    var now = Date()
    var firstStart: Date?
    var nextAt: Date?
    var waitSeconds = 60
    var successAttempt = 0
    /// 지금 찾는 대상 (메인 화면 서버 목록의 "찾기"로 바꾼다, 시안 2a)
    private(set) var target = SearchTarget.saved
    /// "다시 찾기"로 넘긴 확보 결과. 원격 이벤트를 처음부터 다시 읽어도 이 서버의 성공 화면은 다시 띄우지 않는다.
    private var ackedSuccessID: String {
        get { UserDefaults.standard.string(forKey: "ackedSuccessID") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "ackedSuccessID") }
    }
    /// 메뉴 막대 구름 아이콘 상태. 12단계 중 단계가 바뀔 때만 값이 바뀌어 아이콘을 다시 그린다.
    private(set) var menuIcon: MenuBarIcon.Kind = .searching(step: 0)
    private var lastRunStep = 0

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
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    EngineController.shared.now = Date()
                    EngineController.shared.refreshIcon()
                    EngineController.shared.reportStats()  // 6시간마다 "아직 찾는 중" 신호 (바뀐 게 없으면 아무것도 안 함)
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        // 잠자기에서 깨어나면 남은 시간을 지금 시각으로 다시 계산한다 (자는 동안 타이머가 멈춰 있었으므로)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                EngineController.shared.now = Date()
                EngineController.shared.refreshIcon()
            }
        }
        config.interval = AppSettings.interval
    }

    // MARK: 파생 값

    var elapsed: TimeInterval {
        // 원격 러너와 끊긴 동안에는 마지막으로 확인한 시각에서 멈춰 보여 준다 (시안 7c)
        let end = (isRemote ? remoteDownSince : nil) ?? now
        return accumulated + (runStart.map { max(0, end.timeIntervalSince($0)) } ?? 0)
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
    /// 원격 러너와 SSH 가 끊긴 시각 (시안 7c). 다시 이벤트가 들어오면 nil.
    private(set) var remoteDownSince: Date?
    /// 다시 연결하면 이벤트 파일을 처음부터 다시 읽으므로, 첫 줄이 들어올 때 수치를 비운다.
    /// (연결이 끊긴 동안에는 마지막 수치를 흐리게 그대로 보여 준다)
    private var resetOnFirstLine = false
    /// 원격 기록에서 마지막으로 본 찾기 표식. 바뀌면 새 찾기라 수치를 새로 센다.
    private var lastConfigToken: String?
    /// 원격 찾기를 보낸 뒤 러너가 답이 없으면 "준비 중"에 묶이지 않게
    private var preparingTimeout: DispatchWorkItem?

    /// 확보한 서버를 "다시 찾기"로 넘긴 뒤: 같은 대상을 다시 켜면 이미 잡은 서버만 확인하고 끝나므로
    /// 빈 자리에서 새로 "찾기"를 누를 때까지 시작하지 않는다.
    static var searchFinished: Bool {
        get { AppSettings.defaults.bool(forKey: "searchFinished") }
        set { AppSettings.defaults.set(newValue, forKey: "searchFinished") }
    }
    /// 시작(다시 시작) 버튼을 누를 수 있는지
    var canResume: Bool { isLive || (!Self.searchFinished && SearchTarget.hasSaved) }

    func start() {
        isRemote = !AppSettings.remoteHost.isEmpty
        if isRemote {
            connectRemote()
            return
        }
        // 사용자가 "찾기"로 고른 대상이 있을 때만 (처음 켰을 때 기본값 ARM 으로 저절로 찾지 않게)
        guard process == nil, phase != .success, !Self.searchFinished, SearchTarget.hasSaved else { return }
        // 계정을 연결하기 전엔 찾기를 시작하지 않는다 (시안 5a). 설정 파일이 없으면 엔진이 헛돌기만 한다.
        guard OracleSetup.isConfigured else { return }
        stopping = false
        lastError = nil
        stderrTail = []
        lineBuffer = Data()
        nextAt = nil
        phase = .preparing
        let start = Date()
        if firstStart == nil { firstStart = start }
        if runStart == nil { runStart = start }  // 설정 적용으로 엔진만 갈아 끼울 때는 시계를 이어서 센다

        guard let engine = Self.enginePath() else {
            fail("엔진(seatwatch-engine)을 찾지 못했어요")
            return
        }

        // Go 엔진: OCI SDK 를 품은 단일 실행 파일.
        // 앱을 SEATWATCH_MOCK=1 로 띄우면 이 환경변수가 그대로 넘어가 엔진이 가짜 클라우드(--mock)로 돈다.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: engine)
        var env = ProcessInfo.processInfo.environment
        // GUI 앱은 PATH 가 짧아서 Homebrew 의 oci 를 못 찾는다
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["SEATWATCH_JSON"] = "1"
        env["SEATWATCH_PARENT_CHECK"] = "1"
        env["SUPPRESS_LABEL_WARNING"] = "True"
        env.merge(AppSettings.engineEnvironment) { _, new in new }
        env.merge(target.environment) { _, new in new }  // ARM / AMD Micro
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
        resetOnFirstLine = true
        lastConfigToken = nil
        if remoteDownSince == nil && attempts == 0 && !Self.searchFinished { phase = .preparing }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = Self.sshArgs() + ["tail -n +1 -F ~/seatwatch/events.jsonl"]
        attach(p)
        // 러너 엔진이 앱과 다른 버전이면 맞춘다 (시안 7a)
        if let r = Runners.active { RunnerUpdater.shared.checkIfNeeded(r) }
    }

    static func sshArgs() -> [String] {
        [
            "-i", AppSettings.remoteKey,
            "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3",
            AppSettings.remoteHost,
        ]
    }

    /// 지금 바로 다시 연결 (시안 7c "다시 연결")
    func reconnectNow() {
        guard isRemote else { return }
        reconnect?.cancel()
        process?.terminate()
        process = nil
        stopping = false
        connectRemote()
    }

    /// 요청을 보내는 러너를 바꾼다 (시안 7a). 한 번에 한 러너만 요청하도록 이전 러너를 먼저 멈추고,
    /// 이전 러너가 잡아 둔 다음 시도 시각까지 기다렸다가 새 러너를 시작한다 (바로 보내면 429).
    func switchRunner(to runner: RemoteRunner?) {
        let newHost = runner?.host ?? ""
        let sameRunner = newHost == AppSettings.remoteHost
        if sameRunner && (process != nil || pendingRestart != nil) { return }
        let resumeAt = max(Date(), nextAt ?? Date())

        // 이전 원격 러너 멈춤. disable 까지 해야 러너 서버가 재부팅돼도 다시 켜지지 않는다
        if isRemote && !sameRunner { remoteRun("sudo systemctl disable --now seatwatch") }
        pendingRestart?.cancel()
        reconnect?.cancel()
        stopping = true
        process?.terminate()
        process = nil
        remoteDownSince = nil

        Runners.setActive(runner)
        if phase != .success && !Self.searchFinished && SearchTarget.hasSaved {
            phase = .running
            nextAt = resumeAt  // 기다리는 동안 "다음 시도" 카운트다운이 보이게
        }
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                let e = EngineController.shared
                e.pendingRestart = nil
                if !AppSettings.remoteHost.isEmpty && !Self.searchFinished && SearchTarget.hasSaved {
                    // 지금 찾는 대상·설정을 새 러너에 맞춘 뒤 켠다 (러너에는 설치할 때의 대상이 남아 있을 수 있어서)
                    e.remoteRun(Self.remoteEnvEdit(e.runnerEnvironment, then: "sudo systemctl enable --now seatwatch"))
                }
                e.start()
            }
        }
        pendingRestart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, resumeAt.timeIntervalSinceNow), execute: work)
        refreshIcon()
    }

    /// 러너에서 명령 하나 실행 (서비스 시작/중지)
    /// 원격 러너의 ~/seatwatch/seatwatch.env 에서 주어진 줄만 바꾸고(없으면 붙이고) then 을 실행하는 셸 명령.
    /// 값은 작은따옴표로 감싸 셸이 해석하지 않게 하고, sed 대신 grep -v 로 지워 주소의 & | \ 같은 문자도 그대로 들어간다.
    /// 러너 설정 파일에 맞춰 둘 값: 찾는 대상 + 공통 설정 중 러너에 의미 있는 것
    var runnerEnvironment: [String: String] {
        var env = Self.runnerSettings
        env.merge(target.environment) { _, new in new }
        return env
    }
    static var runnerSettings: [String: String] {
        let env = AppSettings.engineEnvironment
        return ["DISCORD_WEBHOOK_URL", "INTERVAL", "SEATWATCH_RECORD"].reduce(into: [String: String]()) {
            $0[$1] = env[$1] ?? ""
        }
    }

    nonisolated static func remoteEnvEdit(_ sets: [String: String], then: String) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let keys = sets.keys.sorted()
        let drop = keys.map { "-e \(q("^" + $0 + "="))" }.joined(separator: " ")
        let lines = keys.map { q("\($0)=\(sets[$0] ?? "")") }.joined(separator: " ")
        return "umask 077 && f=~/seatwatch/seatwatch.env && { grep -v \(drop) \"$f\"; printf '%s\\n' \(lines); } > \"$f.new\""
            + " && mv \"$f.new\" \"$f\" && \(then)"
    }

    private func remoteRun(_ command: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = Self.sshArgs() + [command]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    private func attach(_ p: Process) {

        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        out.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // 이미 갈아 끼운 예전 프로세스의 출력은 버린다
                    let e = EngineController.shared
                    if e.process === p { e.consume(data) }
                }
            }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { MainActor.assumeIsolated { EngineController.shared.noteStderr(text) } }
        }
        p.terminationHandler = { proc in
            let status = proc.terminationStatus
            // stdout 에 남은 이벤트가 먼저 처리되도록 한 박자 늦춘다
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated { EngineController.shared.didTerminate(proc, status: status) }
            }
        }

        process = p  // 출력이 오기 전에 "지금 프로세스"로 정해 둔다
        do {
            try p.run()
        } catch {
            process = nil
            fail("엔진을 실행하지 못했어요: \(error.localizedDescription)")
        }
    }

    func pause() {
        guard isLive else { return }
        if isRemote {
            // 서비스가 멈추면 엔진이 "stopped" 이벤트를 남기고, 그게 tail 로 들어와 화면이 바뀐다
            remoteRun("sudo systemctl disable --now seatwatch")  // 재부팅돼도 다시 켜지지 않게
            return
        }
        pendingRestart?.cancel()
        pendingRestart = nil
        stopping = true
        stopClock()
        nextAt = nil
        phase = .paused
        refreshIcon()
        process?.terminate()
    }

    /// 지금 상태로 메뉴 막대 아이콘을 정한다. 같은 단계면 값을 건드리지 않아 다시 그리지 않는다.
    func refreshIcon() {
        let kind: MenuBarIcon.Kind
        if isRemote, remoteDownSince != nil, phase != .success {
            // 원격 러너와 연결이 끊김: 점선 구름 (시안 7c)
            if menuIcon != .disconnected { menuIcon = .disconnected }
            return
        }
        switch phase {
        case .success:
            kind = .secured
        case .running, .preparing:
            // 다음 요청까지 기다린 비율만큼 차오른다. 요청 결과가 와서 새 대기가 시작되면 0 부터.
            var step = 0
            if phase == .running, let nextAt, waitSeconds > 0 {
                let left = nextAt.timeIntervalSince(Date())
                step = MenuBarIcon.step(for: 1 - left / Double(waitSeconds))
            }
            lastRunStep = step
            kind = .searching(step: step)
        case .paused, .idle, .failed:
            kind = .paused(step: lastRunStep)  // 채움 높이는 그대로, 아이콘만 흐리게
        }
        if kind != menuIcon { menuIcon = kind }
    }

    private var pendingRestart: DispatchWorkItem?

    /// 저장한 설정을 앱 재시작 없이 적용한다.
    /// 돌고 있던 엔진을 끄고, 원래 잡혀 있던 다음 시도 시각에 새 설정으로 다시 띄운다.
    /// (바로 띄우면 엔진이 시작하자마자 요청해서 직전 요청과 붙어 429 가 나기 쉽다)
    func applySettings() {
        config.interval = AppSettings.interval
        if isRemote {
            // 원격 러너의 설정 파일에도 웹후크·간격·기록 여부를 반영한다. 돌고 있을 때만 다시 시작(try-restart).
            remoteRun(Self.remoteEnvEdit(Self.runnerSettings, then: "sudo systemctl try-restart seatwatch"))
            return
        }
        guard isLive, process != nil || pendingRestart != nil else { return }
        let resumeAt = max(nextAt ?? Date(), Date().addingTimeInterval(1))
        stopping = true
        process?.terminate()
        phase = .running  // 기다리는 동안에도 "다음 시도" 카운트다운이 보이게
        nextAt = resumeAt
        waitSeconds = max(1, Int(resumeAt.timeIntervalSinceNow.rounded(.up)))
        pendingRestart?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                let c = EngineController.shared
                c.pendingRestart = nil
                c.start()
            }
        }
        pendingRestart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + resumeAt.timeIntervalSinceNow, execute: work)
    }

    func toggle() {
        guard toggleWait == nil else { return }  // 앞서 누른 게 아직 반영 중
        if isLive {
            beginToggleWait(.pausing)
            pause()
            settleToggle()  // 로컬은 바로 멈춘다
            return
        }
        guard canResume else { return }
        beginToggleWait(.resuming)
        if isRemote {
            if process == nil { connectRemote() }
            remoteRun("sudo systemctl enable --now seatwatch")
            return
        }
        start()
    }

    /// 서버 목록의 빈 자리에서 "찾기" (시안 2a). 한 번에 한 자리만 찾으므로, 찾는 중이 아닐 때만 부른다.
    /// 로컬은 엔진을 새 대상으로 띄우고, 원격은 러너의 seatwatch.env 를 고쳐 서비스를 다시 시작한다.
    func search(_ t: SearchTarget) {
        guard !isLive, pendingRestart == nil else { return }
        let t = t.withNewToken()  // 이번 찾기의 고유 표식 (엔진이 서버 태그로 붙여 중복을 막는다)
        target = t
        t.save()
        Self.searchFinished = false
        resetRun()
        if isRemote {
            phase = .preparing
            // 엔진은 시작할 때 직전 시도 시각을 보고 간격을 지켜 준다
            remoteRun(
                Self.remoteEnvEdit(
                    runnerEnvironment, then: "sudo systemctl enable seatwatch && sudo systemctl restart seatwatch"))
            if process == nil { connectRemote() }
            // 1분 안에 러너가 새 찾기를 시작했다는 기록이 없으면 멈춤으로 보여 준다 (준비 중에 묶이지 않게)
            preparingTimeout?.cancel()
            let work = DispatchWorkItem {
                MainActor.assumeIsolated {
                    let e = EngineController.shared
                    if e.phase == .preparing { e.fail("러너가 찾기를 시작하지 않았어요. 러너 연결을 확인해 주세요") }
                }
            }
            preparingTimeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
        } else {
            phase = .idle
            start()
        }
        refreshIcon()
    }

    /// 성공 화면(3a)의 "다시 찾기": 확보한 서버는 목록의 "확보함"으로 넘기고 메인 화면으로 돌아간다.
    func acknowledgeSuccess() {
        if let id = instance?.id { ackedSuccessID = id }
        Self.searchFinished = true
        resetRun()
        phase = .idle
        refreshIcon()
        Fleet.shared.refresh()
    }

    /// 한 번의 찾기(실행) 수치를 비운다
    private func resetRun() {
        attempts = 0
        logs = []
        instance = nil
        nextAt = nil
        firstStart = nil
        runStart = nil
        accumulated = 0
        successAttempt = 0
    }

    /// 앱 종료: 로컬 엔진은 같이 끄고, 원격 러너는 그대로 둔다 (SSH 연결만 끊는다).
    func shutdown() {
        stopping = true
        reconnect?.cancel()
        pendingRestart?.cancel()
        process?.terminate()
        process = nil
    }

    // MARK: 엔진 이벤트

    private func consume(_ data: Data) {
        if isRemote {
            remoteDownSince = nil
            if resetOnFirstLine {
                resetOnFirstLine = false
                attempts = 0
                logs = []
                instance = nil
                nextAt = nil
                firstStart = nil
                runStart = nil
                accumulated = 0
                successAttempt = 0
                phase = .preparing
            }
        }
        lineBuffer.append(data)
        while let nl = lineBuffer.firstIndex(of: 0x0A) {
            let line = lineBuffer[lineBuffer.startIndex..<nl]
            lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                let type = obj["type"] as? String
            else { continue }
            handle(type: type, obj)
        }
    }

    private func handle(type: String, _ e: [String: Any]) {
        defer { refreshIcon() }  // 요청 결과(wait 이벤트)가 오면 채움을 0 으로 되돌린다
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
                // 확보(또는 "다시 찾기") 뒤나 표식이 바뀐 config 는 새 찾기의 시작: 수치를 새로 센다
                let token = e["token"] as? String ?? ""
                let newSearch = lastConfigToken != nil && lastConfigToken != token
                lastConfigToken = token
                if phase == .success || phase == .idle || newSearch { resetRun() }
                preparingTimeout?.cancel()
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
            // 러너 엔진을 새 버전으로 갈아 끼우는 동안의 멈춤은 사용자가 멈춘 게 아니다 (시안 7a)
            if isRemote, phase != .success, ts > RunnerUpdater.shared.quietUntil || Date() > RunnerUpdater.shared.quietUntil {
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
            stopClock(at: isRemote ? ts : Date())
            nextAt = nil
            if !info.id.isEmpty && info.id == ackedSuccessID {
                // 이미 "다시 찾기"로 넘긴 서버: 성공 화면 대신 목록으로
                resetRun()
                phase = .idle
            } else {
                instance = info
                successAttempt = attempts
                phase = .success
            }
            Fleet.shared.refresh()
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

    private func didTerminate(_ proc: Process, status: Int32) {
        // 이미 다른 프로세스로 갈아 끼웠으면(러너 전환·다시 연결) 예전 프로세스의 종료는 무시한다
        guard proc === process else { return }
        process = nil
        if isRemote {
            if stopping { return }
            // SSH 가 끊겼다 (시안 7c): 마지막 수치는 흐리게 남기고, 15초마다 다시 연결해 본다.
            // 러너는 서버에서 계속 돌고 있을 수 있어서 "멈춤"으로 바꾸지 않는다.
            if remoteDownSince == nil { remoteDownSince = Date() }
            refreshIcon()
            let work = DispatchWorkItem { MainActor.assumeIsolated { EngineController.shared.connectRemote() } }
            reconnect = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
            return
        }
        if phase == .success || stopping { return }
        // 이미 "다시 찾기"로 넘긴 서버만 확인하고 정상 종료: 멈춤이 아니다
        if status == 0 && phase == .idle { return }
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

    /// 스냅샷용: 저장하지 않고 찾는 대상만 바꾼다
    func previewTarget(_ t: SearchTarget) { target = t }

    func loadPreview(_ kind: String) {
        shutdown()
        config = EngineConfig(
            region: "ap-singapore-2", ad: "iZiP:AP-SINGAPORE-2-AD-1", shape: "VM.Standard.A1.Flex",
            ocpus: 2, memory: 12, name: "a1-free", interval: 110)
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
        isRemote = false
        remoteDownSince = nil
        switch kind {
        case "success":
            logs.insert(LogEntry(time: base, code: "200", msg: "인스턴스 생성 중"), at: 0)
            instance = InstanceInfo(
                id: "ocid1.instance.preview", name: "a1-free", ip: "203.0.113.24", user: "ubuntu",
                keyPath: NSHomeDirectory() + "/.ssh/oci_ed25519", region: "ap-singapore-2",
                createdAt: base.addingTimeInterval(-60))
            successAttempt = 383
            phase = .success
        case "failed":
            phase = .failed("인증 실패. API 키 설정(~/.oci/config [seatwatch])과 콘솔에 등록한 공개키를 확인하세요")
        case "remote":  // 데모용: 원격 러너에서 찾는 중
            isRemote = true
            phase = .running
            nextAt = base.addingTimeInterval(23)
        case "disconnected":
            isRemote = true
            remoteDownSince = base.addingTimeInterval(-180)
            phase = .running
        case "preparing":
            logs = []
            attempts = 0
            accumulated = 3
            firstStart = base.addingTimeInterval(-3)
            phase = .preparing
        case "idle":
            logs = []
            attempts = 0
            accumulated = 0
            firstStart = nil
            phase = .idle
        default:
            phase = .running
            nextAt = base.addingTimeInterval(23)
        }
    }

    // MARK: 도우미

    /// 개발 중에는 SEATWATCH_ENGINE 으로 다른 엔진 실행 파일(예: engine/ 에서 막 빌드한 것)을 지정할 수 있다.
    static func enginePath() -> String? {
        let fm = FileManager.default
        if let custom = ProcessInfo.processInfo.environment["SEATWATCH_ENGINE"], fm.fileExists(atPath: custom) {
            return custom
        }
        // 번들 안의 Go 엔진 (build.sh 가 넣는다)
        if let bundled = Bundle.main.path(forResource: "seatwatch-engine", ofType: nil), fm.isExecutableFile(atPath: bundled) {
            return bundled
        }
        return nil
    }

    private static func parseISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
