import AppKit
import SwiftUI

/// 누를 수 있을 때만 손가락 커서.
///
/// - macOS 15 이상: 시스템 API(`pointerStyle(.link)`)를 쓴다. 마우스가 올라가 있는 동안 비활성으로 바뀌어도 시스템이 알아서 되돌린다.
/// - macOS 14: NSCursor push/pop. 올려 둔(push) 상태를 기억했다가 꼭 한 번만 내려서(pop) 커서가 손가락으로 남지 않게 한다.
///
/// 어느 쪽이든 앱이 활성 상태여야 커서가 바뀐다 (팝오버를 열 때 앱을 활성화한다: SeatwatchApp).
/// `.disabled()` 는 안쪽 뷰에만 전해지므로, 이 수정자는 `.disabled()` 보다 먼저(안쪽에) 붙인다.
struct PointerCursor: ViewModifier {
    var active = true
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    @State private var pushed = false

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(active && isEnabled ? .link : nil)
        } else {
            content
                .onHover {
                    hovering = $0
                    update()
                }
                .onChange(of: isEnabled) { update() }
                .onChange(of: active) { update() }
                .onDisappear {
                    if pushed {
                        NSCursor.pop()
                        pushed = false
                    }
                }
        }
    }

    private func update() {
        let want = hovering && isEnabled && active
        if want && !pushed {
            NSCursor.pointingHand.push()
            pushed = true
        } else if !want && pushed {
            NSCursor.pop()
            pushed = false
        }
    }
}

extension View {
    /// 활성 상태일 때만 손가락 커서
    func pointerCursor(_ active: Bool = true) -> some View { modifier(PointerCursor(active: active)) }
}
