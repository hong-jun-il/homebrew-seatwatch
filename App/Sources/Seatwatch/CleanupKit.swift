import Foundation

/// `brew uninstall --zap` 때 원격 러너까지 정리하는 도구 모음.
///
/// brew 는 앱을 지운 뒤에 zap 단계를 돌리고 원격 서버에 접속할 방법도 없어서, 앱이 정리에 필요한 것을
/// 앱 바깥(~/Library/Application Support/Seatwatch)에 미리 놓아둔다. Casks/seatwatch.rb 의 zap 이 이 스크립트를 실행한다.
///  - runners.tsv: 등록된 러너 (주소 \t SSH 키)
///  - purge-runners.sh: 러너마다 "서버에서도 지우기"와 같은 정리, 끝나면 러너 전용 오라클 키 삭제
///  - seatwatch-setup: 러너 전용 키를 지우는 도구 (앱 안의 것을 복사)
/// 일반 uninstall·업데이트 때는 돌지 않는다 (zap 단계는 --zap 일 때만 돈다).
@MainActor
enum CleanupKit {
    static var dir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Seatwatch")
    }

    /// 설치된 앱(릴리스)만 쓴다. 개발 빌드가 같은 폴더를 덮어쓰지 않게.
    private static var enabled: Bool {
        Bundle.main.bundleIdentifier == "seatwatch" && ProcessInfo.processInfo.environment["SEATWATCH_SNAPSHOT"] == nil
    }

    /// 앱을 켤 때와 러너 목록이 바뀔 때 부른다
    static func refresh(_ runners: [RemoteRunner]) {
        guard enabled else { return }
        write(runners: runners, to: dir, setupTool: OracleSetup.setupPath())
    }

    /// 테스트에서도 쓰는 실제 쓰기
    static func write(runners: [RemoteRunner], to dir: URL, setupTool: String?) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tsv = runners.map { "\($0.host)\t\(($0.key as NSString).expandingTildeInPath)" }.joined(separator: "\n")
        try? (tsv.isEmpty ? "" : tsv + "\n").write(to: dir.appendingPathComponent("runners.tsv"), atomically: true, encoding: .utf8)
        let script = dir.appendingPathComponent("purge-runners.sh")
        try? self.script.write(to: script, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        // 러너 전용 키를 지울 도구: 바뀌었을 때만 복사 (크기가 같으면 건너뜀)
        if let tool = setupTool {
            let dst = dir.appendingPathComponent("seatwatch-setup")
            let srcSize = (try? fm.attributesOfItem(atPath: tool)[.size] as? Int) ?? -1
            let dstSize = (try? fm.attributesOfItem(atPath: dst.path)[.size] as? Int) ?? -2
            if srcSize != dstSize {
                try? fm.removeItem(at: dst)
                try? fm.copyItem(atPath: tool, toPath: dst.path)
            }
        }
    }

    /// purge-runners.sh. brew 가 출력을 그대로 보여 준다.
    static let script = """
        #!/bin/bash
        # brew uninstall --zap seatwatch 때 Homebrew 가 실행한다. 등록된 원격 러너에서 Seatwatch 를 지운다.
        DIR="$(cd "$(dirname "$0")" && pwd)"
        LIST="$DIR/runners.tsv"
        n=0
        if [ -s "$LIST" ]; then
          while IFS=$'\\t' read -r host key; do
            [ -n "$host" ] || continue
            n=$((n + 1))
            if ssh -i "$key" -o BatchMode=yes -o ConnectTimeout=8 "$host" 'bash -s' <<'PURGE' 2>/dev/null | grep -q PURGED; then
        \(Runners.purgeScript)
        PURGE
              echo "원격 러너 $host 에서 Seatwatch 를 지웠어요"
            else
              echo "원격 러너 $host 에 접속하지 못했어요. 그 서버에서 직접 지워 주세요: sudo systemctl disable --now seatwatch && rm -rf ~/seatwatch"
            fi
          done < "$LIST"
        fi
        # 러너 전용 오라클 키 (모든 러너가 같은 키를 쓴다)
        if [ "$n" -gt 0 ] && [ -x "$DIR/seatwatch-setup" ] && grep -q '^\\[seatwatch-runner\\]' ~/.oci/config 2>/dev/null; then
          if "$DIR/seatwatch-setup" --delete-key --profile seatwatch-runner --json >/dev/null 2>&1; then
            echo "러너 전용 오라클 키를 지웠어요"
          else
            echo "러너 전용 오라클 키를 지우지 못했어요 (오라클 콘솔 > 사용자 seatwatch-runner > API 키)"
          fi
        fi
        exit 0

        """
}
