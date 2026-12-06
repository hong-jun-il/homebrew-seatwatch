import AppKit

/// 앱 아이콘 (시안 "Seatwatch Icon" 의 앱 아이콘 칸: 어두운 둥근 사각형 + 청록 구름 외곽선).
/// 개발용: SEATWATCH_RENDER_ICON=<폴더> 로 실행하면 AppIcon.iconset 의 PNG 들을 만든다 → iconutil 로 .icns.
@MainActor
enum AppIcon {
    static func renderIconset(to dir: String) {
        let set = URL(fileURLWithPath: dir).appendingPathComponent("AppIcon.iconset")
        try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                write(px: px, to: set.appendingPathComponent(name))
            }
        }
        print("iconset written to \(set.path)")
    }

    private static func write(px: Int, to url: URL) {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = NSSize(width: px, height: px)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(in: CGFloat(px))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// macOS 아이콘 격자: 1024 캔버스에 824 크기 본체, 모서리 반지름 약 185 (비율로 계산)
    static func draw(in size: CGFloat) {
        let k = size / 1024
        let body = NSRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k)
        let shape = NSBezierPath(roundedRect: body, xRadius: 185 * k, yRadius: 185 * k)

        // 바닥 그림자
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowOffset = NSSize(width: 0, height: -12 * k)
        shadow.shadowBlurRadius = 24 * k
        shadow.set()
        NSColor(red: 0x24 / 255, green: 0x21 / 255, blue: 0x1E / 255, alpha: 1).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        // 위가 살짝 밝은 그라데이션 + 가장자리 얇은 하이라이트 (시안의 inset 0.5px 흰 선)
        NSGradient(starting: NSColor(white: 1, alpha: 0.06), ending: NSColor(white: 1, alpha: 0))?.draw(in: shape, angle: -90)
        NSColor(white: 1, alpha: 0.12).setStroke()
        let rim = NSBezierPath(roundedRect: body.insetBy(dx: 2 * k, dy: 2 * k), xRadius: 183 * k, yRadius: 183 * k)
        rim.lineWidth = max(1, 3 * k)
        rim.stroke()

        // 구름: 시안에서 88pt 상자에 52pt (약 59%) · 선 1.6 (18 단위)
        let cloud = SVGPath.parse(MenuBarIcon.cloudSVG)
        let unit = body.width * 0.59 / 18
        // 18 단위 좌표(y 아래로)를 본체 가운데로. 구름은 대략 x 1.5~16.4, y 3.9~14.25 를 차지한다
        let t = NSAffineTransform()
        let cx = (1.55 + 16.35) / 2, cy = (3.9 + 14.25) / 2
        t.translateX(by: body.midX, yBy: body.midY)
        t.scaleX(by: unit, yBy: -unit) // y 뒤집기 (SVG 는 아래로, AppKit 은 위로)
        t.translateX(by: -cx, yBy: -cy)
        cloud.transform(using: t as AffineTransform)
        cloud.lineWidth = 1.6 * unit
        cloud.lineJoinStyle = .round
        cloud.lineCapStyle = .round
        NSColor(red: 0x5C / 255, green: 0xC4 / 255, blue: 0xA8 / 255, alpha: 1).setStroke()
        cloud.stroke()
    }
}
