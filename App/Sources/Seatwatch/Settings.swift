import SwiftUI

/// 설정값은 UserDefaults 에 저장하고, 엔진에는 환경변수로 넘긴다.
enum AppSettings {
    static let defaults = UserDefaults.standard

    enum Key {
        static let profile = "profile"
        static let interval = "interval"
        static let ocpus = "ocpus"
        static let memory = "memoryGB"
        static let os = "os"
        static let name = "instanceName"
        static let autoStart = "autoStart"
        static let remoteHost = "remoteHost"
        static let remoteIdentity = "remoteKey"  // 저장 이름은 그대로 (예전 설정과 호환)
        static let discordWebhook = "discordWebhook"
        static let recordAttempts = "recordAttempts"
        static let shareStats = "shareStats"
    }

    static var discordWebhook: String {
        (defaults.string(forKey: Key.discordWebhook) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isDiscordWebhook(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("https://discord.com/api/webhooks/") || t.hasPrefix("https://discordapp.com/api/webhooks/")
            || t.hasPrefix("https://ptb.discord.com/api/webhooks/") || t.hasPrefix("https://canary.discord.com/api/webhooks/")
    }

    /// 설정 화면의 "테스트 메시지" 버튼: 웹후크가 맞는지 바로 확인한다.
    static func sendDiscordTest(_ url: String) async -> String {
        guard isDiscordWebhook(url), let u = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return "디스코드 웹후크 주소가 아니에요 (https://discord.com/api/webhooks/… 형식)"
        }
        var req = URLRequest(url: u, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "username": "Seatwatch",
            "content": "🔔 Seatwatch 알림 테스트예요. 서버를 잡으면 여기로 알려 드릴게요.",
            "allowed_mentions": ["parse": [String]()],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (200..<300).contains(code) ? "보냈어요. 디스코드 채널을 확인해 보세요" : "실패했어요 (HTTP \(code)). 웹후크가 지워졌는지 확인해 주세요"
        } catch {
            return "보내지 못했어요: \(error.localizedDescription)"
        }
    }

    /// 비어 있으면 맥에서 엔진을 직접 돌리고, "ubuntu@IP" 면 클라우드 러너를 SSH 로 지켜본다.
    static var remoteHost: String {
        (defaults.string(forKey: Key.remoteHost) ?? "").trimmingCharacters(in: .whitespaces)
    }
    static var remoteKey: String {
        let k = defaults.string(forKey: Key.remoteIdentity) ?? ""
        return k.isEmpty ? NSHomeDirectory() + "/.ssh/oci_ed25519" : (k as NSString).expandingTildeInPath
    }

    static let osChoices: [(label: String, name: String, version: String)] = [
        ("Ubuntu 24.04", "Canonical Ubuntu", "24.04"),
        ("Ubuntu 22.04", "Canonical Ubuntu", "22.04"),
        ("Oracle Linux 9", "Oracle Linux", "9"),
    ]

    /// 예전 앱 식별자. 0.1.0 전 개발 빌드는 이 이름으로 설정을 저장했다.
    static let legacyDomain = "local.seatwatch"

    /// 앱 식별자를 local.seatwatch → seatwatch 로 바꾸면서, 예전 설정(웹후크·러너 목록·찾기 대상·메뉴 막대 위치 등)을
    /// 한 번만 새 식별자로 옮긴다. 새 쪽에 이미 있는 값은 덮어쓰지 않고, 예전 설정 파일은 그대로 둔다.
    static func migrateLegacyDomain() {
        let marker = "migratedFromLegacyDomain"
        guard let id = Bundle.main.bundleIdentifier, id != legacyDomain,
            !defaults.bool(forKey: marker),
            let old = defaults.persistentDomain(forName: legacyDomain)
        else { return }
        let current = defaults.persistentDomain(forName: id) ?? [:]
        for (k, v) in old where current[k] == nil { defaults.set(v, forKey: k) }
        defaults.set(true, forKey: marker)
    }

    static func register() {
        migrateLegacyDomain()
        defaults.register(defaults: [
            Key.profile: "seatwatch",
            Key.interval: 110,  // 근거: docs/rate-limit.md
            Key.ocpus: 2,
            Key.memory: 12,
            Key.os: "Ubuntu 24.04",
            Key.name: "a1-free",
            Key.autoStart: true,
            Key.recordAttempts: true,
            Key.shareStats: true,  // 익명 사용 통계 (README 에 명시)
        ])
    }

    /// 간격 최솟값(초). 측정에서 90초 미만은 전부 429 였고 90~109초는 데이터가 없어 100초로 둔다 (docs/rate-limit.md)
    static let minInterval = 100
    static var interval: Int { max(minInterval, defaults.integer(forKey: Key.interval)) }

    /// 엔진이 시도 기록(attempts.jsonl)과 로그(seatwatch.log)를 남기는 폴더 (엔진 기본값과 같음)
    static let logsFolder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Seatwatch")

    /// Finder 에서 attempts.jsonl 을 선택해 보여 준다. 아직 없으면 폴더를 연다.
    static func revealRecords() {
        let file = logsFolder.appendingPathComponent("attempts.jsonl")
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            try? FileManager.default.createDirectory(at: logsFolder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(logsFolder)
        }
    }
    static var autoStart: Bool { defaults.bool(forKey: Key.autoStart) }

    static var engineEnvironment: [String: String] {
        let os = osChoices.first { $0.label == defaults.string(forKey: Key.os) } ?? osChoices[0]
        return [
            "PROFILE": defaults.string(forKey: Key.profile) ?? "seatwatch",
            "INTERVAL": String(interval),
            "OCPUS": String(defaults.integer(forKey: Key.ocpus)),
            "MEMORY_GB": String(defaults.integer(forKey: Key.memory)),
            "OS_NAME": os.name,
            "OS_VERSION": os.version,
            "DISPLAY_NAME": defaults.string(forKey: Key.name) ?? "a1-free",
            "DISCORD_WEBHOOK_URL": isDiscordWebhook(discordWebhook) ? discordWebhook : "",
            // 끄면 엔진이 attempts.jsonl 에 시도 기록을 남기지 않는다
            "SEATWATCH_RECORD": defaults.bool(forKey: Key.recordAttempts) ? "1" : "0",
        ]
    }
}

/// 설정 화면에서 고치는 값 묶음. 저장하기 전까지는 UserDefaults 에 쓰지 않는다.
struct SettingsDraft: Equatable {
    var profile = ""
    var interval = 110
    var ocpus = 2
    var memory = 12
    var os = "Ubuntu 24.04"
    var name = "a1-free"
    var autoStart = true
    var discordWebhook = ""
    var recordAttempts = true
    var shareStats = true

