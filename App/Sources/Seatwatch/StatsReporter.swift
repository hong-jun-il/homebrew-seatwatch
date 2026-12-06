import Foundation

/// 익명 사용 통계: 리전별로 "지금 몇 명이 찾는 중인지, 이번 주 몇 명이 확보했는지" 모은다.
/// 지금은 모으기만 하고 앱에 보여 주지는 않는다 (서버의 GET /stats 는 남겨 둠).
///
/// 보내는 것: 설치마다 무작위로 만든 ID, 오라클 리전, 찾는 종류(arm/micro), 상태(searching/caught/idle), 앱 버전.
/// 보내지 않는 것: 오라클 계정 정보(테넌시·사용자 ID), 서버 IP, 키.
/// 받는 쪽: server/region-stats (GCP Cloud Run 함수). 항상 보낸다 (README 에 명시).
@MainActor
final class StatsReporter {
    static let shared = StatsReporter()

    /// 집계 함수 주소. 개발 중에는 defaults write seatwatch statsEndpoint <주소> 로 바꿀 수 있다.
    static var endpoint: String {
        AppSettings.defaults.string(forKey: "statsEndpoint")
            ?? "https://us-west1-seatwatch-pyk47o.cloudfunctions.net/seatwatch-region-stats"
    }

    /// 보낼지 말지를 정하는 부분 (테스트하려고 따로 뗌).
    /// 상태가 바뀌면 바로 보내지 않고, 같은 상태가 settle 동안 이어질 때 한 번 보낸다.
    /// 원격 러너에 붙으면 지난 기록을 처음부터 몰아서 다시 읽으며 상태가 순식간에 여러 번 바뀌는데,
    /// 그걸 하나하나 보내면 요청 순서가 뒤섞이거나 서버의 횟수 제한에 걸려 엉뚱한 상태가 남는다.
    struct Gate {
        struct Sent: Equatable {
            let region: String
            let kind: String
            let state: String
        }
        static let settle: TimeInterval = 5
        /// 같은 상태여도 이만큼 지나면 다시 보낸다 (서버는 24시간 안에 신호가 있는 설치만 "찾는 중"으로 센다)
        static let heartbeat: TimeInterval = 6 * 3600

        private var candidate: Sent?
        private var candidateSince: Date?
        private(set) var lastSent: Sent?
        private var lastSentAt: Date?

        /// 지금 상태를 알려 주면, 실제로 보내야 할 때만 보낼 값을 돌려준다
        mutating func observe(_ s: Sent, at now: Date) -> Sent? {
            if s != candidate {
                candidate = s
                candidateSince = now
                return nil
            }
            guard let since = candidateSince, now.timeIntervalSince(since) >= Self.settle else { return nil }
            if s == lastSent, let at = lastSentAt, now.timeIntervalSince(at) < Self.heartbeat { return nil }
            // 처음 켰는데 아무것도 안 하는 중이면 보낼 이유가 없다
            if lastSent == nil && s.state == "idle" { return nil }
            lastSent = s
            lastSentAt = now
            return s
        }

        static func state(for phase: Phase) -> String {
            switch phase {
            case .running, .preparing: "searching"
            case .success: "caught"
            case .idle, .paused, .failed: "idle"
            }
        }
    }
    private var gate = Gate()

    /// 엔진 상태가 바뀔 때마다, 그리고 1초 타이머에서 부른다. 상태가 5초 이어졌을 때(바뀐 게 있거나 6시간이 지났으면)만 보낸다.
    func update(phase: Phase, region: String, kind: SearchTarget.Kind) {
        guard Self.isRealRun, !region.isEmpty else { return }
        let s = Gate.Sent(region: region, kind: kind.rawValue, state: Gate.state(for: phase))
        if let out = gate.observe(s, at: Date()) { send(out) }
    }

    /// 설치된 진짜 앱에서만 보낸다. 개발 빌드(swift run)·스냅샷·가짜 클라우드(--mock) 실행은 숫자를 흐리지 않게 뺀다.
    static let isRealRun: Bool = {
        let env = ProcessInfo.processInfo.environment
        return Bundle.main.bundleIdentifier == "seatwatch" && env["SEATWATCH_SNAPSHOT"] == nil
            && env["SEATWATCH_MOCK"] != "1"
    }()

    private func send(_ s: Gate.Sent) {
        guard let url = URL(string: Self.endpoint + "/ping") else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        let body: [String: String] = [
            "id": AppSettings.installID, "region": s.region, "kind": s.kind, "state": s.state, "version": version,
        ]
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        // 실패해도 다음 상태 변화나 6시간 뒤에 다시 보낸다. 찾기에는 영향이 없다.
        URLSession.shared.dataTask(with: req).resume()
    }
}

extension AppSettings {
    /// 설치마다 한 번 만드는 무작위 ID. 오라클 계정과 아무 관련이 없다.
    static var installID: String {
        if let id = defaults.string(forKey: "installID") { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: "installID")
        return id
    }
}
