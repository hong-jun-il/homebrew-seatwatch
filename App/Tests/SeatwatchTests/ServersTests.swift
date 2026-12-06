import Foundation
import Testing

@testable import Seatwatch

/// 서버 목록 자리 계산·회수 위험 판정·찾기 대상 저장 형식
@MainActor
struct ServersTests {
    private func server(_ name: String, arm: Bool, ocpus: Double = 2, memory: Double = 12) -> CloudServer {
        CloudServer(
            id: "ocid1.instance.test-\(name)", name: name,
            shape: arm ? SearchTarget.armShape : SearchTarget.microShape,
            ocpus: ocpus, memory: memory, state: "RUNNING", ip: nil, created: nil)
    }

    @Test func uniqueNameSkipsTakenNames() {
        #expect(Fleet.uniqueName("a1-free", taken: []) == "a1-free")
        #expect(Fleet.uniqueName("a1-free", taken: ["a1-free"]) == "a1-free-2")
        #expect(Fleet.uniqueName("amd-micro-1", taken: ["amd-micro-1", "amd-micro-2"]) == "amd-micro-3")
    }

    @Test func emptyAccountHasAllFreeSlots() {
        let slots = Fleet.slots(for: [], searching: nil)
        #expect(slots.map(\.kind) == [.arm, .micro, .micro])
        #expect(slots[0].capOCPUs == 2 && slots[0].capMemory == 12)
        #expect(slots.allSatisfy { $0.state == .idle })
    }

    @Test func fullArmLeavesNoArmSlot() {
        let slots = Fleet.slots(for: [server("a1-free", arm: true)], searching: nil)
        #expect(slots.filter { $0.kind == .arm }.count == 1)  // 잡은 서버 한 줄만
        #expect(slots.first?.state == .caught(server("a1-free", arm: true)))
    }

    @Test func splitArmOffersRemainingCapacity() {
        let slots = Fleet.slots(for: [server("a1-free", arm: true, ocpus: 1, memory: 6)], searching: nil)
        let free = slots.first { $0.id == "arm-free" }
        #expect(free?.capOCPUs == 1 && free?.capMemory == 6)
        #expect(free?.targetName == "a1-free-2")
    }

    @Test func searchingMicroMarksFirstFreeMicro() {
        let target = SearchTarget(kind: .micro, name: "amd-micro-1")
        let micros = Fleet.slots(for: [], searching: target).filter { $0.kind == .micro }
        #expect(micros.map(\.state) == [.searching, .idle])
        #expect(micros.last?.targetName == "amd-micro-2")
    }

    private func metrics(cpu: Double, net: Double, mem: Double, arm: Bool = true) -> ServerMetrics {
        let day = ServerMetrics.Day(day: "2026-12-06", cpu: cpu, net: net, mem: mem)
        return ServerMetrics(
            id: "x", shape: arm ? SearchTarget.armShape : SearchTarget.microShape,
            cpu: cpu, net: net, mem: mem, days: Array(repeating: day, count: 7), hours: 168)
    }

    @Test func memoryKeepsArmSafe() {
        let v = Verdict.of(metrics(cpu: 5, net: 1, mem: 32), payg: false)
        #expect(v.tone == .ok)
        #expect(v.title == "메모리 덕분에 안전해요")
    }

    @Test func memoryDoesNotCountForMicro() {
        let v = Verdict.of(metrics(cpu: 5, net: 1, mem: 80, arm: false), payg: false)
        #expect(v.tone == .risk)
    }

    @Test func lowUsageOnPaygIsOnlyANote() {
        let v = Verdict.of(metrics(cpu: 5, net: 1, mem: 10), payg: true)
        #expect(v.tone == .note)
    }

    @Test func noMetricsYet() {
        #expect(Verdict.of(nil, payg: false).label == "확인 중")
    }

    @Test func oldSavedTargetStillDecodes() throws {
        let old = #"{"kind":"micro","name":"amd-micro-1"}"#.data(using: .utf8)!
        let t = try JSONDecoder().decode(SearchTarget.self, from: old)
        #expect(t.kind == .micro && t.name == "amd-micro-1")
        #expect(t.environment["SHAPE"] == SearchTarget.microShape)
    }
}

@Suite struct SearchTokenTests {
    @Test func newSearchGetsFreshTokenInEnvironment() {
        let base = SearchTarget(kind: .micro, name: "amd-micro-1")
        let a = base.withNewToken()
        let b = base.withNewToken()
        #expect(a.token != nil && a.token != b.token)
        #expect(a.environment["SEARCH_TOKEN"] == a.token)
    }

    @Test func tokenSurvivesSaveAndLoad() throws {
        let t = SearchTarget(kind: .arm, name: "a1-1", ocpus: 1, memory: 6).withNewToken()
        let back = try JSONDecoder().decode(SearchTarget.self, from: JSONEncoder().encode(t))
        #expect(back.token == t.token)
    }

    /// 예전에 저장한 대상(표식 없음)은 빈 값을 넘겨 러너 설정의 예전 표식을 지운다
    @Test func legacyTargetClearsToken() throws {
        let old = try JSONDecoder().decode(SearchTarget.self, from: Data(#"{"kind":"micro","name":"amd-micro-1"}"#.utf8))
        #expect(old.token == nil)
        #expect(old.environment["SEARCH_TOKEN"] == "")
    }
}
