import SwiftUI

// 처음 실행 · 오라클 계정 연결 (시안 5a~5d).
// 5a 첫 화면 → 5b 연결 방법(OracleConnectPanel) → 5c 계정 확인 → 5d 메인 화면 안내 배너

/// 계정 연결 단계 표시 막대 (시안 5b·5c 맨 위). step 은 1부터.
struct OnboardingProgress: View {
    let p: Palette
    let step: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(1...3, id: \.self) { i in
                Capsule().fill(i <= step ? p.fill : p.track).frame(height: 3)
            }
        }
        .padding(.horizontal, 16).padding(.top, 10)
    }
}

// MARK: - 5a 첫 실행 · 계정 연결 전

struct OnboardingWelcome: View {
    let p: Palette
    let onConnect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("오라클 계정부터 연결해요").font(.system(size: 20, weight: .semibold)).kerning(-0.4)
                Text("서버를 찾으려면 내 계정으로 요청을 보내야 해요. API 키는 이 맥(~/.oci)에만 저장돼요.")
                    .font(.system(size: 12)).foregroundStyle(p.text.opacity(0.65))
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16).padding(.top, 22)

            // 연결하면 열릴 서버 목록을 흐리게 미리 보여 준다
            VStack(alignment: .leading, spacing: 6) {
                Text("서버 목록").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
                    .padding(.horizontal, 4)
                ForEach(Fleet.slots(for: [], searching: nil)) { slot in
                    ServerRow(p: p, slot: slot, canSearch: false, onOpen: { _ in })
                }
            }
            .padding(.horizontal, 12).padding(.top, 16)
            .opacity(0.45).allowsHitTesting(false)

            Text("계정을 연결하면 남은 무료 한도에 맞춰 열려요")
                .font(.system(size: 11)).foregroundStyle(p.secondary)
                .padding(.horizontal, 16).padding(.top, 8)

            HStack(spacing: 8) {
                Button(action: onConnect) {
                    Text("계정 연결하기").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88)))
                .keyboardShortcut(.defaultAction)
                GhostButton(p: p, title: "종료") { quitApp() }
            }
            .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 12)
        }
    }
}

// MARK: - 5c 계정 확인

struct OracleVerifyPanel: View {
    let p: Palette
    let onBack: () -> Void
    let onDone: () -> Void
    @State private var fleet = Fleet.shared
    /// 확인을 끝낸 줄 수 (0~4). 하나씩 차례로 채워 보여 준다.
    @State private var done: Int
    /// 스냅샷용: 확인을 끝낸 상태로 바로 그린다
    private let preview: Bool

    init(p: Palette, onBack: @escaping () -> Void, onDone: @escaping () -> Void, previewDone: Int? = nil) {
        self.p = p
        self.onBack = onBack
        self.onDone = onDone
        _done = State(initialValue: previewDone ?? 0)
        preview = previewDone != nil
    }
    @State private var failure: String?
    @State private var checking = false

    private struct Check {
        let name: String
        let value: String
    }

    private var checks: [Check] {
        [
            Check(name: "API 키 인증", value: "확인됨"),
            Check(name: "홈 리전", value: Fmt.regionNames[fleet.region] ?? fleet.region),
            Check(name: "계정 종류", value: planLabel),
            Check(name: "남은 무료 한도", value: remainingLabel),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(p: p, title: "계정 연결", onBack: onBack)
            OnboardingProgress(p: p, step: 2)

            Text("확인하는 것").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 6)

            VStack(spacing: 6) {
                ForEach(Array(checks.enumerated()), id: \.offset) { i, c in
                    row(i, c)
                }
            }
            .padding(.horizontal, 12)

            if let failure {
                Text(failure)
                    .font(.system(size: 11.5)).foregroundStyle(p.failText)
                    .lineLimit(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.failBG, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 12).padding(.top, 10)
            }

            Text("읽기만 해요. 이 단계에서는 서버를 만들거나 바꾸지 않아요.")
                .font(.system(size: 11)).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.top, 10)

