import Foundation
import Observation

/// 익명 사용 통계: 리전별로 "지금 몇 명이 찾는 중인지, 이번 주 몇 명이 잡았는지" 모으고 보여 준다.
///
/// 보내는 것: 설치마다 무작위로 만든 ID, 오라클 리전, 찾는 종류(arm/micro), 상태(searching/caught/idle), 앱 버전.
/// 보내지 않는 것: 오라클 계정 정보(테넌시·사용자 ID), 서버 IP, 키.
/// 받는 쪽: server/region-stats (GCP Cloud Run 함수). 설정 › 기록에서 끌 수 있다 (기본 켜짐, README 에 명시).
@MainActor @Observable
final class StatsReporter {
    static let shared = StatsReporter()

    /// 집계 함수 주소. 개발 중에는 defaults write seatwatch statsEndpoint <주소> 로 바꿀 수 있다.
    static var endpoint: String {
        AppSettings.defaults.string(forKey: "statsEndpoint")
            ?? "https://us-west1-seatwatch-pyk47o.cloudfunctions.net/seatwatch-region-stats"
    }

    struct RegionCount: Decodable, Equatable {
        let searching: Int
        let caught7d: Int
    }

    /// 리전별 숫자 (GET /stats)
    private(set) var regions: [String: RegionCount] = [:]
    private var statsFetchedAt: Date?

    private struct Sent: Equatable {
        let region: String
        let kind: String
        let state: String
    }
    private var lastSent: Sent?
    private var lastSentAt: Date?
    /// 같은 상태여도 이만큼 지나면 다시 보낸다 (서버는 24시간 안에 신호가 있는 설치만 "찾는 중"으로 센다)
    private static let heartbeat: TimeInterval = 6 * 3600

    /// 엔진 상태가 바뀔 때마다, 그리고 1초 타이머에서 부른다. 바뀐 게 있거나 6시간이 지났을 때만 실제로 보낸다.
    func update(phase: Phase, region: String, kind: SearchTarget.Kind) {
        guard AppSettings.shareStats, Self.isRealRun, !region.isEmpty else { return }
        let state: String
        switch phase {
        case .running, .preparing: state = "searching"
        case .success: state = "caught"
        case .idle, .paused, .failed: state = "idle"
        }
        let now = Sent(region: region, kind: kind.rawValue, state: state)
        if now == lastSent, let at = lastSentAt, Date().timeIntervalSince(at) < Self.heartbeat { return }
        // 처음 켰는데 아무것도 안 하는 중이면 보낼 이유가 없다
        if lastSent == nil && state == "idle" { return }
        lastSent = now
        lastSentAt = Date()
        send(now)
    }

    /// 설치된 진짜 앱에서만 보낸다. 개발 빌드(swift run)·스냅샷·가짜 클라우드(--mock) 실행은 숫자를 흐리지 않게 뺀다.
    static let isRealRun: Bool = {
        let env = ProcessInfo.processInfo.environment
        return Bundle.main.bundleIdentifier == "seatwatch" && env["SEATWATCH_SNAPSHOT"] == nil
            && env["SEATWATCH_MOCK"] != "1"
    }()

    private func send(_ s: Sent) {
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

    /// 팝오버를 열 때 부른다. 10분 안에 읽었으면 건너뛴다.
    func refreshIfStale() {
        guard AppSettings.shareStats else { return }
        if let at = statsFetchedAt, Date().timeIntervalSince(at) < 600 { return }
        statsFetchedAt = Date()
        guard let url = URL(string: Self.endpoint + "/stats") else { return }
        Task {
            struct Out: Decodable { let regions: [String: RegionCount] }
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                let out = try? JSONDecoder().decode(Out.self, from: data)
            else { return }
            regions = out.regions
        }
    }

    /// 헤더에 붙일 짧은 문구: "12명 찾는 중"
    func label(for region: String) -> String? {
        guard AppSettings.shareStats, let c = regions[region], c.searching > 0 else { return nil }
        return "\(c.searching)명 찾는 중"
    }

    /// 마우스를 올리면 보이는 설명
    func detail(for region: String) -> String? {
        guard AppSettings.shareStats, let c = regions[region] else { return nil }
        return "Seatwatch 사용자 기준 · 지난 24시간 찾는 중 \(c.searching)명 · 이번 주 확보 \(c.caught7d)명"
    }
}

extension AppSettings {
    /// 익명 사용 통계 보내기 (기본 켜짐)
    static var shareStats: Bool { defaults.object(forKey: Key.shareStats) as? Bool ?? true }

    /// 설치마다 한 번 만드는 무작위 ID. 오라클 계정과 아무 관련이 없다.
    static var installID: String {
        if let id = defaults.string(forKey: "installID") { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: "installID")
        return id
    }
}
