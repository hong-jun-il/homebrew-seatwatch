import Foundation
import Testing

@testable import Seatwatch

@Suite struct StatsGateTests {
    typealias Sent = StatsReporter.Gate.Sent
    private func s(_ state: String) -> Sent { Sent(region: "ap-singapore-2", kind: "micro", state: state) }
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// 원격 러너의 지난 기록을 몰아서 읽는 동안의 상태 변화는 보내지 않고, 마지막에 자리 잡은 상태만 보낸다
    @Test func replayBurstSendsOnlySettledState() {
        var g = StatsReporter.Gate()
        var sent: [Sent] = []
        for (i, st) in ["searching", "caught", "idle", "searching", "caught", "idle", "searching"].enumerated() {
            if let out = g.observe(s(st), at: t0.addingTimeInterval(Double(i) * 0.001)) { sent.append(out) }
        }
        // 1초 타이머가 이어서 부른다
        for sec in 1...10 {
            if let out = g.observe(s("searching"), at: t0.addingTimeInterval(Double(sec))) { sent.append(out) }
        }
        #expect(sent == [s("searching")])
    }

    @Test func heartbeatResendsAfterSixHours() {
        var g = StatsReporter.Gate()
        _ = g.observe(s("searching"), at: t0)
        #expect(g.observe(s("searching"), at: t0.addingTimeInterval(6)) == s("searching"))
        #expect(g.observe(s("searching"), at: t0.addingTimeInterval(3600)) == nil)
        #expect(g.observe(s("searching"), at: t0.addingTimeInterval(6 * 3600 + 7)) == s("searching"))
    }

    @Test func firstIdleIsNotSent() {
        var g = StatsReporter.Gate()
        _ = g.observe(s("idle"), at: t0)
        #expect(g.observe(s("idle"), at: t0.addingTimeInterval(10)) == nil)
    }

    @Test func realChangeIsSentAfterSettle() {
        var g = StatsReporter.Gate()
        _ = g.observe(s("searching"), at: t0)
        #expect(g.observe(s("searching"), at: t0.addingTimeInterval(5)) == s("searching"))
        #expect(g.observe(s("caught"), at: t0.addingTimeInterval(100)) == nil)
        #expect(g.observe(s("caught"), at: t0.addingTimeInterval(104)) == nil)
        #expect(g.observe(s("caught"), at: t0.addingTimeInterval(105)) == s("caught"))
    }
}