    static func load() -> SettingsDraft {
        let d = AppSettings.defaults
        typealias K = AppSettings.Key
        return SettingsDraft(
            profile: d.string(forKey: K.profile) ?? "seatwatch",
            interval: max(AppSettings.minInterval, d.integer(forKey: K.interval)),
            ocpus: d.integer(forKey: K.ocpus),
            memory: d.integer(forKey: K.memory),
            os: d.string(forKey: K.os) ?? "Ubuntu 24.04",
            name: d.string(forKey: K.name) ?? "a1-free",
            autoStart: d.bool(forKey: K.autoStart),
            discordWebhook: d.string(forKey: K.discordWebhook) ?? "",
            recordAttempts: d.bool(forKey: K.recordAttempts),
            shareStats: d.bool(forKey: K.shareStats))
    }

    func save() {
        let d = AppSettings.defaults
        typealias K = AppSettings.Key
        d.set(profile.trimmingCharacters(in: .whitespaces), forKey: K.profile)
        d.set(interval, forKey: K.interval)
        d.set(ocpus, forKey: K.ocpus)
        d.set(memory, forKey: K.memory)
        d.set(os, forKey: K.os)
        d.set(name.trimmingCharacters(in: .whitespaces), forKey: K.name)
        d.set(autoStart, forKey: K.autoStart)
        d.set(discordWebhook.trimmingCharacters(in: .whitespacesAndNewlines), forKey: K.discordWebhook)
        d.set(recordAttempts, forKey: K.recordAttempts)
        d.set(shareStats, forKey: K.shareStats)
    }
}

struct SettingsView: View {
    /// "오라클 계정 연결…" 을 누르면 팝오버가 마법사 화면으로 바꾼다
    var onConnectOracle: () -> Void = {}
    @Environment(EngineController.self) private var engine
    @State private var saved = SettingsDraft.load()
    @State private var draft = SettingsDraft.load()
    @State private var testResult = ""
    @State private var testing = false
    @State private var justSaved = false

