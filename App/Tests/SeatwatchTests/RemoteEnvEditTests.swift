import Foundation
import Testing

@testable import Seatwatch

@Suite struct RemoteEnvEditTests {
    /// 만든 명령을 실제 셸로 돌려, 가짜 홈의 seatwatch.env 가 기대대로 바뀌는지 본다
    private func run(_ sets: [String: String], on original: String) throws -> String {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("envedit-\(UUID().uuidString)")
        let dir = home.appendingPathComponent("seatwatch")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = dir.appendingPathComponent("seatwatch.env")
        try original.write(to: file, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", EngineController.remoteEnvEdit(sets, then: "true")]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        return try String(contentsOf: file, encoding: .utf8)
    }

    @Test func replacesAndAppendsKeepingOthers() throws {
        let out = try run(
            ["INTERVAL": "120", "DISCORD_WEBHOOK_URL": "https://discord.com/api/webhooks/1/a-b_c"],
            on: "PROFILE=seatwatch-runner\nINTERVAL=110\nDISPLAY_NAME=amd-micro-1\n")
        let lines = Set(out.split(separator: "\n").map(String.init))
        #expect(
            lines == [
                "PROFILE=seatwatch-runner", "DISPLAY_NAME=amd-micro-1", "INTERVAL=120",
                "DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/1/a-b_c",
            ])
    }

    /// 셸·sed 에서 특별한 문자도 글자 그대로 들어가야 한다
    @Test func specialCharactersStayLiteral() throws {
        let tricky = #"a&b|c'd\e $HOME `x` "q""#
        let out = try run(["DISPLAY_NAME": tricky, "SEARCH_TOKEN": ""], on: "DISPLAY_NAME=old\nSEARCH_TOKEN=tok\n")
        let lines = Set(out.split(separator: "\n").map(String.init))
        #expect(lines == ["DISPLAY_NAME=\(tricky)", "SEARCH_TOKEN="])
    }
}
