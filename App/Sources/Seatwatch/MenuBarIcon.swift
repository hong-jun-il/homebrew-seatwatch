import AppKit

/// 메뉴 막대 아이콘: 시안 "Seatwatch Icon" 6a "차오르는 구름".
/// 타이머 숫자 대신 구름 하나로 상태를 보여 준다.
///  - 찾는 중: 다음 요청까지 기다린 만큼 구름 안이 아래→위로 옅게(40%) 차오르고, 요청을 보내면 비워진다
///  - 일시정지: 채움 높이는 그대로, 아이콘 전체 불투명도 40%
///  - 확보됨: 구름을 꽉 채우고(불투명) 가운데 작은 원은 뚫어 둔다
/// 18×18pt 템플릿 이미지라 라이트/다크·강조 색은 시스템이 알아서 입힌다.
enum MenuBarIcon {
    /// 채움 단계 수. 단계가 바뀔 때만 이미지를 바꾼다 (매 프레임 다시 그리지 않음)
    static let steps = 12

    enum Kind: Hashable {
        case searching(step: Int)
        case paused(step: Int)
        case secured
        case disconnected  // 원격 러너와 연결이 끊김: 점선 외곽선만 (시안 7c)
    }

    /// 시안의 SVG 좌표계(18×18, y 아래로) 그대로 쓴 구름 외곽선
    static let cloudSVG = "M5.25 14.25h7.5a3.25 3.25 0 0 0 .35-6.48A4.5 4.5 0 0 0 4.5 8.4a2.95 2.95 0 0 0 .75 5.85z"
    private static let cloud = SVGPath.parse(cloudSVG)
    private static let lineWidth: CGFloat = 1.5
    private static let fillAlpha: CGFloat = 0.4
    private static let pausedAlpha: CGFloat = 0.4

    /// 채움 윗변 y (시안의 lvl: 14.25 − 비율 × 11.2)
    static func fillTop(step: Int) -> CGFloat {
        14.25 - CGFloat(min(max(step, 0), steps)) / CGFloat(steps) * 11.2
    }

    /// 진행 비율(0…1)을 12단계로 나눈다. 0 이면 비어 있고 12 면 가득.
    static func step(for progress: Double) -> Int {
        Int((min(max(progress, 0), 1) * Double(steps)).rounded(.down))
    }

    private struct CacheKey: Hashable {
        let kind: Kind
        let badge: Bool
    }
    private static var cache: [CacheKey: NSImage] = [:]

    /// badge: 새 버전이 있을 때 오른쪽 위에 붙는 점 (시안 6a). 템플릿 이미지라 메뉴 막대 글자색과 같은 색이다.
    static func image(_ kind: Kind, badge: Bool = false) -> NSImage {
        let key = CacheKey(kind: kind, badge: badge)
        if let img = cache[key] { return img }
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            draw(kind)
            if badge { drawBadge() }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription =
            switch kind {
            case .searching: "Seatwatch: 자리 찾는 중"
            case .paused: "Seatwatch: 일시정지"
            case .secured: "Seatwatch: 서버 확보함"
            case .disconnected: "Seatwatch: 러너 연결 끊김"
            }
        if badge, let d = img.accessibilityDescription { img.accessibilityDescription = d + " · 새 버전 있음" }
        cache[key] = img
        return img
    }

    /// 점 둘레를 투명하게 비워 구름 선과 겹쳐도 점이 또렷하게 보이게 한다
    private static func drawBadge() {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let c = CGPoint(x: 15.2, y: 3.6)
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: CGRect(x: c.x - 3.6, y: c.y - 3.6, width: 7.2, height: 7.2))
        ctx.restoreGState()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillEllipse(in: CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5))
    }

    private static func draw(_ kind: Kind) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let ink = NSColor.black  // 템플릿 이미지는 알파만 쓰인다

        if case .paused = kind {
            ctx.setAlpha(pausedAlpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)  // 채움·선을 한 덩어리로 흐리게
        }
        defer { if case .paused = kind { ctx.endTransparencyLayer() } }

        switch kind {
        case .searching(let step), .paused(let step):
            if step > 0 {
                // 채움 = 구름 path 로 잘라 낸 사각형. 높이로 진행을 보여 준다
                NSGraphicsContext.saveGraphicsState()
                cloud.addClip()
                ink.withAlphaComponent(fillAlpha).setFill()
                let top = fillTop(step: step)
                NSRect(x: 0, y: top, width: 18, height: 18 - top).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            stroke(cloud, ink)
        case .disconnected:
            let p = cloud.copy() as! NSBezierPath
            p.lineWidth = lineWidth
            p.lineJoinStyle = .round
            p.setLineDash([2, 2], count: 2, phase: 0)
            ink.setStroke()
            p.stroke()
        case .secured:
            // 꽉 찬 구름 + 가운데 원은 뚫린 구멍 (even-odd)
            let solid = cloud.copy() as! NSBezierPath
            solid.append(NSBezierPath(ovalIn: NSRect(x: 9 - 1.4, y: 10.6 - 1.4, width: 2.8, height: 2.8)))
            solid.windingRule = .evenOdd
            ink.setFill()
            solid.fill()
            stroke(cloud, ink)
        }
    }

    private static func stroke(_ path: NSBezierPath, _ color: NSColor) {
        let p = path.copy() as! NSBezierPath
        p.lineWidth = lineWidth
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        color.setStroke()
        p.stroke()
    }
}

