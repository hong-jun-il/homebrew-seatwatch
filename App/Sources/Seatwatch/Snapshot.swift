import AppKit
import SwiftUI

/// 개발용: SEATWATCH_SNAPSHOT=<폴더> 로 실행하면 팝오버의 각 상태를 라이트/다크 PNG 로 저장하고 종료한다.
/// 실제 창의 반투명 재질 대신 단색 배경 위에 그린다.
@MainActor
enum Snapshot {
    static func run(to dir: String) {
        let engine = EngineController.shared
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // 메인 화면들은 계정을 연결한 상태로 찍는다 (개발용 설정 도메인이라 설치된 앱과 상관없음)
        AppSettings.accountVerified = true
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
            writeHosted(
                PopoverView(startInSettings: true).environment(engine),
                dark: dark, to: "\(dir)/settings-\(dark ? "dark" : "light").png")
        }
        // 러너 화면 (시안 7a·7b·7c)
        engine.loadPreview("running")
        for (name, screen) in [
            ("runners", PopoverView.Screen.runners), ("add-runner", .addRunner), ("runner-card", .main),
            (
                "edit-runner",
                .editRunner(RemoteRunner(name: "GCP 러너", host: "ubuntu@198.51.100.7", key: NSHomeDirectory() + "/.ssh/oci_ed25519"))
            ),
        ] {
            writeHosted(PopoverView(start: screen).environment(engine), dark: false, to: "\(dir)/\(name)-light.png")
        }
        // 오라클 연결 마법사: 시작 / 진행 중 / 실패
        let setup = OracleSetup.shared
        setup.phase = .idle
        writeHosted(PopoverView(start: .oracleConnect).environment(engine), dark: false, to: "\(dir)/oracle-intro-light.png")
        setup.phase = .running
        setup.steps = [
            .login: .init(state: .done, msg: "로그인했어요"), .region: .init(state: .done, msg: "홈 리전 ap-chuncheon-1"),
            .key: .init(state: .done, msg: "API 키를 등록했어요 (지문 3f:12:8b:c4…)"),
            .profile: .init(state: .done, msg: "~/.oci/config 에 [seatwatch] 프로필을 만들었어요"),
            .network: .init(state: .done, msg: "네트워크를 만들었어요 (VCN·공인 서브넷, 무료)"),
            .verify: .init(state: .running, msg: "키가 적용되기를 기다리고 있어요 (보통 1~10분)"),
        ]
        writeHosted(PopoverView(start: .oracleConnect).environment(engine), dark: false, to: "\(dir)/oracle-progress-light.png")
        setup.steps = [
            .login: .init(state: .done, msg: "로그인했어요"),
            .region: .init(state: .error, msg: "이 계정의 홈 리전은 ap-singapore-2 이에요. 무료 서버는 홈 리전에서만 만들 수 있으니 리전을 바꿔서 다시 시도하세요"),
        ]
        setup.phase = .finished(ok: false, msg: "이 계정의 홈 리전은 ap-singapore-2 이에요. 무료 서버는 홈 리전에서만 만들 수 있으니 리전을 바꿔서 다시 시도하세요")
        writeHosted(PopoverView(start: .oracleConnect).environment(engine), dark: true, to: "\(dir)/oracle-error-dark.png")
        // 시안 9a: 네트워크가 설정 파일 저장보다 먼저
        setup.phase = .running
        setup.steps = [
            .login: .init(state: .done, msg: "로그인했어요"), .region: .init(state: .done, msg: "홈 리전 ap-singapore-2"),
            .user: .init(state: .done, msg: "서버 만들기·조회만 가능"),
            .key: .init(state: .done, msg: "API 키를 등록했어요 (지문 3f:12:8b:c4…)"),
            .network: .init(state: .running, msg: "네트워크(VCN)를 만들고 있어요"),
        ]
        writeHosted(PopoverView(start: .oracleConnect).environment(engine), dark: false, to: "\(dir)/oracle-order-light.png")
        // 시안 9b: 중간 실패 · 저장 안 함, 올린 키도 지움
        setup.steps[.key] = .init(state: .skip, msg: "끝까지 못 가서 올린 키를 지웠어요")
        setup.steps[.network] = .init(state: .error, msg: "네트워크를 만들지 못했어요 · VCN 한도를 넘었어요")
        setup.resultSaved = false
        setup.phase = .finished(ok: false, msg: "네트워크를 만들지 못했어요 · VCN 한도를 넘었어요")
        writeHosted(PopoverView(start: .oracleConnect).environment(engine), dark: false, to: "\(dir)/oracle-failed-light.png")
        // 시안 9d: 키가 맞지 않음
        setup.resultCode = "auth_mismatch"
        setup.phase = .finished(ok: false, msg: "오라클이 이 키를 받아 주지 않아요. 콘솔에서 키를 지웠다면 다시 만들어야 해요")
        writeHosted(PopoverView(start: .oracleConnect).environment(engine), dark: false, to: "\(dir)/oracle-auth-light.png")
        setup.resultCode = ""
        // 시안 9f: 키 자리가 꽉 참
        let day = Date(timeIntervalSince1970: 1_796_500_000)
        setup.phase = .running
        setup.pendingKeys = [
            .init(fingerprint: "a1:07:9e:52:11:3c:8d:aa:01:22:33:44:55:66:77:88", created: day.addingTimeInterval(-86400), inUse: false),
            .init(fingerprint: "5c:e8:31:0d:aa:bb:cc:dd:ee:ff:00:11:22:33:44:55", created: day, inUse: false),
            .init(fingerprint: "3f:12:8b:c4:de:ad:be:ef:00:11:22:33:44:55:66:77", created: day, inUse: true),
        ]
        writeHosted(PopoverView(start: .oracleConnect).environment(engine), dark: false, to: "\(dir)/oracle-keys-light.png")
        setup.pendingKeys = nil
        setup.phase = .idle
        // 원격 러너 추가: 러너 전용 열쇠를 만드는 중
        let rk = OracleSetup.runnerKey
        rk.phase = .running
        rk.steps = [
            .login: .init(state: .done, msg: "로그인했어요"), .user: .init(state: .done, msg: "러너 전용 사용자를 준비했어요 (서버 만들기만 가능, 삭제 불가)"),
            .key: .init(state: .running, msg: "API 키를 만들어 등록하고 있어요"),
        ]
        writeHosted(PopoverView(start: .addRunner).environment(engine), dark: false, to: "\(dir)/add-runner-key-light.png")
        rk.phase = .idle
        engine.loadPreview("disconnected")
        writeHosted(PopoverView().environment(engine), dark: false, to: "\(dir)/disconnected-light.png")
        writeHosted(PopoverView().environment(engine), dark: true, to: "\(dir)/disconnected-dark.png")
        // 서버 목록 (시안 2a·2b): ARM 확보함 + Micro 찾는 중 + 빈 Micro
        let fleet = Fleet.shared
        fleet.loadPreview()
        engine.loadPreview("running")
        engine.previewTarget(SearchTarget(kind: .micro, name: "amd-micro-1"))
        // 위쪽 "스펙"도 찾는 대상(AMD Micro)과 맞춘다 (실제 앱은 엔진이 알려 주는 값)
        engine.config.shape = SearchTarget.microShape
        engine.config.ocpus = 1
        engine.config.memory = 1
        engine.config.name = "amd-micro-1"
        writeHosted(PopoverView().environment(engine), dark: false, to: "\(dir)/servers-light.png")
        writeHosted(PopoverView().environment(engine), dark: true, to: "\(dir)/servers-dark.png")
        // 시안 7a·7b: 러너 엔진을 바꾸는 중 / 바꾸지 못함
        let savedRunners = Runners.list
        let savedActive = AppSettings.remoteHost
        let sample = RemoteRunner(name: "GCP 러너", host: "ubuntu@198.51.100.7", key: "~/.ssh/oci_ed25519")
        Runners.list = [sample]
        Runners.setActive(sample)
        RunnerUpdater.shared.preview(.updating)
        writeHosted(PopoverView().environment(engine), dark: false, to: "\(dir)/runner-updating-light.png")
        RunnerUpdater.shared.preview(.failed)
        writeHosted(PopoverView().environment(engine), dark: false, to: "\(dir)/runner-update-failed-light.png")
        RunnerUpdater.shared.preview(.idle)
        Runners.list = savedRunners
        Runners.setActive(savedRunners.first { $0.host == savedActive })
        // 새 버전 알림 (시안 6a) · 지난 업데이트 실패
        let updater = Updater.shared
        updater.preview(latest: "9.9.9")
        writeHosted(PopoverView().environment(engine), dark: false, to: "\(dir)/update-light.png")
        writeHosted(PopoverView().environment(engine), dark: true, to: "\(dir)/update-dark.png")
        updater.preview(latest: nil, failed: true)
        writeHosted(PopoverView().environment(engine), dark: false, to: "\(dir)/update-failed-light.png")
        updater.preview(latest: nil)
        // 서버 지키기 (시안 8a): 안전(메모리) / 회수 위험(Always Free) / 종량제
        for (name, payg, risk) in [("monitor-safe", false, false), ("monitor-risk", false, true), ("monitor-payg", true, true)] {
            fleet.loadPreview(payg: payg, risk: risk)
            writeHosted(
                PopoverView(start: .monitor("ocid1.instance.preview-a1")).environment(engine), dark: false, to: "\(dir)/\(name)-light.png")
        }
        writeHosted(
            PopoverView(start: .monitor("ocid1.instance.preview-a1")).environment(engine), dark: true, to: "\(dir)/monitor-payg-dark.png")
        // 사양 고르기 (시안 4a ARM · 4b Micro) 와 ARM 나눠 잡기 (시안 4c)
        let armSlot = Fleet.Slot(id: "arm-free", kind: .arm, state: .idle, targetName: "a1-free", capOCPUs: 2, capMemory: 12)
        let microSlot = Fleet.Slot(id: "micro-free-0", kind: .micro, state: .idle, targetName: "amd-micro-1", capOCPUs: 2)
        for (name, slot) in [("setup-arm", armSlot), ("setup-micro", microSlot)] {
            for dark in [false, true] {
                let panel = SlotSetupPanel(p: Palette(dark ? .dark : .light), slot: slot, onCancel: {}, onStart: { _ in })
                    .frame(width: 296).padding(12)
                writeHosted(panel, dark: dark, to: "\(dir)/\(name)-\(dark ? "dark" : "light").png")
            }
        }
        fleet.loadPreview(armSplit: true)
        engine.loadPreview("running")
        engine.previewTarget(SearchTarget(kind: .arm, name: "a1-free-2", ocpus: 1, memory: 6))
        writeHosted(PopoverView().environment(engine), dark: false, to: "\(dir)/servers-split-light.png")
        engine.previewTarget(.arm)
        engine.loadPreview("running")
        // 처음 실행 · 계정 연결 (시안 5a~5d)
        let verified = AppSettings.defaults.object(forKey: "accountVerified")
        AppSettings.accountVerified = false
        engine.loadPreview("idle")
        for dark in [false, true] {
            writeHosted(PopoverView().environment(engine), dark: dark, to: "\(dir)/onboard-5a-\(dark ? "dark" : "light").png")
            writeHosted(
                PopoverView(start: .oracleConnect).environment(engine), dark: dark,
                to: "\(dir)/onboard-5b-\(dark ? "dark" : "light").png")
        }
        AppSettings.accountVerified = true
        fleet.loadPreview()
        for (name, done) in [("onboard-5c-checking", 2), ("onboard-5c-done", 4)] {
            writeHosted(
                OracleVerifyPanel(p: Palette(.light), onBack: {}, onDone: {}, previewDone: done).frame(width: 320)
                    .environment(engine), dark: false, to: "\(dir)/\(name)-light.png")
        }
        AppSettings.showConnectedBanner = true
        writeHosted(PopoverView().environment(engine), dark: false, to: "\(dir)/onboard-5d-light.png")
        AppSettings.showConnectedBanner = false
        AppSettings.defaults.set(verified, forKey: "accountVerified")
        writeMenuBarIcons(to: "\(dir)/menubar-icons.png")
        print("snapshots written to \(dir)")
    }

    /// 메뉴 막대 구름 아이콘: 찾는 중 0·3·6·9·12단계, 일시정지(6단계), 확보됨을
    /// 실제 크기(18pt)와 8배 확대로, 라이트(검은 잉크)·다크(흰 잉크) 메뉴 막대 위에 그린다.
    private static func writeMenuBarIcons(to path: String) {
        let kinds: [(MenuBarIcon.Kind, Bool)] = [
            (.searching(step: 0), false), (.searching(step: 3), false), (.searching(step: 6), false),
            (.searching(step: 9), false), (.searching(step: 12), false), (.paused(step: 6), false), (.secured, false),
            (.disconnected, false), (.searching(step: 6), true),
        ]
        let big: CGFloat = 8
        let cell: CGFloat = 18 * big + 24
        let small: CGFloat = 18
        let w = cell * CGFloat(kinds.count)
        let h = (cell + small + 16) * 2
        let scale: CGFloat = 2
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        rep.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for (row, dark) in [false, true].enumerated() {
            let y0 = h - CGFloat(row + 1) * (cell + small + 16)
            (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(x: 0, y: y0, width: w, height: cell + small + 16).fill()
            let ink = dark ? NSColor.white : NSColor.black
            for (i, (kind, badge)) in kinds.enumerated() {
                let x = CGFloat(i) * cell + 12
                let icon = MenuBarIcon.image(kind, badge: badge)
                tinted(icon, ink).draw(in: NSRect(x: x, y: y0 + small + 16, width: 18 * big, height: 18 * big))
                tinted(icon, ink).draw(in: NSRect(x: x + (18 * big - small) / 2, y: y0 + 6, width: small, height: small))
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

    static func writeHosted<V: View>(_ view: V, dark: Bool, to path: String, canvas: CGSize? = nil) {
        // 투명 배경 그대로 찍으면 어디서 보느냐에 따라 이상하게 보여서, 실제 팝오버처럼
        // 데스크톱 그러데이션 위에 둥근 카드로 올려 찍는다 (시안의 배경색과 같은 계열)
        let host = NSHostingView(rootView: SnapshotFrame(dark: dark, canvas: canvas) { view })
        let size = host.fittingSize
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.backgroundColor =
            dark
            ? NSColor(red: 0.17, green: 0.16, blue: 0.15, alpha: 1)
            : NSColor(red: 0.96, green: 0.95, blue: 0.93, alpha: 1)
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))  // 레이아웃·렌더 한 박자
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
        guard let cg = renderer.cgImage else {
            print("render failed: \(path)")
            return
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }
}

/// 스냅샷용 액자: 시안처럼 따뜻한 데스크톱 그러데이션 위에 팝오버 카드(둥근 모서리·그림자)
private struct SnapshotFrame<Content: View>: View {
    let dark: Bool
    /// 정하면 카드는 그대로 두고 바탕만 이 크기로 (GIF 장면 크기를 맞출 때). 카드는 위쪽 가운데.
    var canvas: CGSize? = nil
    @ViewBuilder let content: Content

    var body: some View {
        content
            .background(dark ? Color(red: 0.17, green: 0.16, blue: 0.15) : Color(red: 0.98, green: 0.97, blue: 0.96))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.black.opacity(dark ? 0.5 : 0.14), lineWidth: 0.5))
            .shadow(color: .black.opacity(dark ? 0.45 : 0.2), radius: 24, y: 12)
            .padding(36)
            .frame(width: canvas?.width, height: canvas?.height, alignment: .top)
            .background(desk)
            .environment(\.colorScheme, dark ? .dark : .light)
    }

    private var desk: some View {
        let c: (Color, Color, Color, Color) =
            dark
            ? (.hex(0x6B4A2A), .hex(0x1F4A4A), .hex(0x4A2F2C), .hex(0x1C1A18))
            : (.hex(0xE9C9A0), .hex(0x9CC4C0), .hex(0xD8B3A8), .hex(0xE7E1D8))
        return GeometryReader { g in
            let r = max(g.size.width, g.size.height)
            ZStack {
                c.3
                RadialGradient(colors: [c.0, c.0.opacity(0)], center: UnitPoint(x: 0.8, y: 0.2), startRadius: 0, endRadius: r * 0.55)
                RadialGradient(colors: [c.1, c.1.opacity(0)], center: UnitPoint(x: 0.15, y: 0.75), startRadius: 0, endRadius: r * 0.55)
                RadialGradient(colors: [c.2, c.2.opacity(0)], center: UnitPoint(x: 0.7, y: 0.9), startRadius: 0, endRadius: r * 0.45)
            }
        }
    }
}
