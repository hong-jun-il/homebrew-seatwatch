import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// 개발용: SEATWATCH_DEMO=<폴더> 로 실행하면 README 용 GIF 를 가짜 데이터로 만든다 (계정·서버에 접속하지 않음).
/// - runner.gif: 원격 러너 추가 → 서버에 설치 → 러너 고르기 → 원격에서 찾는 중
/// - found.gif: 찾는 중 → 서버 확보
@MainActor
enum Demo {
    private struct Frame {
        let image: CGImage
        let seconds: Double
        /// 이 장면에서 커서가 갈 곳 (장면 이미지의 픽셀 좌표, 왼쪽 위 기준). nil 이면 그 자리에 둔다.
        var cursor: CGPoint? = nil
        /// 커서가 도착한 뒤 누르는지 (다음 장면은 누른 결과)
        var click = false
    }

    /// 장면을 하나씩 그려 모으는 도구. 첫 번째는 크기만 재고, 두 번째에 가장 큰 크기 바탕으로 다시 그린다.
    @MainActor private final class Reel {
        let canvas: CGSize?
        var frames: [Frame] = []
        var maxSize = CGSize.zero
        init(canvas: CGSize?) { self.canvas = canvas }

        func add<V: View>(_ v: V, _ seconds: Double, cursor: CGPoint? = nil, click: Bool = false) {
            let engine = EngineController.shared
            let file = NSTemporaryDirectory() + "seatwatch-demo-\(UUID().uuidString).png"
            Snapshot.writeHosted(v.environment(engine), dark: false, to: file, canvas: canvas)
            defer { try? FileManager.default.removeItem(atPath: file) }
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: file) as CFURL, nil),
                let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                let rep = NSImage(contentsOfFile: file)
            else { return }
            // 커서 좌표는 바탕 없이 찍은 장면(팝오버 320pt + 좌우 여백 36pt, 2배 픽셀) 기준이라,
            // 넓힌 바탕 가운데로 카드가 옮겨간 만큼 밀어 준다
            let shift = canvas.map { ($0.width - (320 + 72)) } ?? 0
            let moved = cursor.map { CGPoint(x: $0.x + shift, y: $0.y) }
            frames.append(Frame(image: img, seconds: seconds, cursor: moved, click: click))
            maxSize = CGSize(width: max(maxSize.width, rep.size.width), height: max(maxSize.height, rep.size.height))
        }
    }

    static func run(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        AppSettings.accountVerified = true
        let savedRunners = Runners.list
        let savedActive = AppSettings.remoteHost
        // 장면마다 가장 큰 크기에 맞춰 GIF 하나씩 (카드가 꽉 차게 보이도록 바탕은 최소로)
        for (name, scene) in [("runner", runnerScene), ("found", foundScene)] as [(String, (Reel) -> Void)] {
            let measure = Reel(canvas: nil)
            scene(measure)
            let reel = Reel(canvas: measure.maxSize)
            scene(reel)
            writeGIF(reel.frames, to: "\(dir)/\(name).gif")
        }
        Runners.list = savedRunners
        Runners.setActive(savedRunners.first { $0.host == savedActive })
        print("demo written to \(dir)")
    }

    /// 원격 러너 추가 → 서버에 설치 → 러너 고르기 → 원격에서 찾는 중
    private static func runnerScene(_ r: Reel) {
        let engine = EngineController.shared
        let p = Palette(.light)
        let sample = RemoteRunner(name: "홈서버", host: "ubuntu@198.51.100.7", key: "~/.ssh/id_ed25519")
        Runners.list = []
        Runners.setActive(nil)
        Fleet.shared.loadPreview(empty: true)
        engine.loadPreview("running")
        engine.previewTarget(.arm)
        r.add(RunnerPanel(p: p, onBack: {}, onAdd: {}).frame(width: 320), 0.6, cursor: CGPoint(x: 230, y: 375), click: true)

        let inst = RunnerInstaller()
        func panel(_ test: Runners.TestResult = .idle) -> some View {
            AddRunnerPanel(
                p: p, onBack: {}, onAdded: {}, name: sample.name, host: sample.host, key: sample.key, test: test,
                installer: inst
            ).frame(width: 320)
        }
        r.add(panel(), 0.6, cursor: CGPoint(x: 410, y: 727), click: true)
        typealias S = OracleSetup.Step
        let done: [RunnerInstaller.StepID: S] = [
            .connect: S(state: .done, msg: "ubuntu · Ubuntu · ARM64"),
            .engine: S(state: .done, msg: "Seatwatch 엔진 · ARM64용"),
            .keys: S(state: .done, msg: "서버 만들기 전용 키 · a1-free 2코어 · 12GB · 110초 간격"),
            .service: S(state: .done, msg: "등록됨 · 이 러너를 고르면 시작해요"),
        ]
        // RunnerInstaller.run 이 실제로 띄우는 문구와 같게
        let running: [RunnerInstaller.StepID: String] = [
            .connect: "접속하는 중…", .engine: "복사하는 중… (8MB)",
            .keys: "복사하는 중…", .service: "등록하는 중…",
        ]
        let ids = RunnerInstaller.StepID.allCases
        inst.phase = .running
        for (i, _) in ids.enumerated() {
            inst.steps = [:]
            for (j, id) in ids.enumerated() {
                inst.steps[id] = j < i ? done[id]! : j == i ? S(state: .running, msg: running[id]!) : S()
            }
            r.add(panel(), 0.9)
        }
        inst.steps = done
        inst.phase = .finished(ok: true, msg: "설치했어요")
        r.add(panel(.ok("연결됨 · 엔진 멈춤 · 응답 42ms")), 1.0, cursor: CGPoint(x: 483, y: 999), click: true)

        // 추가한 뒤 목록: 홈서버를 골라 완료
        Runners.list = [sample]
        Runners.setActive(nil)
        r.add(RunnerPanel(p: p, onBack: {}, onAdd: {}).frame(width: 320), 0.4, cursor: CGPoint(x: 300, y: 387), click: true)
        r.add(
            RunnerPanel(p: p, onBack: {}, onAdd: {}, selected: sample.host).frame(width: 320), 0.4,
            cursor: CGPoint(x: 391, y: 679), click: true)
        Runners.setActive(sample)
        engine.loadPreview("remote")
        engine.previewTarget(.arm)
        r.add(PopoverView(), 3)
    }

    /// 찾는 중 → 서버 확보
    private static func foundScene(_ r: Reel) {
        let engine = EngineController.shared
        Runners.list = []
        Runners.setActive(nil)
        Fleet.shared.loadPreview(empty: true)
        engine.previewTarget(.arm)
        engine.loadPreview("running")
        r.add(PopoverView(), 1.2)
        for k in 1...3 {
            engine.attempts += 1
            engine.logs.insert(LogEntry(time: Date(), code: "500", msg: "Out of host capacity"), at: 0)
            r.add(PopoverView(), k == 3 ? 0.6 : 0.8)
        }
        // 확보 화면의 "N번째 시도"를 앞 장면의 시도 수에 이어 맞춘다
        let caughtAt = engine.attempts + 1
        engine.loadPreview("success")
        engine.attempts = caughtAt
        engine.successAttempt = caughtAt
        Fleet.shared.loadPreview()
        r.add(PopoverView(), 3.5)
    }

    private static func writeGIF(_ frames: [Frame], to path: String) {
        guard let first = frames.first else { return }
        // README 에서 가볍게: 가로 900px 이하
        let scale = min(1.0, 900.0 / Double(first.image.width))
        let ow = Int(Double(first.image.width) * scale)
        let oh = Int(Double(first.image.height) * scale)
        var out: [(CGImage, Double)] = []
        let arrow = frames.contains { $0.cursor != nil } ? cursorImage() : nil  // 누를 게 없는 GIF 엔 커서를 그리지 않는다
        var pos = CGPoint(x: Double(first.image.width) * 0.75, y: Double(first.image.height) * 0.55)
        func emit(_ img: CGImage, _ at: CGPoint, _ seconds: Double, ring: Double = 0) {
            guard
                let ctx = CGContext(
                    data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return }
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: ow, height: oh))
            // 좌표: 픽셀(왼쪽 위 기준) → 출력 크기·CG(왼쪽 아래 기준)
            let x = at.x * scale
            let y = Double(oh) - at.y * scale
            if ring > 0 {
                let r = 22 * scale * ring
                ctx.setFillColor(NSColor.black.withAlphaComponent(0.18).cgColor)
                ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
            if let arrow {
                // 화살표 끝(왼쪽 위)이 가리키는 점. 이미지가 2배라 커서도 2배로
                let w = Double(arrow.width) * scale
                let h = Double(arrow.height) * scale
                ctx.draw(arrow, in: CGRect(x: x - 9 * scale, y: y - h + 9 * scale, width: w, height: h))
            }
            if let img = ctx.makeImage() { out.append((img, seconds)) }
        }
        for f in frames {
            if let target = f.cursor {
                // 상용 데모 툴처럼: 잠깐 머문 뒤 약 1초에 걸쳐 살짝 휘어진 길로 천천히 이동하고,
                // 도착해서 한 박자 쉬었다가 누른다
                emit(f.image, pos, 0.7)
                let dx = target.x - pos.x
                let dy = target.y - pos.y
                let dist = (dx * dx + dy * dy).squareRoot()
                let duration = min(1.3, max(0.7, dist / 500))  // 먼 곳일수록 조금 더 오래
                let steps = Int(duration / 0.04)
                // 이동 방향의 수직으로 거리의 8% 만큼 휘게
                let bend = CGPoint(x: -dy * 0.08, y: dx * 0.08)
                for i in 1...steps {
                    let t = Double(i) / Double(steps)
                    let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2  // ease-in-out (cubic)
                    let arc = 4 * e * (1 - e)
                    emit(f.image, CGPoint(x: pos.x + dx * e + bend.x * arc, y: pos.y + dy * e + bend.y * arc), 0.04)
                }
                pos = target
                if f.click {
                    emit(f.image, pos, 0.3)
                    emit(f.image, pos, 0.08, ring: 0.5)
                    emit(f.image, pos, 0.08, ring: 0.85)
                    emit(f.image, pos, 0.12, ring: 1)
                    emit(f.image, pos, 0.25)
                }
            }
            emit(f.image, pos, f.seconds)
        }
        guard
            let dest = CGImageDestinationCreateWithURL(
                URL(fileURLWithPath: path) as CFURL, UTType.gif.identifier as CFString, out.count, nil)
        else { return }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (img, seconds) in out {
            CGImageDestinationAddImage(
                dest, img, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: seconds]] as CFDictionary)
        }
        CGImageDestinationFinalize(dest)
    }

    /// macOS 화살표 커서를 2배 크기 이미지로 (장면 이미지가 2배라서)
    private static func cursorImage() -> CGImage? {
        let img = NSCursor.arrow.image
        let size = NSSize(width: img.size.width * 2, height: img.size.height * 2)
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}
