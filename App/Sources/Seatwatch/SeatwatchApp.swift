import AppKit
import SwiftUI

@main
struct SeatwatchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var engine = EngineController.shared

    init() {
        AppSettings.register()
        MainActor.assumeIsolated {
            Runners.migrate()  // 예전에 defaults 로만 켠 원격 러너를 목록에 올림
            CleanupKit.refresh(Runners.list)  // brew uninstall --zap 때 쓸 정리 도구를 앱 바깥에 둔다
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView().environment(engine)
                // 메뉴 막대 전용 앱은 팝오버를 열어도 "활성 앱"이 아니라서, macOS 가 커서 변경(손가락 커서)을 무시한다.
                // 팝오버가 열릴 때 앱을 활성화해 버튼 위 손가락 커서가 실제로 보이게 한다.
                .onAppear {
                    NSApp.activate()
                    Updater.shared.checkIfStale()
                }
        } label: {
            MenuBarLabel(engine: engine)
        }
        .menuBarExtraStyle(.window)
        // 설정은 별도 창 없이 팝오버 안에서 연다 (PopoverView → SettingsPanel)
    }
}

/// 메뉴 막대에 보이는 부분: 구름 아이콘 하나 (시안 6a "차오르는 구름").
/// engine.menuIcon 만 읽어서, 12단계 중 단계가 바뀔 때만 다시 그려진다.
struct MenuBarLabel: View {
    let engine: EngineController

    var body: some View {
        // 새 버전이 있으면 구름 오른쪽 위에 작은 점 (시안 6a)
        let img = MenuBarIcon.image(engine.menuIcon, badge: Updater.shared.available)
        Image(nsImage: img)
            .accessibilityLabel(img.accessibilityDescription ?? "Seatwatch")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var previewWindows: [NSWindow] = []
    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)  // Dock 아이콘 없이 메뉴 막대에만
        LoginItem.enableOnFirstLaunch()  // 기본으로 로그인 시 자동 실행
        FirstLaunch.openPopoverOnce()  // 처음 실행하면 팝오버를 펼쳐서 어디 있는지 보여 준다
        // `kill` / 로그아웃으로 종료될 때도 엔진을 같이 끈다 (안 그러면 엔진이 고아로 남는다)
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler {
            MainActor.assumeIsolated { EngineController.shared.shutdown() }
            exit(0)
        }
        src.resume()
        sigterm = src
        MainActor.assumeIsolated {
            // 개발용: SEATWATCH_TEST_INSTALL=user@host 면 원격 러너 원클릭 설치만 돌리고 단계별 결과를 출력한 뒤 끝낸다
            if let host = ProcessInfo.processInfo.environment["SEATWATCH_TEST_INSTALL"] {
                let inst = RunnerInstaller()
                inst.install(host: host, key: AppSettings.remoteKey)
                Task { @MainActor in
                    while inst.phase == .running { try? await Task.sleep(for: .milliseconds(300)) }
                    for id in RunnerInstaller.StepID.allCases {
                        let st = inst.steps[id] ?? .init()
                        print("\(id.rawValue): \(st.state) · \(st.msg)")
                    }
                    print("result: \(inst.phase)")
                    exit(0)
                }
                return
            }
            // 개발용: SEATWATCH_TEST_UPDATE=user@host 면 그 러너의 엔진·서비스 설정만 확인·업데이트하고 결과를 출력한 뒤 끝낸다
            if let host = ProcessInfo.processInfo.environment["SEATWATCH_TEST_UPDATE"] {
                let key = ProcessInfo.processInfo.environment["SEATWATCH_TEST_KEY"] ?? Runners.detectKey()
                Task { @MainActor in
                    await RunnerUpdater.shared.updateNow(RemoteRunner(name: "test", host: host, key: key))
                    print("state: \(RunnerUpdater.shared.state) · \(RunnerUpdater.shared.lastNote)")
                    exit(0)
                }
                return
            }
            if let dir = ProcessInfo.processInfo.environment["SEATWATCH_RENDER_ICON"] {
                AppIcon.renderIconset(to: dir)
                exit(0)
            }
            if let dir = ProcessInfo.processInfo.environment["SEATWATCH_DEMO"] {
                Demo.run(to: dir)
                exit(0)
            }
            if let dir = ProcessInfo.processInfo.environment["SEATWATCH_SNAPSHOT"] {
                Snapshot.run(to: dir)
                exit(0)
            }
            Updater.shared.launch()
            // 업데이트로 다시 켜진 경우엔 찾던 걸 이어서 찾는다
            if Updater.consumeResume() || AppSettings.autoStart { EngineController.shared.start() }
            // 개발용: SEATWATCH_PREVIEW_WINDOW=1 이면 팝오버 내용을 일반 창으로도 띄운다 (스크린샷 확인용)
            if ProcessInfo.processInfo.environment["SEATWATCH_PREVIEW_WINDOW"] == "1" { showPreviewWindows() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { EngineController.shared.shutdown() }
    }

    @MainActor private func showPreviewWindows() {
        let modes: [(String, NSAppearance.Name)] = [("라이트", .aqua), ("다크", .darkAqua)]
        for (i, (title, appearance)) in modes.enumerated() {
            // SEATWATCH_PREVIEW_SCREEN=runners 면 러너 선택 화면으로 연다
            let start: PopoverView.Screen? = ProcessInfo.processInfo.environment["SEATWATCH_PREVIEW_SCREEN"] == "runners" ? .runners : nil
            let host = NSHostingView(rootView: PopoverView(start: start).environment(EngineController.shared))
            let w = NSWindow(
                contentRect: NSRect(x: 200 + i * 360, y: 300, width: 320, height: 480),
                styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Seatwatch 미리보기 · \(title)"
            w.appearance = NSAppearance(named: appearance)
            w.isReleasedWhenClosed = false
            let blur = NSVisualEffectView()
            blur.material = .popover
            blur.blendingMode = .behindWindow
            blur.state = .active
            host.translatesAutoresizingMaskIntoConstraints = false
            blur.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
                host.topAnchor.constraint(equalTo: blur.topAnchor, constant: 28),
                host.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
            ])
            w.contentView = blur
            w.setContentSize(NSSize(width: 320, height: host.fittingSize.height + 28))
            w.makeKeyAndOrderFront(nil)
            previewWindows.append(w)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum FirstLaunch {
    private static let key = "popoverShownOnce"

    /// 처음 실행할 때 한 번만 메뉴 막대 팝오버를 연다.
    /// SwiftUI MenuBarExtra 에는 여는 API 가 없어서, 상태 막대 버튼을 찾아 눌러 준다.
    @MainActor static func openPopoverOnce() {
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        // 상태 막대 아이템이 자리 잡을 때까지 잠깐 기다린다
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            let button = NSApp.windows
                .filter { $0.className.contains("NSStatusBarWindow") }
                .compactMap { $0.contentView.flatMap(findButton) }
                .first
            guard let button else { return }
            UserDefaults.standard.set(true, forKey: key)
            button.performClick(nil)
        }
    }

    private static func findButton(in view: NSView) -> NSStatusBarButton? {
        if let b = view as? NSStatusBarButton { return b }
        for v in view.subviews { if let b = findButton(in: v) { return b } }
        return nil
    }
}
