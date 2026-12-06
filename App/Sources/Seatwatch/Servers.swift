import Foundation
import Observation

/// 계정에 있는 서버 하나 (엔진 --servers 결과)
struct CloudServer: Identifiable, Equatable, Decodable {
    let id: String
    let name: String
    let shape: String
    let ocpus: Double
    let memory: Double
    let state: String
    var ip: String?
    var created: String?

    var isARM: Bool { shape.hasPrefix("VM.Standard.A1") }
    var isMicro: Bool { shape == SearchTarget.microShape }
    var running: Bool { state == "RUNNING" }

    /// "ARM · 2코어 · 12GB"
    var specLine: String {
        if isMicro { return "AMD Micro · 1/8코어 · 1GB" }
        let kind = isARM ? "ARM" : shape.replacingOccurrences(of: "VM.Standard.", with: "")
        return "\(kind) · \(Fmt.num(ocpus))코어 · \(Fmt.num(memory))GB"
    }

    @MainActor var sshCommand: String {
        let key = Runners.detectKey().replacingOccurrences(of: NSHomeDirectory(), with: "~")
        return "ssh -i \(key) ubuntu@\(ip ?? "<IP>")"
    }

    func consoleURL(region: String) -> URL? {
        URL(string: "https://cloud.oracle.com/compute/instances/\(id)?region=\(region)")
    }
}

/// 최근 7일 회수 기준 지표 (엔진 --metrics 결과). 값은 % 이고, 지표가 없으면 nil.
struct ServerMetrics: Equatable, Decodable {
    struct Day: Equatable, Decodable {
        let day: String
        let cpu: Double?
        let net: Double?
        let mem: Double?
    }
    let id: String
    let shape: String
    let cpu: Double?
    let net: Double?
    let mem: Double?
    let days: [Day]
    let hours: Int
    var fetchedAt = Date()

    enum CodingKeys: String, CodingKey { case id, shape, cpu, net, mem, days, hours }

    var isARM: Bool { shape.hasPrefix("VM.Standard.A1") }
}

/// 무엇을 어떤 사양으로 찾을지 (메인 화면 서버 목록에서 빈 자리의 "찾기"를 펼쳐 고른다, 시안 4a·4b)
struct SearchTarget: Codable, Equatable {
    enum Kind: String, Codable { case arm, micro }
    var kind: Kind
    var name: String
    var ocpus: Int = 2
    var memory: Int = 12
    /// AppSettings.osChoices 의 label (예: "Ubuntu 24.04")
    var os: String = "Ubuntu 24.04"
    /// 찾기마다 새로 만드는 고유 표식. 엔진이 서버에 태그로 붙이고, 이미 잡았는지를 이름 대신 이걸로 판단한다.
    /// (이름은 사용자가 마음대로 짓고 오라클 콘솔에서 바꿀 수도 있어서)
    var token: String?

    static let armShape = "VM.Standard.A1.Flex"
    static let microShape = "VM.Standard.E2.1.Micro"
    /// Always Free ARM 합계 한도
    static let armFreeOCPUs = 2, armFreeMemory = 12
    /// Always Free AMD Micro 대수
    static let microFreeCount = 2

    init(kind: Kind, name: String, ocpus: Int = 2, memory: Int = 12, os: String = "Ubuntu 24.04") {
        self.kind = kind
        self.name = name
        self.ocpus = ocpus
        self.memory = memory
        self.os = os
    }