    private var dirty: Bool { draft != saved }

    var body: some View {
        VStack(spacing: 0) {
            form
            saveBar
        }
    }

    private var form: some View {
        Form {
            Section("알림") {
                SecureField("디스코드 웹후크", text: $draft.discordWebhook, prompt: Text("https://discord.com/api/webhooks/…"))
                HStack {
                    // 팝오버는 다른 앱을 누르면 닫히니, 복사해 둔 주소를 바로 넣는 버튼
                    Button("붙여넣기") {
                        draft.discordWebhook = (NSPasteboard.general.string(forType: .string) ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        testResult = ""
                    }
                    .pointerCursor()
                    Button(testing ? "보내는 중…" : "테스트 메시지 보내기") {
                        testing = true
                        Task {
                            testResult = await AppSettings.sendDiscordTest(draft.discordWebhook)
                            testing = false
                        }
                    }
                    .pointerCursor()
                    .disabled(draft.discordWebhook.isEmpty || testing)
                    if !testResult.isEmpty {
                        Text(testResult).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("서버가 잡히면 디스코드 채널로 알려드려요")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("오라클 계정") {
                TextField("CLI 프로필", text: $draft.profile, prompt: Text("seatwatch"))
                Text("~/.oci/config 의 프로필 이름이에요. 비우면 seatwatch 를 써요.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(OracleSetup.isConfigured ? "연결됨" : "아직 연결 안 됨")
                        .font(.caption).foregroundStyle(OracleSetup.isConfigured ? .green : .secondary)
                    Spacer()
                    Button(OracleSetup.isConfigured ? "다시 확인…" : "오라클 계정 연결…", action: onConnectOracle)
                        .pointerCursor()
                }
            }
            // 서버 칸(이름·OCPU·메모리·운영체제)은 빠졌다 (시안 4d): 사양은 서버 목록에서 자리마다 "찾기"를 펼쳐 정한다.
            Section("재시도") {
                Stepper("간격 \(draft.interval)초", value: $draft.interval, in: AppSettings.minInterval...600, step: 5)
                Toggle("앱을 열면 바로 찾기 시작", isOn: $draft.autoStart)
                Text("오라클은 계정 전체에서 약 100~110초에 1건만 받아요. 이보다 짧으면 429(요청 과다)가 자주 나요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("앱") {
                LoginItemToggle()
            }
            Section("기록") {
                Toggle("시도 기록 남기기", isOn: $draft.recordAttempts)
                HStack {
                    Text("시도 결과를 파일에 남겨요 (최대 약 20MB)")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Finder에서 보기") { AppSettings.revealRecords() }
                        .pointerCursor()
                }
                Toggle("익명 사용 통계 보내기", isOn: $draft.shareStats)
                Text("리전·찾는 종류·상태만 보내고, 리전별로 몇 명이 찾고 있는지 보여 주는 데 써요")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)  // 팝오버 재질이 비치도록
    }

    /// 맨 아래 고정 저장 막대: 바뀐 게 있을 때만 버튼이 켜진다
    private var saveBar: some View {
        HStack(spacing: 8) {
            Text(justSaved ? "저장했어요. 다음 시도부터 적용돼요" : dirty ? "저장하지 않은 변경이 있어요" : "변경 사항 없음")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("되돌리기") {
                draft = saved
                testResult = ""
            }
            .pointerCursor()
            .disabled(!dirty)
            Button("저장") { save() }
                .keyboardShortcut(.defaultAction)
                .pointerCursor()
                .disabled(!dirty)
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func save() {
        draft.save()
        saved = draft
        engine.applySettings()  // 엔진만 새 설정으로 갈아 끼운다 (앱 재시작 없음)
        justSaved = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { justSaved = false }
    }
}
