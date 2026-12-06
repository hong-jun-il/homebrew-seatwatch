import Testing

@testable import Seatwatch

@Suite struct RunnerInstallerTests {
    private func lines(_ text: String) -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: text.split(separator: "\n").map {
                let kv = $0.split(separator: "=", maxSplits: 1)
                return (String(kv[0]), kv.count > 1 ? String(kv[1]) : "")
            })
    }

    /// 다시 설치해도 서버 목록에서 고른 대상(여기선 AMD Micro)을 그대로 찾아야 한다
    @Test func reinstallKeepsSearchTarget() {
        let base = ["PROFILE": "seatwatch", "INTERVAL": "110", "DISPLAY_NAME": "a1-free", "OCPUS": "2", "MEMORY_GB": "12"]
        let env = lines(
            RunnerInstaller.envFile(
                base: base, target: SearchTarget(kind: .micro, name: "amd-micro-1"), remote: "/home/ubuntu/seatwatch",
                key: "/Users/me/.ssh/oci_ed25519"))
        #expect(env["DISPLAY_NAME"] == "amd-micro-1")
        #expect(env["SHAPE"] == "VM.Standard.E2.1.Micro")
        #expect(env["OCPUS"] == "1")
        #expect(env["PROFILE"] == "seatwatch-runner")
        #expect(env["INTERVAL"] == "110")
        #expect(env["SSH_KEY_HINT"] == "~/.ssh/oci_ed25519")
    }

    @Test func engineEnvironmentHasNoServerSpec() {
        let env = AppSettings.engineEnvironment
        for k in ["DISPLAY_NAME", "SHAPE", "OCPUS", "MEMORY_GB", "OS_NAME", "OS_VERSION"] {
            #expect(env[k] == nil, "\(k) 는 SearchTarget 에서만 와야 한다")
        }
    }
}
