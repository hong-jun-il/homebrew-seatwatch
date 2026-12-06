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
