import Testing

@testable import Seatwatch

@Suite struct SlotSetupTests {
    private let arm = Fleet.Slot(id: "arm-free", kind: .arm, state: .idle, targetName: "a1-free", capOCPUs: 2, capMemory: 12)

    /// 오라클 ARM 은 코어 하나에 메모리 최소 1GB: 2코어면 2GB 아래로 못 내린다 (시안 8a)
    @Test func memoryFloorFollowsCores() {
        #expect(SlotSetupPanel.memMin(ocpus: 1) == 1)
        #expect(SlotSetupPanel.memMin(ocpus: 2) == 2)
    }

    /// 1코어를 고르면 남는 1코어 몫 1GB 를 남겨 11GB 까지 (시안 8c), 2코어면 12GB 전부
    @Test func memoryCapLeavesRoomForRemainingCores() {
        #expect(SlotSetupPanel.memCap(ocpus: 1, slot: arm) == 11)
        #expect(SlotSetupPanel.memCap(ocpus: 2, slot: arm) == 12)
        let big = Fleet.Slot(id: "arm", kind: .arm, state: .idle, targetName: "a", capOCPUs: 4, capMemory: 24)
        #expect(SlotSetupPanel.memCap(ocpus: 1, slot: big) == 21)
    }
}
