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
        static let remoteKey = "remoteKey"
    }

    /// 비어 있으면 맥에서 엔진을 직접 돌리고, "ubuntu@IP" 면 클라우드 러너를 SSH 로 지켜본다.
    static var remoteHost: String {
        (defaults.string(forKey: Key.remoteHost) ?? "").trimmingCharacters(in: .whitespaces)
    }
    static var remoteKey: String {
        let k = defaults.string(forKey: Key.remoteKey) ?? ""
        return k.isEmpty ? NSHomeDirectory() + "/.ssh/oci_ed25519" : (k as NSString).expandingTildeInPath
    }

    static let osChoices: [(label: String, name: String, version: String)] = [
        ("Ubuntu 24.04", "Canonical Ubuntu", "24.04"),
        ("Ubuntu 22.04", "Canonical Ubuntu", "22.04"),
        ("Oracle Linux 9", "Oracle Linux", "9"),
    ]

    static func register() {
        defaults.register(defaults: [
            Key.profile: "seatwatch",
            Key.interval: 90,
            Key.ocpus: 4,
            Key.memory: 24,
            Key.os: "Ubuntu 24.04",
            Key.name: "a1-free",
            Key.autoStart: true,
        ])
    }

    static var interval: Int { defaults.integer(forKey: Key.interval) }
    static var autoStart: Bool { defaults.bool(forKey: Key.autoStart) }

    static var engineEnvironment: [String: String] {
        let os = osChoices.first { $0.label == defaults.string(forKey: Key.os) } ?? osChoices[0]
        return [
            "PROFILE": defaults.string(forKey: Key.profile) ?? "seatwatch",
            "INTERVAL": String(defaults.integer(forKey: Key.interval)),
            "OCPUS": String(defaults.integer(forKey: Key.ocpus)),
            "MEMORY_GB": String(defaults.integer(forKey: Key.memory)),
            "OS_NAME": os.name,
            "OS_VERSION": os.version,
            "DISPLAY_NAME": defaults.string(forKey: Key.name) ?? "a1-free",
        ]
    }
}

struct SettingsView: View {
    @AppStorage(AppSettings.Key.profile) private var profile = "seatwatch"
    @AppStorage(AppSettings.Key.interval) private var interval = 90
    @AppStorage(AppSettings.Key.ocpus) private var ocpus = 4
    @AppStorage(AppSettings.Key.memory) private var memory = 24
    @AppStorage(AppSettings.Key.os) private var os = "Ubuntu 24.04"
    @AppStorage(AppSettings.Key.name) private var name = "a1-free"
    @AppStorage(AppSettings.Key.autoStart) private var autoStart = true
    @AppStorage(AppSettings.Key.remoteHost) private var remoteHost = ""

    var body: some View {
        Form {
            Section("실행 위치") {
                TextField("클라우드 러너", text: $remoteHost, prompt: Text("비우면 이 맥에서 실행"))
                Text("ubuntu@<러너 IP> 를 넣으면 클라우드에서 도는 엔진을 지켜보기만 해요. 맥을 꺼도 계속 찾고, 아래 서버·재시도 설정은 러너의 seatwatch.env 를 따라요. 바꾼 뒤 앱을 다시 열어 주세요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("오라클 계정") {
                TextField("CLI 프로필", text: $profile)
                Text("~/.oci/config 의 프로필 이름이에요. API 키 프로필을 쓰면 계속 돌릴 수 있어요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("서버") {
                TextField("인스턴스 이름", text: $name)
                Picker("운영체제", selection: $os) {
                    ForEach(AppSettings.osChoices, id: \.label) { Text($0.label).tag($0.label) }
                }
                Stepper("OCPU \(ocpus)개", value: $ocpus, in: 1...4)
                Stepper("메모리 \(memory)GB", value: $memory, in: 1...24)
                Text("무료 한도는 ARM 합계 4 OCPU · 24GB 예요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("재시도") {
                Stepper("간격 \(interval)초", value: $interval, in: 10...600, step: 5)
                Toggle("앱을 열면 바로 찾기 시작", isOn: $autoStart)
                Text("바뀐 설정은 일시정지 후 다시 시작할 때 적용돼요. 간격을 너무 줄이면 429(요청 과다)가 나요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
    }
}
