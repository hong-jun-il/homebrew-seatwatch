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
        print("snapshots written to \(dir)")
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
