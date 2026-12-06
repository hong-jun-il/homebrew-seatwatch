import Foundation
import Testing

@testable import Seatwatch

/// brew uninstall --zap 때 도는 purge-runners.sh 를 가짜 ssh·가짜 정리 도구로 돌려 본다
@MainActor @Suite struct CleanupKitTests {
    private func run(_ runners: [RemoteRunner], sshOK: Bool, hasRunnerProfile: Bool) throws -> (String, [String]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let kit = root.appendingPathComponent("kit")
        let bin = root.appendingPathComponent("bin")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".oci"), withIntermediateDirectories: true)
        if hasRunnerProfile {
            try "[seatwatch-runner]\nuser=u\n".write(to: home.appendingPathComponent(".oci/config"), atomically: true, encoding: .utf8)
        }
        // 가짜 ssh: 받은 대상과 표준 입력(정리 스크립트)을 기록하고, 성공이면 PURGED 를 돌려준다
        let log = root.appendingPathComponent("ssh.log").path
        let ssh = """
            #!/bin/bash
            for a in "$@"; do last="$prev"; prev="$a"; done
            echo "$last" >> "\(log)"
            cat > /dev/null
            \(sshOK ? "echo PURGED" : "exit 255")
            """
        try ssh.write(to: bin.appendingPathComponent("ssh"), atomically: true, encoding: .utf8)
        let tool = root.appendingPathComponent("tool")
        try "#!/bin/bash\necho \"$@\" > \"\(root.path)/tool.args\"\n".write(to: tool, atomically: true, encoding: .utf8)
        for f in [bin.appendingPathComponent("ssh").path, tool.path] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f)
        }
        CleanupKit.write(runners: runners, to: kit, setupTool: tool.path)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [kit.appendingPathComponent("purge-runners.sh").path]
        p.environment = ["HOME": home.path, "PATH": "\(bin.path):/usr/bin:/bin"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let hosts = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        return (text, hosts)
    }

    private let runners = [
        RemoteRunner(name: "GCP", host: "ubuntu@198.51.100.7", key: "~/.ssh/oci_ed25519"),
        RemoteRunner(name: "집", host: "pi@203.0.113.24", key: "/keys/home key"),
    ]

    @Test func purgesEveryRunnerThenRunnerKey() throws {
        let (out, hosts) = try run(runners, sshOK: true, hasRunnerProfile: true)
        #expect(hosts == ["ubuntu@198.51.100.7", "pi@203.0.113.24"])
        #expect(out.contains("ubuntu@198.51.100.7 에서 Seatwatch 를 지웠어요"))
        #expect(out.contains("pi@203.0.113.24 에서 Seatwatch 를 지웠어요"))
        #expect(out.contains("러너 전용 오라클 키를 지웠어요"))
    }

    @Test func unreachableRunnerTellsHowToCleanUp() throws {
        let (out, _) = try run(Array(runners.prefix(1)), sshOK: false, hasRunnerProfile: false)
        #expect(out.contains("접속하지 못했어요"))
        #expect(!out.contains("오라클 키"))
    }

    @Test func noRunnersDoesNothing() throws {
        let (out, hosts) = try run([], sshOK: true, hasRunnerProfile: true)
        #expect(hosts.isEmpty)
        #expect(out.isEmpty)
    }
}