    // 예전에 저장한 값({kind, name} 만 있음)도 읽히게 빠진 칸은 기본값으로
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        ocpus = try c.decodeIfPresent(Int.self, forKey: .ocpus) ?? (kind == .arm ? AppSettings.legacyOCPUs : 1)
        memory = try c.decodeIfPresent(Int.self, forKey: .memory) ?? (kind == .arm ? AppSettings.legacyMemory : 1)
        os = try c.decodeIfPresent(String.self, forKey: .os) ?? AppSettings.legacyOS
        token = try c.decodeIfPresent(String.self, forKey: .token)
    }

    /// 새 찾기: 고유 표식을 새로 붙인 사본
    func withNewToken() -> SearchTarget {
        var t = self
        t.token = UUID().uuidString.lowercased()
        return t
    }

    /// 기본 ARM 대상 (예전 설정 화면에 저장해 둔 값이 있으면 그것을 기본값으로)
    static var arm: SearchTarget {
        SearchTarget(
            kind: .arm, name: AppSettings.serverName, ocpus: AppSettings.legacyOCPUs,
            memory: AppSettings.legacyMemory, os: AppSettings.legacyOS)
    }

    var shape: String { kind == .arm ? Self.armShape : Self.microShape }

    /// "2코어 · 12GB" / "1/8코어 · 1GB"
    var specLine: String { kind == .arm ? "\(ocpus)코어 · \(memory)GB" : "1/8코어 · 1GB" }

    /// 엔진에 넘길 환경변수 (설정 화면의 값 위에 덮어쓴다)
    var environment: [String: String] {
        let o = AppSettings.osChoices.first { $0.label == os } ?? AppSettings.osChoices[0]
        // SEARCH_TOKEN 은 비어 있어도 넣는다: 원격 러너의 설정 파일에 예전 표식이 남지 않게 (비면 엔진은 이름으로 찾는다)
        var env = [
            "SHAPE": shape, "DISPLAY_NAME": name, "OS_NAME": o.name, "OS_VERSION": o.version, "SEARCH_TOKEN": token ?? "",
        ]
        // Micro 는 Flex 가 아니라 엔진이 무시하지만 기록이 덜 헷갈리게
        env["OCPUS"] = kind == .arm ? String(ocpus) : "1"
        env["MEMORY_GB"] = kind == .arm ? String(memory) : "1"
        return env
    }

    private static let key = "searchTarget"
    static var saved: SearchTarget {
        guard let d = UserDefaults.standard.data(forKey: key),
            let t = try? JSONDecoder().decode(SearchTarget.self, from: d)
        else { return .arm }
        return t
    }
    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    /// 사용자가 서버 목록에서 "찾기"를 눌러 고른 대상이 있는지. 없으면 기본값(ARM)으로 저절로 찾지 않는다.
    static var hasSaved: Bool { UserDefaults.standard.data(forKey: key) != nil }
}

/// 회수 위험 판정 (시안 8a)
struct Verdict: Equatable {
    enum Tone { case ok, risk, note }
    let tone: Tone
    let label: String
    let title: String
    let body: String

    static func of(_ m: ServerMetrics?, payg: Bool) -> Verdict {
        guard let m, m.hours > 0, m.cpu != nil || m.mem != nil || m.net != nil else {
            return Verdict(
                tone: .note, label: "확인 중", title: "아직 모인 지표가 없어요",
                body: "서버가 켜지고 한 시간쯤 지나면 오라클 모니터링에 지표가 쌓여요.")
        }
        // 오라클 기준: 셋 다 20% 미만이면 회수 대상. 메모리는 A1 만 본다.
        var high: [(String, Double)] = []
        if let v = m.cpu, v >= 20 { high.append(("CPU", v)) }
        if let v = m.net, v >= 20 { high.append(("네트워크", v)) }
        if m.isARM, let v = m.mem, v >= 20 { high.append(("메모리", v)) }

        if !high.isEmpty {
            let names = ["CPU", "네트워크"] + (m.isARM ? ["메모리"] : [])
            let low = names.filter { n in !high.contains { $0.0 == n } }
            let top = high.max { $0.1 < $1.1 }!
            let body: String
            if low.isEmpty {
                body = "세 가지 모두 20%를 넘어서 회수 대상이 아니에요."
            } else if high.count == 1 {
                body = "\(low.joined(separator: "와 "))는 낮지만 \(top.0)가 \(Fmt.pct(top.1))라서 회수 대상이 아니에요."
            } else {
                body = "\(high.map(\.0).joined(separator: "와 "))가 20%를 넘어서 회수 대상이 아니에요."
            }
            return Verdict(tone: .ok, label: "안전", title: "\(top.0) 덕분에 안전해요", body: body)
        }
        if payg {
            return Verdict(
                tone: .note, label: "참고", title: "사용률은 낮지만 종량제 계정이에요",
                body: "종량제 계정은 유휴 회수 대상이 아니에요.")
        }
        let left = 7 - lowStreak(m)
        let body =
            left > 0
            ? "이대로 \(left)일 더 가면 7일 기준을 채워요. 서버에서 실제로 무언가를 돌려주세요."
            : "7일 기준을 채웠어요. 언제든 회수될 수 있으니 서버에서 실제로 무언가를 돌려주세요."
        return Verdict(tone: .risk, label: "회수 위험", title: m.isARM ? "세 가지 모두 20% 미만이에요" : "CPU와 네트워크 모두 20% 미만이에요", body: body)
    }

