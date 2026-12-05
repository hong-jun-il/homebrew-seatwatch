import AppKit
import SwiftUI

@main
struct SeatwatchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var engine = EngineController.shared

    init() { AppSettings.register() }

    var body: some Scene {
        MenuBarExtra {
            PopoverView().environment(engine)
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
        let img = MenuBarIcon.image(engine.menuIcon)
        Image(nsImage: img)
            .accessibilityLabel(img.accessibilityDescription ?? "Seatwatch")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var previewWindows: [NSWindow] = []
    private var sigterm: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)   // Dock 아이콘 없이 메뉴 막대에만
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
            if let dir = ProcessInfo.processInfo.environment["SEATWATCH_SNAPSHOT"] {
                Snapshot.run(to: dir)
                exit(0)
            }
            if AppSettings.autoStart { EngineController.shared.start() }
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
            let host = NSHostingView(rootView: PopoverView().environment(EngineController.shared))
            let w = NSWindow(contentRect: NSRect(x: 200 + i * 360, y: 300, width: 320, height: 480),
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
