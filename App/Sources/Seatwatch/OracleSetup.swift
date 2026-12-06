import AppKit
import Foundation
import Observation

/// "오라클 계정 연결" 마법사의 상태. 번들에 든 seatwatch-setup(Go) 을 --json 으로 돌려 진행 상황을 읽는다.
/// 사람이 할 일은 브라우저 로그인 한 번이고, 나머지(API 키 등록·프로필·네트워크·적용 확인)는 스크립트가 한다.
@MainActor @Observable
final class OracleSetup {
    /// 오라클 계정 연결 (내 API 키)
    static let shared = OracleSetup(runner: false)
    /// 원격 러너 전용 사용자·키 (서버 만들기만 가능)
    static let runnerKey = OracleSetup(runner: true)

    let runner: Bool
    init(runner: Bool) { self.runner = runner }

    /// 이 모드에서 보여 줄 단계
    var stepIDs: [StepID] {
        // 앱·러너 모두 관리자 키 대신 "서버 만들기·조회만 되는" 전용 사용자의 키를 만든다
        // 설정 파일(profile)은 맨 끝: 앞 단계가 실패하면 이 맥에는 아무것도 남지 않는다
        runner ? [.login, .user, .key, .profile, .verify] : [.login, .region, .user, .key, .network, .profile, .verify]
    }
    var profile: String {
        runner
            ? "seatwatch-runner"
            : (AppSettings.defaults.string(forKey: AppSettings.Key.profile).flatMap { $0.isEmpty ? nil : $0 } ?? "seatwatch")
    }
    /// 이 모드의 프로필이 ~/.oci/config 에 있는지
    var isReady: Bool { Self.hasProfile(profile) }

    enum StepID: String, CaseIterable {
        case login, region, user, key, profile, network, verify
        var title: String {
            switch self {
            case .login: "브라우저로 로그인"
            case .region: "홈 리전 확인"
            case .user: "전용 사용자 만들기 (삭제 권한 없음)"
            case .key: "API 키 만들어 등록"
            case .profile: "설정 파일에 프로필 저장"
            case .network: "네트워크 확인 (없으면 만들기)"
            case .verify: "새 키로 접속 확인"
            }
        }
    }
    enum StepState { case pending, running, done, skip, error }
    struct Step {
        var state: StepState = .pending
        var msg = ""
    }

    enum Phase: Equatable {
        case idle, running
        case finished(ok: Bool, msg: String)
    }

    var phase: Phase = .idle
    var steps: [StepID: Step] = [:]
    /// 끝났을 때 실패 종류: "auth_mismatch" 면 설정은 있는데 키가 안 맞음 (시안 9d)
    var resultCode = ""
    /// 이 맥의 설정 파일에 프로필을 저장했는지. 실패했는데 false 면 아무것도 남지 않은 것 (시안 9b)
    var resultSaved = false
    /// 키 자리(3개)가 찼을 때 고를 키 목록 (시안 9f). 고르면 answerKeys 로 알려 준다
    var pendingKeys: [KeyChoice]?
    /// 취소를 눌러 정리(올린 키 지우기)가 끝나기를 기다리는 중
    var cancelling = false

    struct KeyChoice: Identifiable, Equatable {
        let fingerprint: String
        let created: Date?
        let inUse: Bool
        var id: String { fingerprint }
    }
    var homeRegion = ""
    var region = "ap-chuncheon-1"

    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()

    /// 앱 설정의 CLI 프로필이 ~/.oci/config 에 있는지 (있으면 연결된 것으로 본다)
    /// 이미 있던 설정 파일을 골랐을 땐 확인 화면(5c)을 통과해야 연결된 것으로 본다.
    static var isConfigured: Bool { shared.isReady && AppSettings.accountVerified }