    /// 오늘부터 거꾸로 세어, 지표가 있고 모두 20% 미만인 날이 며칠 이어졌는지
    static func lowStreak(_ m: ServerMetrics) -> Int {
        var n = 0
        for d in m.days.reversed() {
            guard d.cpu != nil else { break }
            let hi = (d.cpu ?? 0) >= 20 || (d.net ?? 0) >= 20 || (m.isARM && (d.mem ?? 0) >= 20)
            if hi { break }
            n += 1
        }
        return n
    }
}

/// 계정의 서버 목록·플랜·회수 지표. 엔진(--servers, --metrics)을 잠깐 띄워 읽는다.
@MainActor @Observable
final class Fleet {
    static let shared = Fleet()

    private(set) var servers: [CloudServer] = []
    private(set) var region = ""
    private(set) var plan = ""  // FREE_TIER, PAYG
    private(set) var loaded = false
    private(set) var loading = false
    private(set) var error: String?
    private(set) var metrics: [String: ServerMetrics] = [:]
    private(set) var metricsError: [String: String] = [:]
    private var lastLoad: Date?

    var isPAYG: Bool { plan == "PAYG" }

    /// 팝오버를 열 때마다 부른다. 1분 안에 읽었으면 건너뛴다.
    func refreshIfStale() {
        if let lastLoad, Date().timeIntervalSince(lastLoad) < 60 { return }
        refresh()
    }

    func refresh() {
        guard !loading, !previewing else { return }
        Task { await load() }
    }

    /// 서버 목록·플랜을 읽는다. 성공하면 true (계정 연결 확인 화면 5c 도 이걸 쓴다).
    @discardableResult
    func load() async -> Bool {
        guard !loading, !previewing else { return error == nil && loaded }
        loading = true
        lastLoad = Date()
        defer { loading = false }
        do {
            let data = try await Self.runEngine(["--servers"])
            struct Out: Decodable {
                let region: String
                let plan: String?
                let servers: [CloudServer]
            }
            let out = try JSONDecoder().decode(Out.self, from: data)
            servers = out.servers
            region = out.region
            // 제한 사용자 키로는 플랜을 못 읽으니, 연결할 때 기억해 둔 값으로
            plan = out.plan ?? AppSettings.accountPlan
            error = nil
            loaded = true
            Task { for s in servers where s.running { await loadMetrics(s.id) } }
            return true
        } catch {
            self.error = (error as? EngineQueryError)?.message ?? error.localizedDescription
            return false
        }
    }

    /// 지표를 읽는 중인 서버
    private(set) var metricsLoading: Set<String> = []
    /// 서버별 마지막 지표 요청 시각 (새로고침을 연달아 눌러도 30초에 한 번만 보낸다)
    private var metricsRequested: [String: Date] = [:]
    static let refreshCooldown: TimeInterval = 30

    /// 지금 새로고침을 누를 수 있는지 (읽는 중이 아니고, 마지막 요청에서 30초가 지났는지)
    func canRefreshMetrics(_ id: String, now: Date = Date()) -> Bool {
        guard !metricsLoading.contains(id) else { return false }
        guard let last = metricsRequested[id] else { return true }
        return now.timeIntervalSince(last) >= Self.refreshCooldown
    }

    /// 회수 지표. 평소엔 5분 동안 다시 읽지 않고, force(8a 새로고침)여도 30초 간격은 지킨다.
    /// 실패하면 마지막으로 읽은 값은 그대로 두고 오류만 남긴다.
    func loadMetrics(_ id: String, force: Bool = false) async {
        guard !previewing, canRefreshMetrics(id) else { return }
        if !force, let m = metrics[id], Date().timeIntervalSince(m.fetchedAt) < 300 { return }
        metricsLoading.insert(id)
        metricsRequested[id] = Date()
        defer { metricsLoading.remove(id) }
        do {
            let data = try await Self.runEngine(["--metrics", id])
            metrics[id] = try JSONDecoder().decode(ServerMetrics.self, from: data)
            metricsError[id] = nil
        } catch {
            let msg = (error as? EngineQueryError)?.message ?? error.localizedDescription
            metricsError[id] = Self.isThrottled(msg) ? "요청이 많아요. 잠시 후 다시 시도해 주세요" : msg
        }
    }

