import ServiceManagement
import SwiftUI

/// "로그인 시 Seatwatch 열기": macOS 로그인 항목(SMAppService)에 앱을 등록한다.
/// 이 값은 앱 설정이 아니라 시스템 상태라, 저장 버튼 없이 스위치를 바꾸는 즉시 적용한다.
struct LoginItemToggle: View {
    @State private var on = SMAppService.mainApp.status == .enabled
    @State private var note = ""

    var body: some View {
        Toggle("로그인 시 Seatwatch 열기", isOn: Binding(get: { on }, set: { apply($0) }))
        if !note.isEmpty {
            HStack {
                Text(note).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if SMAppService.mainApp.status == .requiresApproval {
                    Button("로그인 항목 열기") { SMAppService.openSystemSettingsLoginItems() }
                        .pointerCursor()
                }
            }
        }
    }

    private func apply(_ want: Bool) {
        do {
            if want { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            note = "바꾸지 못했어요: \(error.localizedDescription)"
        }
        let status = SMAppService.mainApp.status
        on = status == .enabled
        if status == .requiresApproval {
            note = "시스템 설정 → 일반 → 로그인 항목에서 Seatwatch 를 허용해 주세요"
        } else if note.hasPrefix("바꾸지") == false {
            note = on ? "맥을 켜면 메뉴 막대에 구름이 바로 떠요" : ""
        }
    }
}

enum LoginItem {
    private static let didSetKey = "loginItemDefaultApplied"

    /// 처음 실행할 때 한 번만 로그인 항목에 등록한다 (기본값 켬).
    /// 그 뒤로는 사용자가 설정에서 끈 걸 존중해서 다시 켜지 않는다.
    /// /Applications 밖(개발 빌드)에서 돌 때는 건드리지 않는다.
    static func enableOnFirstLaunch() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: didSetKey), Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        d.set(true, forKey: didSetKey)
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
    }
}
