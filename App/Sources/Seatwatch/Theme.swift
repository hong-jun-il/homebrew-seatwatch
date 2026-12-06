import AppKit
import SwiftUI

/// Claude Design 시안(Menu Bar Popover v2)의 색을 라이트/다크 쌍으로 옮긴 것.
struct Palette {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }

    private func pick(_ light: Color, _ darkC: Color) -> Color { dark ? darkC : light }

    var text: Color { pick(.hex(0x24211E), .hex(0xF2EEE9)) }
    var secondary: Color { text.opacity(0.55) }
    var tertiary: Color { text.opacity(0.45) }
    var muted: Color { text.opacity(0.7) }

    var pillBG: Color { pick(.black.opacity(0.06), .white.opacity(0.08)) }
    var cardBG: Color { pick(.white.opacity(0.5), .white.opacity(0.06)) }
    var logBG: Color { pick(.white.opacity(0.42), .white.opacity(0.06)) }
    var sshBG: Color { pick(.black.opacity(0.05), .black.opacity(0.22)) }
    var copyBG: Color { pick(.white.opacity(0.8), .white.opacity(0.14)) }
    var toggleBG: Color { pick(.black.opacity(0.07), .white.opacity(0.10)) }
    var ghostHover: Color { pick(.black.opacity(0.06), .white.opacity(0.08)) }
    var primaryBG: Color { pick(.hex(0x24211E), .hex(0xF2EEE9)) }
    var primaryText: Color { pick(.hex(0xFAF8F5), .hex(0x24211E)) }

    var track: Color { pick(.black.opacity(0.07), .white.opacity(0.10)) }
    var fill: Color { pick(.hex(0x2F8C78), .hex(0x5CC4A8)) }

    var dotRunning: Color { pick(.hex(0x2F9C84), .hex(0x5CC4A8)) }
    var dotSuccess: Color { pick(.hex(0x2A9A66), .hex(0x5FD39A)) }
    var dotStopped: Color { pick(.hex(0xA09890), .hex(0x7D766E)) }
    var dotFailed: Color { pick(.hex(0xC0533F), .hex(0xF2A397)) }

    var successBG: Color {
        pick(
            Color(red: 52 / 255, green: 168 / 255, blue: 120 / 255).opacity(0.16),
            Color(red: 80 / 255, green: 200 / 255, blue: 150 / 255).opacity(0.16))
    }
    var successText: Color { pick(.hex(0x17583C), .hex(0xA6E6C6)) }
    var failBG: Color {
        pick(
            Color(red: 200 / 255, green: 80 / 255, blue: 60 / 255).opacity(0.13),
            Color(red: 230 / 255, green: 100 / 255, blue: 80 / 255).opacity(0.18))
    }
    var failText: Color { pick(.hex(0x8F3329), .hex(0xF2A397)) }

    // 경고(주황) 카드: 원격 러너 연결 끊김 (시안 7c)
    var warnBG: Color {
        pick(
            Color(red: 220 / 255, green: 150 / 255, blue: 40 / 255).opacity(0.14),
            Color(red: 220 / 255, green: 150 / 255, blue: 40 / 255).opacity(0.18))
    }
    var warnText: Color { pick(.hex(0x6E4810), .hex(0xF0C674)) }
    /// 강조 글자(러너 카드 "변경 ›", "+ 원격 러너 추가")
    var accent: Color { pick(.hex(0x2F7A6A), .hex(0x5CC4A8)) }
    var rowSelectedBG: Color { pick(.white.opacity(0.55), .white.opacity(0.08)) }
    var fieldBG: Color { pick(.white.opacity(0.7), .white.opacity(0.06)) }
    var hairline: Color { pick(.black.opacity(0.12), .white.opacity(0.12)) }

    /// 로그 상태 코드 뱃지 색 (글자, 배경)
    func code(_ code: String) -> (Color, Color) {
        switch code {
        case "200":
            return (
                successText,
                pick(
                    Color(red: 52 / 255, green: 168 / 255, blue: 120 / 255).opacity(0.18),
                    Color(red: 80 / 255, green: 200 / 255, blue: 150 / 255).opacity(0.18))
            )
        case "429", "401":
            return (
                pick(.hex(0x8A5A12), .hex(0xF0C674)),
                Color(red: 220 / 255, green: 150 / 255, blue: 40 / 255).opacity(dark ? 0.2 : 0.18)
            )
        default:
            return (failText, failBG)
        }
    }

    func dot(for phase: Phase) -> Color {
        switch phase {
        case .running, .preparing: return dotRunning
        case .success: return dotSuccess
        case .failed: return dotFailed
        case .idle, .paused: return dotStopped
        }
    }
}

extension Color {
    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

enum Fmt {
    static func clock(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }

    static func clockShort(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        let h = s / 3600
        let m = (s / 60) % 60
        if h > 0 { return "\(h)시간 \(m)분" }
        if m > 0 { return "\(m)분" }
        return "\(s)초"
    }

    static func hm(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    static let regionNames: [String: String] = [
        "ap-chuncheon-1": "춘천", "ap-seoul-1": "서울",
        "ap-singapore-1": "싱가포르", "ap-singapore-2": "싱가포르 2",
        "ap-tokyo-1": "도쿄", "ap-osaka-1": "오사카",
        "us-ashburn-1": "애슈번", "us-phoenix-1": "피닉스", "us-sanjose-1": "산호세",
        "eu-frankfurt-1": "프랑크푸르트", "uk-london-1": "런던",
    ]

    static func location(_ c: EngineConfig) -> String {
        guard !c.region.isEmpty else { return "준비 중" }
        let name = regionNames[c.region] ?? c.region
        let ad = c.ad.split(separator: "-").suffix(2).joined(separator: "-")  // ...-AD-1 → AD-1
        return ad.isEmpty ? name : "\(name) · \(ad)"
    }

    static func spec(_ c: EngineConfig) -> String {
        // AMD Micro 는 고정 사양: 서버 목록과 같은 표기로 (엔진은 OCPUS=1 로 알려 주지만 실제로는 1/8코어)
        if c.shape == SearchTarget.microShape { return "AMD Micro · 1/8코어 · 1GB" }
        let arch = c.shape.contains("A1") ? "ARM" : c.shape.contains("E2") ? "AMD" : c.shape
        return "\(arch) · \(Int(c.ocpus))코어 · \(Int(c.memory))GB"
    }
}