    /// 오라클이 요청을 너무 많이 받았다고 거절했는지 (429)
    static func isThrottled(_ msg: String) -> Bool {
        msg.contains("429") || msg.localizedCaseInsensitiveContains("TooManyRequests")
    }

    // MARK: 메인 화면 목록 (시안 2a)

    struct Slot: Identifiable, Equatable {
        enum State: Equatable {
            case caught(CloudServer)
            case searching, idle
        }
        let id: String
        let kind: SearchTarget.Kind
        let state: State
        /// 빈 자리를 찾을 때 붙일 서버 이름 (이미 있는 이름과 겹치지 않게)
        let targetName: String
        /// 이 빈 자리에 남은 무료 한도. ARM 은 코어·메모리, Micro 는 남은 대수(capOCPUs)
        var capOCPUs = 0
        var capMemory = 0
    }

    /// Always Free 자리 (시안 2a·4c).
    /// ARM: 잡은 서버마다 한 줄, 남은 한도(합계 2코어·12GB에서 쓴 만큼 뺀 것)가 있으면 빈 자리 한 줄.
    /// AMD Micro: 2대까지. 엔진이 찾고 있는 칸은 "찾는 중".
    func slots(searching target: SearchTarget?) -> [Slot] {
        Self.slots(for: servers, searching: target)
    }

    /// 서버 목록만으로 자리를 계산한다 (테스트하기 쉽게 상태와 분리)
    static func slots(for servers: [CloudServer], searching target: SearchTarget?) -> [Slot] {
        var out: [Slot] = []
        let arms = servers.filter(\.isARM)
        let micros = servers.filter(\.isMicro)
        let names = Set(servers.map(\.name))

        for s in arms { out.append(Slot(id: s.id, kind: .arm, state: .caught(s), targetName: s.name)) }
        let leftO = SearchTarget.armFreeOCPUs - Int(arms.reduce(0) { $0 + $1.ocpus }.rounded(.up))
        let leftM = SearchTarget.armFreeMemory - Int(arms.reduce(0) { $0 + $1.memory }.rounded(.up))
        if target?.kind == .arm || (leftO >= 1 && leftM >= 1) {
            out.append(
                Slot(
                    id: "arm-free", kind: .arm, state: target?.kind == .arm ? .searching : .idle,
                    targetName: Self.uniqueName(AppSettings.serverName, taken: names),
                    capOCPUs: max(0, leftO), capMemory: max(0, leftM)))
        }

        for s in micros.prefix(SearchTarget.microFreeCount) {
            out.append(Slot(id: s.id, kind: .micro, state: .caught(s), targetName: s.name))
        }
        let left = max(0, SearchTarget.microFreeCount - micros.count)
        var taken = names
        for i in 0..<left {
            let isSearch = target?.kind == .micro && i == 0
            let name = isSearch ? (target?.name ?? "") : Self.uniqueName("amd-micro-1", taken: taken)
            taken.insert(name)
            out.append(
                Slot(
                    id: "micro-free-\(i)", kind: .micro, state: isSearch ? .searching : .idle,
                    targetName: name, capOCPUs: left))
        }
        // 무료 범위 밖 서버(다른 모양)도 보이게
        for s in servers where !s.isARM && !s.isMicro {
            out.append(Slot(id: s.id, kind: .arm, state: .caught(s), targetName: s.name))
        }
        return out
    }