    static func hasProfile(_ profile: String) -> Bool {
        let path = NSHomeDirectory() + "/.oci/config"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
        return text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "[\(profile)]" }
    }

    /// 오라클 리전 (홈 리전 고르기용)
    static let regions: [(id: String, name: String)] = [
        ("ap-chuncheon-1", "춘천"), ("ap-seoul-1", "서울"), ("ap-tokyo-1", "도쿄"), ("ap-osaka-1", "오사카"),
        ("ap-singapore-1", "싱가포르"), ("ap-singapore-2", "싱가포르 2"), ("ap-sydney-1", "시드니"),
        ("ap-melbourne-1", "멜버른"), ("ap-mumbai-1", "뭄바이"), ("ap-hyderabad-1", "하이데라바드"),
        ("us-ashburn-1", "애슈번"), ("us-phoenix-1", "피닉스"), ("us-sanjose-1", "산호세"), ("us-chicago-1", "시카고"),
        ("ca-toronto-1", "토론토"), ("eu-frankfurt-1", "프랑크푸르트"), ("eu-amsterdam-1", "암스테르담"),
        ("uk-london-1", "런던"), ("eu-paris-1", "파리"), ("sa-saopaulo-1", "상파울루"),
    ]

    /// 마법사 실행 파일(Go, oci-cli 필요 없음)이 있는지
    static var setupAvailable: Bool { setupPath() != nil }

    private static func setupPath() -> String? {
        if let p = Bundle.main.path(forResource: "seatwatch-setup", ofType: nil) { return p }
        let dev = NSHomeDirectory() + "/project/seatwatch/build/darwin/seatwatch-setup"
        return FileManager.default.isExecutableFile(atPath: dev) ? dev : nil
    }

    /// reset: 이 프로필이 이미 있어도 앱이 만든 설정 칸과 키 파일을 지우고 처음부터 (시안 9d "처음부터 다시 연결")
    func start(reset: Bool = false) {
        guard process == nil else { return }
        steps = Dictionary(uniqueKeysWithValues: StepID.allCases.map { ($0, Step()) })
        homeRegion = ""
        resultCode = ""
        resultSaved = false
        pendingKeys = nil
        cancelling = false
        buffer = Data()
        guard let tool = Self.setupPath() else {
            phase = .finished(ok: false, msg: "설정 도구를 찾지 못했어요. 앱을 다시 설치해 주세요")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        // 러너 모드는 리전을 [seatwatch] 프로필에서 가져온다
        p.arguments =
            runner
            ? ["--runner", "--profile", profile, "--json"]
            : ["--region", region, "--profile", profile, "--json"]
        if reset { p.arguments?.append("--reset") }
        let out = Pipe()
        let inPipe = Pipe()
        p.standardOutput = out
        p.standardInput = inPipe
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.consume(d) } }
        }
        p.terminationHandler = { proc in
            let status = proc.terminationStatus
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated { [weak self] in self?.didExit(status) }
            }
        }
        do {
            try p.run()
            process = p
            input = inPipe.fileHandleForWriting
            phase = .running
        } catch {
            phase = .finished(ok: false, msg: "설정을 시작하지 못했어요: \(error.localizedDescription)")
        }
    }

    /// 취소: 설정 도구에 멈추라고 알린다. 도구가 그 사이 올린 키를 지우고 결과를 알려 주면 결과 화면으로 간다 (시안 9b).
    /// (로그인 대기 중이던 8181 포트도 함께 풀린다)
    func cancel() {
        guard process != nil, !cancelling else { return }
        cancelling = true
        if pendingKeys != nil {
            answerKeys([])  // 키 고르기에서 취소: 빈 목록 = 취소
        } else {
            process?.terminate()
        }
    }

    /// 키 자리가 찼을 때 지울 키를 알려 준다 (빈 목록이면 취소)
    func answerKeys(_ fingerprints: [String]) {
        pendingKeys = nil
        let line = (try? JSONSerialization.data(withJSONObject: ["delete": fingerprints])) ?? Data("{}".utf8)
        input?.write(line + Data("\n".utf8))
    }

    func reset() {
        guard process == nil else { return }
        // 홈 리전을 잘못 골랐던 경우: 로그인으로 알아낸 홈 리전을 미리 골라 둔다
        if !homeRegion.isEmpty, Self.regions.contains(where: { $0.id == homeRegion }) { region = homeRegion }
        phase = .idle
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                let type = o["type"] as? String
            else { continue }
            if type == "keys", let list = o["keys"] as? [[String: Any]] {
                let iso = ISO8601DateFormatter()
                pendingKeys = list.map {
                    KeyChoice(
                        fingerprint: $0["fingerprint"] as? String ?? "",
                        created: ($0["created"] as? String).flatMap(iso.date(from:)),
                        inUse: $0["inUse"] as? Bool ?? false)
                }
            } else if type == "step", let id = (o["step"] as? String).flatMap(StepID.init(rawValue:)) {
                let st: StepState =
                    switch o["state"] as? String {
                    case "running": .running
                    case "done": .done
                    case "skip": .skip
                    case "error": .error
                    default: .pending
                    }
                steps[id] = Step(state: st, msg: o["msg"] as? String ?? "")
                // 앞 단계 중 아직 대기인 것은 건너뛴 것으로 본다 (예: 이미 연결된 경우 곧바로 verify)
                for prev in stepIDs.prefix(while: { $0 != id }) where steps[prev]?.state == .pending {
                    steps[prev]?.state = .skip
                }
            } else if type == "result" {
                homeRegion = o["home"] as? String ?? ""
                // 제한 사용자 키로는 계정 플랜을 못 읽어서, 로그인 세션으로 읽어 온 값을 기억해 둔다
                if let plan = o["plan"] as? String, !plan.isEmpty, !runner { AppSettings.accountPlan = plan }
                resultCode = o["code"] as? String ?? ""
                resultSaved = o["saved"] as? Bool ?? false
                pendingKeys = nil
                phase = .finished(ok: o["ok"] as? Bool ?? false, msg: o["msg"] as? String ?? "")
            }
        }
    }

    private func didExit(_ status: Int32) {
        process = nil
        input = nil
        pendingKeys = nil
        if phase == .running {  // result 줄 없이 끝남 (오류)
            phase = .finished(ok: false, msg: cancelling ? "취소했어요" : "설정이 중간에 멈췄어요 (종료 코드 \(status))")
        }
        cancelling = false
    }
}
