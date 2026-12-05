import AppKit
import SwiftUI

/// 개발용: SEATWATCH_SNAPSHOT=<폴더> 로 실행하면 팝오버의 각 상태를 라이트/다크 PNG 로 저장하고 종료한다.
/// 실제 창의 반투명 재질 대신 단색 배경 위에 그린다.
@MainActor
enum Snapshot {
    static func run(to dir: String) {
        let engine = EngineController.shared
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for kind in ["running", "success", "failed", "preparing"] {
            engine.loadPreview(kind)
            for scheme in [ColorScheme.light, .dark] {
                let bg = scheme == .dark ? Color(red: 0.17, green: 0.16, blue: 0.15) : Color(red: 0.96, green: 0.95, blue: 0.93)
                let view = PopoverView()
                    .environment(engine)
                    .environment(\.colorScheme, scheme)
                    .background(bg)
                write(view, to: "\(dir)/\(kind)-\(scheme == .dark ? "dark" : "light").png")
            }
        }
        // 설정 화면: Form 은 AppKit 컨트롤이라 ImageRenderer 로는 안 그려져서 실제 뷰로 그린다
        engine.loadPreview("running")
        for dark in [false, true] {
            writeHosted(PopoverView(startInSettings: true).environment(engine),
                        dark: dark, to: "\(dir)/settings-\(dark ? "dark" : "light").png")
        }
        writeMenuBarIcons(to: "\(dir)/menubar-icons.png")
        print("snapshots written to \(dir)")
    }

    /// 메뉴 막대 구름 아이콘: 찾는 중 0·3·6·9·12단계, 일시정지(6단계), 확보됨을
    /// 실제 크기(18pt)와 8배 확대로, 라이트(검은 잉크)·다크(흰 잉크) 메뉴 막대 위에 그린다.
    private static func writeMenuBarIcons(to path: String) {
        let kinds: [MenuBarIcon.Kind] = [.searching(step: 0), .searching(step: 3), .searching(step: 6),
                                         .searching(step: 9), .searching(step: 12), .paused(step: 6), .secured]
        let big: CGFloat = 8, cell: CGFloat = 18 * big + 24, small: CGFloat = 18
        let w = cell * CGFloat(kinds.count), h = (cell + small + 16) * 2
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for (row, dark) in [false, true].enumerated() {
            let y0 = h - CGFloat(row + 1) * (cell + small + 16)
            (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(x: 0, y: y0, width: w, height: cell + small + 16).fill()
            let ink = dark ? NSColor.white : NSColor.black
            for (i, kind) in kinds.enumerated() {
                let x = CGFloat(i) * cell + 12
                tinted(MenuBarIcon.image(kind), ink).draw(in: NSRect(x: x, y: y0 + small + 16, width: 18 * big, height: 18 * big))
                tinted(MenuBarIcon.image(kind), ink).draw(in: NSRect(x: x + (18 * big - small) / 2, y: y0 + 6, width: small, height: small))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// 템플릿 이미지를 메뉴 막대처럼 한 가지 색으로 칠한다 (알파만 살림)
    private static func tinted(_ img: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: img.size, flipped: false) { rect in
            img.draw(in: rect)
            color.set()
            rect.fill(using: .sourceIn)
            return true
        }
    }

    private static func writeHosted<V: View>(_ view: V, dark: Bool, to path: String) {
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.backgroundColor = dark ? NSColor(red: 0.17, green: 0.16, blue: 0.15, alpha: 1)
                                      : NSColor(red: 0.96, green: 0.95, blue: 0.93, alpha: 1)
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3)) // 레이아웃·렌더 한 박자
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    private static func write<V: View>(_ view: V, to path: String) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage else { print("render failed: \(path)"); return }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }
}
