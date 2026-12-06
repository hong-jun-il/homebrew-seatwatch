import Foundation
import Testing

@testable import Seatwatch

@MainActor @Suite struct RunnerUpdaterTests {
    private func bash(_ script: String, home: String, args: [String] = []) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", script, "bash"] + args
        p.environment = ["HOME": home, "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        try p.run()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    /// 서버에서 돌릴 스크립트들이 문법상 맞는지
    @Test func scriptsParse() throws {
        for script in [RunnerUpdater.checkScript(amd: "a", arm: "b"), RunnerUpdater.applyScript] {
            let (status, _) = try bash("bash -n <<'EOS'\n\(script)\nEOS", home: NSTemporaryDirectory())
            #expect(status == 0)
        }
    }

    /// 서비스 설정은 서버의 홈 폴더 기준으로 그려진다
    @Test func serviceFilesRenderWithHome() throws {
        let home = "/home/runner-test"
        let (status, out) = try bash(RunnerInstaller.serviceFiles + "render_unit; render_rot", home: home)
        #expect(status == 0)
        #expect(out.hasPrefix("[Unit]"))
        #expect(out.contains("ExecStart=\(home)/seatwatch/seatwatch-engine"))
        #expect(out.contains("\(home)/seatwatch/events.jsonl {"))
        #expect(!out.contains("$HOME"))
    }

    /// 확인 스크립트: 엔진이 없으면 DIFF 로 알려 준다 (홈에 seatwatch 폴더만 있는 경우)
    @Test func checkReportsDifferences() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("upd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("seatwatch"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let (status, out) = try bash(RunnerUpdater.checkScript(amd: "a", arm: "b"), home: home.path)
        #expect(status == 0)
        #expect(out.contains("ARCH="))
        #expect(out.contains("ENGINE_DIFF"))
        #expect(out.contains("UNIT_DIFF"))
    }
}
