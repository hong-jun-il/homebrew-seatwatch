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

        Window("Seatwatch 설정", id: "settings") {
            SettingsView()
        }
        .windowResizability(.contentSize)
    }
}

/// 메뉴 막대에 보이는 부분: 색 점 + 경과 시간 (확보하면 "확보됨")
struct MenuBarLabel: View {
    let engine: EngineController

    var body: some View {
        Label {
            Text(text).monospacedDigit()
        } icon: {
            Image(nsImage: menuBarDot(color))
        }
        .labelStyle(.titleAndIcon)
    }

    private var text: String {
        switch engine.phase {
        case .success: return "확보됨"
        case .failed: return "멈춤"
        case .idle: return "Seatwatch"
        default: return Fmt.clockShort(engine.elapsed)
        }
    }

    private var color: NSColor {
        switch engine.phase {
        case .running, .preparing: return NSColor(red: 0.18, green: 0.61, blue: 0.52, alpha: 1)
        case .success: return NSColor(red: 0.16, green: 0.60, blue: 0.40, alpha: 1)
        case .failed: return NSColor(red: 0.75, green: 0.33, blue: 0.25, alpha: 1)
        case .idle, .paused: return NSColor.secondaryLabelColor
        }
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
