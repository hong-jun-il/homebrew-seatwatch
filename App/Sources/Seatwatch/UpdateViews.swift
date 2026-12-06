import AppKit
import SwiftUI

/// 팝오버 아래 버튼 바로 위에 붙는 한 줄 (시안 6a): 새 버전이 있으면 "다시 시작", 지난 업데이트가 실패했으면 기록 보기.
struct UpdateBanner: View {
    let p: Palette
    private var updater: Updater { .shared }

    var body: some View {
        if updater.lastUpdateFailed {
            row(
                dot: p.dotFailed, title: "업데이트하지 못했어요", titleColor: p.failText,
                sub: "기록을 보거나 brew upgrade 로 직접 받아 주세요", button: "기록 보기", tint: p.dotFailed, bg: p.failBG, ring: p.failText.opacity(0.25)
            ) {
                NSWorkspace.shared.open(Updater.logURL)
                updater.dismissFailure()
            }
        } else if updater.available, let latest = updater.latest {
            let brew = updater.brew != nil
            row(
                dot: blue, title: "새 버전 \(latest)", titleColor: blueText,
                sub: brew ? "업데이트하려면 다시 시작해요" : "릴리스 페이지에서 받아요",
                button: brew ? "다시 시작" : "받기", tint: buttonBG, bg: blue.opacity(p.dark ? 0.16 : 0.1), ring: blue.opacity(0.25),
                busy: updater.restarting, action: updater.installAndRestart
            )
            // 공증받지 않은 앱이라 새 버전을 처음 열 때 macOS 가 막을 수 있다
            .help("새 버전이 열리지 않으면 시스템 설정 > 개인정보 보호 및 보안에서 \"그래도 열기\"를 눌러 주세요")
        }
    }

    private var blue: Color { p.dark ? .hex(0x5B9BE6) : .hex(0x3B7FD4) }
    private var blueText: Color { p.dark ? .hex(0x9CC3F2) : .hex(0x1F4F8F) }
    private var buttonBG: Color { p.dark ? .hex(0x4A86D6) : .hex(0x2F66AD) }

    private func row(
        dot: Color, title: String, titleColor: Color, sub: String, button: String, tint: Color, bg: Color, ring: Color,
        busy: Bool = false, action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 9) {
            Circle().fill(dot).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(titleColor)
                Text(sub).font(.system(size: 11)).foregroundStyle(p.text.opacity(0.6))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: action) {
                ZStack {
                    Text(button).opacity(busy ? 0 : 1)
                    if busy { ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12) }
                }
            }
            .buttonStyle(FillButtonStyle(bg: tint, fg: .white, hover: tint.opacity(0.88), padH: 11, padV: 5))
            .disabled(busy)
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 9)
        .background(bg, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ring, lineWidth: 0.5))
        .padding(.horizontal, 12).padding(.top, 14)
    }
}
