import Foundation
import Testing

@testable import Seatwatch

@MainActor @Suite(.serialized) struct FirstRunTests {
    /// 처음 설치하거나 설정을 지운 뒤에는 ~/.oci/config 가 있어도 연결 전으로 본다 (계정 연결 화면부터)
    @Test func accountNotVerifiedByDefault() {
        let d = AppSettings.defaults
        let saved = d.object(forKey: "accountVerified")
        defer { d.set(saved, forKey: "accountVerified") }
        d.removeObject(forKey: "accountVerified")
        #expect(AppSettings.accountVerified == false)
    }

    /// "찾기"로 고른 적이 없으면 저절로 찾지 않는다
    @Test func noAutoSearchWithoutChosenTarget() {
        let d = UserDefaults.standard
        let saved = d.data(forKey: "searchTarget")
        defer { d.set(saved, forKey: "searchTarget") }
        d.removeObject(forKey: "searchTarget")
        #expect(!SearchTarget.hasSaved)
        SearchTarget(kind: .micro, name: "amd-micro-1").save()
        #expect(SearchTarget.hasSaved)
    }
}