/// 시안의 SVG path 문자열을 NSBezierPath 로 옮긴다. 아이콘에 쓰는 명령(M L H V A Z, 대·소문자)만 지원.
enum SVGPath {
    static func parse(_ d: String) -> NSBezierPath {
        let path = NSBezierPath()
        var tokens = tokenize(d)[...]
        var cur = CGPoint.zero
        var start = CGPoint.zero
        var cmd: Character = "M"

        func num() -> CGFloat {
            guard case .number(let v)? = tokens.first else { return 0 }
            tokens.removeFirst()
            return v
        }

        while let t = tokens.first {
            if case .command(let c) = t {
                cmd = c
                tokens.removeFirst()
            }
            let rel = cmd.isLowercase
            switch cmd.uppercased().first! {
            case "M":
                let p = CGPoint(x: num(), y: num())
                cur = rel ? CGPoint(x: cur.x + p.x, y: cur.y + p.y) : p
                start = cur
                path.move(to: cur)
                cmd = rel ? "l" : "L"  // M 뒤에 이어지는 좌표는 선
            case "L":
                let p = CGPoint(x: num(), y: num())
                cur = rel ? CGPoint(x: cur.x + p.x, y: cur.y + p.y) : p
                path.line(to: cur)
            case "H":
                let x = num()
                cur.x = rel ? cur.x + x : x
                path.line(to: cur)
            case "V":
                let y = num()
                cur.y = rel ? cur.y + y : y
                path.line(to: cur)
            case "A":
                let rx = num()
                let ry = num()
                let rot = num()
                let large = num() != 0
                let sweep = num() != 0
                var end = CGPoint(x: num(), y: num())
                if rel { end = CGPoint(x: cur.x + end.x, y: cur.y + end.y) }
                appendArc(path, from: cur, to: end, rx: rx, ry: ry, rotation: rot, largeArc: large, sweep: sweep)
                cur = end
            case "Z":
                path.close()
                cur = start
                continue
            default:
                tokens.removeFirst()  // 모르는 명령은 건너뛴다
                continue
            }
            // 숫자가 더 남아 있으면 같은 명령을 되풀이한다 (SVG 의 암묵적 반복)
        }
        return path
    }

    private enum Token {
        case command(Character)
        case number(CGFloat)
    }

    private static func tokenize(_ d: String) -> [Token] {
        var out: [Token] = []
        var buf = ""
        func flush() {
            if let v = Double(buf) { out.append(.number(CGFloat(v))) }
            buf = ""
        }
        for ch in d {
            if ch.isLetter && ch != "e" && ch != "E" {
                flush()
                out.append(.command(ch))
            } else if ch == "-" && !buf.isEmpty && !buf.hasSuffix("e") && !buf.hasSuffix("E") {
                flush()
                buf = "-"
            } else if ch == "." && buf.contains(".") {
                flush()  // ".35.5" 처럼 붙은 숫자
                buf = "."
            } else if ch == " " || ch == "," {
                flush()
            } else {
                buf.append(ch)
            }
        }
        flush()
        return out
    }

    /// SVG 타원호(끝점 표기)를 3차 베지어로 근사한다 (SVG 1.1 부록 F.6.5 의 중심 표기 변환).
    private static func appendArc(
        _ path: NSBezierPath, from p0: CGPoint, to p1: CGPoint,
        rx rxIn: CGFloat, ry ryIn: CGFloat, rotation deg: CGFloat,
        largeArc: Bool, sweep: Bool
    ) {
        var rx = abs(rxIn)
        var ry = abs(ryIn)
        if rx == 0 || ry == 0 || p0 == p1 {
            path.line(to: p1)
            return
        }
        let phi = deg * .pi / 180
        let cosP = cos(phi)
        let sinP = sin(phi)
        let dx = (p0.x - p1.x) / 2
        let dy = (p0.y - p1.y) / 2
        let x1 = cosP * dx + sinP * dy
        let y1 = -sinP * dx + cosP * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 {
            rx *= sqrt(lambda)
            ry *= sqrt(lambda)
        }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = sqrt(max(0, num / den))
        if largeArc == sweep { coef = -coef }
        let cx1 = coef * rx * y1 / ry
        let cy1 = -coef * ry * x1 / rx
        let cx = cosP * cx1 - sinP * cy1 + (p0.x + p1.x) / 2
        let cy = sinP * cx1 + cosP * cy1 + (p0.y + p1.y) / 2

        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }

        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let k = 4.0 / 3.0 * tan(step / 4)
        func point(_ t: CGFloat) -> CGPoint {
            CGPoint(
                x: cx + rx * cos(t) * cosP - ry * sin(t) * sinP,
                y: cy + rx * cos(t) * sinP + ry * sin(t) * cosP)
        }
        func deriv(_ t: CGFloat) -> CGPoint {
            CGPoint(
                x: -rx * sin(t) * cosP - ry * cos(t) * sinP,
                y: -rx * sin(t) * sinP + ry * cos(t) * cosP)
        }
        var t = theta1
        for i in 0..<segments {
            let t2 = t + step
            let a = point(t)
            let b = point(t2)
            let da = deriv(t)
            let db = deriv(t2)
            let c1 = CGPoint(x: a.x + k * da.x, y: a.y + k * da.y)
            let c2 = CGPoint(x: b.x - k * db.x, y: b.y - k * db.y)
            path.curve(to: i == segments - 1 ? p1 : b, controlPoint1: c1, controlPoint2: c2)
            t = t2
        }
    }
}