            HStack(spacing: 8) {
                Button(action: run) {
                    Text("다시 확인").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7), padH: 12))
                .disabled(checking)
                Button(action: finish) {
                    Text("다음").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88)))
                .keyboardShortcut(.defaultAction)
                .disabled(!allDone)
                .opacity(allDone ? 1 : 0.35)
            }
            .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 12)
        }
        .onAppear { if !preview { run() } }
    }

    private var allDone: Bool { done >= checks.count && failure == nil }

    @ViewBuilder private func row(_ i: Int, _ c: Check) -> some View {
        let isDone = i < done
        let isCurrent = i == done && failure == nil
        let isFailed = i == done && failure != nil
        HStack(spacing: 10) {
            ZStack {
                if isDone {
                    Circle().fill(p.dotSuccess)
                    Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                } else if isFailed {
                    Circle().fill(p.dotFailed)
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                } else {
                    Circle().strokeBorder(isCurrent ? p.fill : p.text.opacity(0.18), lineWidth: 1.5)
                }
            }
            .frame(width: 16, height: 16)
            Text(c.name).font(.system(size: 12.5, weight: .medium))
            Spacer(minLength: 0)
            Text(isDone ? c.value : isCurrent ? "확인 중…" : isFailed ? "실패" : "")
                .font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                .foregroundStyle(isDone ? p.text : isFailed ? p.failText : p.secondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(p.hairline, lineWidth: 0.5))
    }

    private var planLabel: String {
        switch fleet.plan {
        case "FREE_TIER": "Always Free"
        case "PAYG": "종량제 (PAYG)"
        default: "확인 못 함"
        }
    }

    /// "ARM 2코어 · AMD 2대" (빈 자리에 남은 무료 한도)
    private var remainingLabel: String {
        let idle = Fleet.slots(for: fleet.servers, searching: nil).filter { $0.state == .idle }
        let arm = idle.filter { $0.kind == .arm }.map(\.capOCPUs).reduce(0, +)
        let micro = idle.filter { $0.kind != .arm }.count
        var parts: [String] = []
        if arm > 0 { parts.append("ARM \(arm)코어") }
        if micro > 0 { parts.append("AMD \(micro)대") }
        return parts.isEmpty ? "남은 자리 없음" : parts.joined(separator: " · ")
    }

    private func run() {
        guard !checking else { return }
        checking = true
        failure = nil
        done = 0
        Task {
            let ok = await fleet.load()
            if !ok {
                failure = fleet.error ?? "계정에 접속하지 못했어요"
                checking = false
                return
            }
            // 한 번에 읽은 결과를 한 줄씩 채워 보여 준다
            for i in 1...checks.count {
                try? await Task.sleep(for: .milliseconds(350))
                done = i
            }
            checking = false
        }
    }

    private func finish() {
        AppSettings.accountVerified = true
        AppSettings.showConnectedBanner = true
        onDone()
    }
}

// MARK: - 5d 연결 완료 안내

struct ConnectedBanner: View {
    let p: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("계정을 연결했어요").font(.system(size: 12.5, weight: .semibold))
            Text("찾을 서버 옆의 \"찾기\"를 눌러 시작하세요").font(.system(size: 11.5))
        }
        .foregroundStyle(p.successText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(p.successBG, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 12).padding(.top, 12)
    }
}

/// 5d: 연결 직후, 찾기를 시작하기 전까지의 메인 화면 (배너 + 서버 목록 + 설정·종료)
struct ConnectedBody: View {
    let p: Palette
    var onSettings: () -> Void
    var onOpenServer: (CloudServer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ConnectedBanner(p: p)
            ServerListSection(p: p, onOpen: onOpenServer)
            HStack(spacing: 8) {
                Button(action: onSettings) {
                    Text("설정").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7)))
                GhostButton(p: p, title: "종료") { quitApp() }
            }
            .padding(12)
        }
    }
}
