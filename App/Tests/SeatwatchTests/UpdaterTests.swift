import Testing

@testable import Seatwatch

@Suite struct UpdaterTests {
    @Test func newerVersionsCompareByNumber() {
        #expect(Updater.isNewer("0.1.1", than: "0.1.0"))
        #expect(Updater.isNewer("0.1.10", than: "0.1.9"))
        #expect(Updater.isNewer("1.0", than: "0.9.9"))
        #expect(Updater.isNewer("0.2.0", than: "0.1.12"))
    }

    @Test func sameOrOlderIsNotNewer() {
        #expect(!Updater.isNewer("0.1.0", than: "0.1.0"))
        #expect(!Updater.isNewer("0.1", than: "0.1.0"))
        #expect(!Updater.isNewer("0.0.9", than: "0.1.0"))
    }
}