    /// "a1-free" 가 있으면 "a1-free-2", "amd-micro-1" 이 있으면 "amd-micro-2" …
    static func uniqueName(_ base: String, taken: Set<String>) -> String {
        if !taken.contains(base) { return base }
        let stem = base.replacingOccurrences(of: #"-\d+$"#, with: "", options: .regularExpression)
        var n = 2
        while taken.contains("\(stem)-\(n)") { n += 1 }
        return "\(stem)-\(n)"
    }

    // MARK: 엔진 일회성 실행

    struct EngineQueryError: Error { let message: String }

    nonisolated static func runEngine(_ args: [String]) async throws -> Data {
        let (path, env) = await MainActor.run { (EngineController.enginePath(), queryEnvironment()) }
        guard let path else { throw EngineQueryError(message: "엔진(seatwatch-engine)을 찾지 못했어요") }
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                p.environment = env
                let out = Pipe()
                let err = Pipe()
                p.standardOutput = out
                p.standardError = err
                do { try p.run() } catch {
                    cont.resume(throwing: error)
                    return
                }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                let errData = err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    cont.resume(returning: data)
                } else {
                    let msg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    cont.resume(throwing: EngineQueryError(message: msg.isEmpty ? "조회에 실패했어요" : msg))
                }
            }
        }
    }

    private static func queryEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["SUPPRESS_LABEL_WARNING"] = "True"
        env["PROFILE"] = AppSettings.engineEnvironment["PROFILE"] ?? "seatwatch"
        return env
    }

    // MARK: 미리보기 (스냅샷 확인용)

    private var previewing = false

    func loadPreview(caughtMicro: Bool = false, payg: Bool = false, risk: Bool = false, armSplit: Bool = false, empty: Bool = false) {
        previewing = true
        region = "ap-singapore-2"
        plan = payg ? "PAYG" : "FREE_TIER"
        loaded = true
        let a1 = CloudServer(
            id: "ocid1.instance.preview-a1", name: "a1-free", shape: SearchTarget.armShape,
            ocpus: armSplit ? 1 : 2, memory: armSplit ? 6 : 12,
            state: "RUNNING", ip: "203.0.113.24", created: "2026-12-06T04:50:15Z")
        servers = empty ? [] : [a1]  // empty: 아직 확보한 서버가 없음 (데모용)
        if caughtMicro {
            servers.append(
                CloudServer(
                    id: "ocid1.instance.preview-m1", name: "amd-micro-1", shape: SearchTarget.microShape,
                    ocpus: 1, memory: 1, state: "RUNNING", ip: "203.0.113.57", created: nil))
        }
        let cpu: [Double] = [9, 12, 8, 14, 11, 7, 10]
        let net: [Double] = [3, 4, 2, 5, 3, 2, 4]
        let mem: [Double] = risk ? [19, 17, 16, 18, 15, 14, 13] : [31, 33, 30, 34, 32, 31, 33]
        let days = (0..<7).map { i in
            ServerMetrics.Day(day: "12-0\(i)", cpu: cpu[i], net: net[i], mem: mem[i])
        }
        metrics[a1.id] = ServerMetrics(
            id: a1.id, shape: a1.shape, cpu: cpu.max(), net: 3.3, mem: mem.reduce(0, +) / 7,
            days: days, hours: 168, fetchedAt: Date().addingTimeInterval(-300))
    }
}

extension AppSettings {
    /// 계정 플랜 (FREE_TIER, PAYG). 오라클 계정 연결 마법사가 로그인 세션으로 읽어 저장한다.
    static var accountPlan: String {
        get { defaults.string(forKey: "accountPlan") ?? "" }
        set { defaults.set(newValue, forKey: "accountPlan") }
    }
    /// 계정 연결 확인(시안 5c)을 통과했는지. 값이 없으면(처음 설치, 설정을 지운 뒤) 연결 전으로 본다:
    /// ~/.oci/config 에 프로필이 남아 있어도 처음엔 반드시 계정 연결 화면(시안 5a)부터 거친다.
    static var accountVerified: Bool {
        get { defaults.bool(forKey: "accountVerified") }
        set { defaults.set(newValue, forKey: "accountVerified") }
    }
    /// 연결 직후 메인 화면에 "계정을 연결했어요" 안내(시안 5d)를 띄울지. 찾기를 시작하면 내린다.
    static var showConnectedBanner: Bool {
        get { defaults.bool(forKey: "showConnectedBanner") }
        set { defaults.set(newValue, forKey: "showConnectedBanner") }
    }
    /// ARM 기본 이름. 예전 설정 화면의 "인스턴스 이름"을 기본값으로 쓴다 (설정 화면에서는 빠짐, 시안 4d)
    static var serverName: String {
        let n = defaults.string(forKey: Key.name) ?? ""
        return n.isEmpty ? "a1-free" : n
    }
    /// 예전 설정 화면의 ARM 사양·운영체제 (새 찾기의 기본값)
    static var legacyOCPUs: Int { min(SearchTarget.armFreeOCPUs, max(1, defaults.integer(forKey: Key.ocpus))) }
    static var legacyMemory: Int { min(SearchTarget.armFreeMemory, max(1, defaults.integer(forKey: Key.memory))) }
    static var legacyOS: String { defaults.string(forKey: Key.os) ?? osChoices[0].label }
}

extension Fmt {
    /// 2 → "2", 0.5 → "0.5"
    static func num(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }
    /// 31.4 → "31%"
    static func pct(_ v: Double) -> String { "\(Int(v.rounded()))%" }
}
