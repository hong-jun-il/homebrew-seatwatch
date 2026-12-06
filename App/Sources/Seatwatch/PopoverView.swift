import AppKit
import SwiftUI

/// 메뉴 막대 아이콘을 누르면 열리는 팝오버 (시안 2a/2b: 찾는 중, 3a/3b: 찾았을 때)
struct PopoverView: View {
    @Environment(EngineController.self) private var engine
    @Environment(\.colorScheme) private var scheme
    /// 설정·러너 화면은 새 창 대신 팝오버 안에서 화면을 바꿔 보여 준다
    enum Screen: Equatable {
        case main, settings, runners, addRunner
        case editRunner(RemoteRunner)
        case oracleConnect, oracleVerify
        case monitor(String)
    }
    @State private var screen: Screen

    init(startInSettings: Bool = false, start: Screen? = nil) {
        _screen = State(initialValue: start ?? (startInSettings ? .settings : .main))
    }

    var body: some View {
        let p = Palette(scheme)
        ZStack {
            switch screen {
            case .settings:
                SettingsPanel(p: p, onBack: { screen = .main }, onConnectOracle: { screen = .oracleConnect })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .runners:
                RunnerPanel(
                    p: p, onBack: { screen = .main }, onAdd: { screen = .addRunner },
                    onEdit: { screen = .editRunner($0) }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            case .addRunner:
                AddRunnerPanel(p: p, onBack: { screen = .runners }, onAdded: { screen = .runners })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .editRunner(let r):
                AddRunnerPanel(p: p, editing: r, onBack: { screen = .runners }, onAdded: { screen = .runners })
                    .id(r.host)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .oracleConnect:
                OracleConnectPanel(p: p, onBack: { screen = .main }, onConnected: { screen = .oracleVerify })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .oracleVerify:
                OracleVerifyPanel(p: p, onBack: { screen = .oracleConnect }, onDone: { screen = .main })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .monitor(let id):
                // 서버 지키기 (시안 8a): 목록에서 잡은 서버를 누르면
                ServerMonitorPanel(p: p, serverID: id, onBack: { screen = .main }, onSettings: { screen = .settings })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            case .main:
                VStack(alignment: .leading, spacing: 0) {
                    if needsAccount {
                        // 계정 연결 전 (시안 5a): 찾기를 시작할 수 없다
                        Header(p: p, beforeAccount: true)
                        OnboardingWelcome(p: p) { screen = .oracleConnect }
                    } else if engine.phase == .success, let info = engine.instance {
                        Header(p: p)
                        RunnerCard(p: p) { screen = .runners }
                        SuccessBody(p: p, info: info)
                    } else if showConnected {
                        // 연결 직후 (시안 5d): 찾기를 누를 때까지 안내 배너와 목록만
                        Header(p: p)
                        ConnectedBody(
                            p: p, onSettings: { screen = .settings }, onOpenServer: { screen = .monitor($0.id) })
                    } else {
                        Header(p: p)
                        if engine.isRemote && engine.remoteDownSince != nil {
                            DisconnectedBanner(p: p)
                        } else {
                            RunnerCard(p: p) { screen = .runners }
                        }
                        RunningBody(p: p, onSettings: { screen = .settings }, onOpenServer: { screen = .monitor($0.id) })
                    }
                }
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: screen)
        .onChange(of: engine.isLive) { _, live in
            if live { AppSettings.showConnectedBanner = false }  // 찾기를 시작하면 5d 안내를 내린다
        }
        .frame(width: 320)
        .foregroundStyle(p.text)
    }
}

extension PopoverView {
    /// 이 맥에서 찾는데 계정이 아직 연결되지 않았는지 (원격 러너는 러너 쪽 키를 쓴다)
    private var needsAccount: Bool { !engine.isRemote && AppSettings.remoteHost.isEmpty && !OracleSetup.isConfigured }
    private var showConnected: Bool { AppSettings.showConnectedBanner && !engine.isLive && !engine.isRemote }
}

// MARK: - 설정 (팝오버 안)

private struct SettingsPanel: View {
    let p: Palette
    let onBack: () -> Void
    var onConnectOracle: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("설정").font(.system(size: 13, weight: .bold))
                HStack {
                    Button(action: onBack) {
                        HStack(spacing: 2) {
                            Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                            Text("돌아가기").font(.system(size: 12))
                        }
                        .foregroundStyle(p.muted)
                    }
                    .buttonStyle(
                        FillButtonStyle(
                            bg: .clear, fg: p.muted, hover: p.ghostHover,
                            font: .system(size: 12), padH: 8, padV: 5, radius: 6)
                    )
                    .keyboardShortcut(.cancelAction)  // esc 로도 돌아가기
                    Spacer()
                }
            }
            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 4)

            SettingsView(onConnectOracle: onConnectOracle)
                .frame(height: 480)
        }
    }
}

// MARK: - 헤더

private struct Header: View {
    let p: Palette
    /// 계정 연결 전 (시안 5a): 부제는 "계정 연결 전", 상태 표시는 없음
    var beforeAccount = false
    @Environment(EngineController.self) private var engine

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Seatwatch").font(.system(size: 13, weight: .bold)).kerning(-0.13)
                Text(subtitle)
                    .font(.system(size: 11)).foregroundStyle(p.secondary)
                    .help(StatsReporter.shared.detail(for: engine.config.region) ?? "")
            }
            Spacer(minLength: 0)
            if !beforeAccount { statusPill }
        }
        .padding(.horizontal, 16).padding(.top, 14)
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            if disconnected {
                Circle().strokeBorder(p.dotStopped, lineWidth: 1.5).frame(width: 7, height: 7)
            } else {
                PulseDot(color: p.dot(for: engine.phase), live: engine.isLive, size: 7)
            }
            Text(statusLabel).font(.system(size: 11.5, weight: .semibold))
        }
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(engine.phase == .success ? p.successBG : p.pillBG, in: Capsule())
        .foregroundStyle(engine.phase == .success ? p.successText : p.text)
    }

    private var disconnected: Bool { engine.isRemote && engine.remoteDownSince != nil && engine.phase != .success }

    /// "싱가포르 2 · AD-1 · GCP 러너 · 12명 찾는 중" (사용자 수는 익명 통계 집계가 있을 때만)
    private var subtitle: String {
        if beforeAccount { return "계정 연결 전" }
        var parts = [Fmt.location(engine.config)]
        if engine.isRemote { parts.append(Runners.active?.name ?? "원격 러너") }
        if let count = StatsReporter.shared.label(for: engine.config.region) { parts.append(count) }
        return parts.joined(separator: " · ")
    }

    private var statusLabel: String {
        if disconnected { return "연결 끊김" }
        switch engine.phase {
        case .idle: return "대기"
        case .preparing: return "준비 중"
        case .running: return "자리 찾는 중"
        case .paused: return "일시정지"
        case .success: return "서버 확보함"
        case .failed: return "멈춤"
        }
    }
}

// MARK: - 찾는 중

private struct RunningBody: View {
    let p: Palette
    var onSettings: () -> Void = {}
    var onOpenServer: (CloudServer) -> Void = { _ in }
    @Environment(EngineController.self) private var engine

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !down, case .failed(let message) = engine.phase {
                VStack(alignment: .leading, spacing: 2) {
                    Text("찾기를 멈췄어요").font(.system(size: 12, weight: .semibold))
                    Text(message).font(.system(size: 11)).opacity(0.9).lineLimit(4).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(p.failBG, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(p.failText)
                .padding(.horizontal, 12).padding(.top, 12)
            }

            Group {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Fmt.clock(engine.elapsed))
                        .font(.system(size: 46, weight: .thin)).monospacedDigit().kerning(-0.9)
                        .lineLimit(1)
                    Text(startCaption).font(.system(size: 11)).foregroundStyle(p.secondary)
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 2)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(p.track)
                        Capsule().fill(p.fill).frame(width: geo.size.width * engine.nextProgress)
                            .animation(.linear(duration: 1), value: engine.nextProgress)
                    }
                }
                .frame(height: 2)
                .padding(.horizontal, 16).padding(.top, 14)

                HStack(alignment: .top) {
                    Stat(p: p, label: "시도", value: engine.attempts.formatted(), size: 14)
                    Spacer()
                    Stat(p: p, label: "다음 시도", value: engine.secondsToNext.map { "\($0)초" } ?? "—", size: 14)
                    Spacer()
                    Stat(p: p, label: "스펙", value: Fmt.spec(engine.config), size: 12.5)
                }
                .padding(.horizontal, 16).padding(.top, 10)

                // 서버 목록 (시안 2a): 잡은 서버·찾는 중·빈 자리
                ServerListSection(p: p, onOpen: onOpenServer)

                VStack(spacing: 0) {
                    if engine.logs.isEmpty {
                        Text(engine.phase == .preparing ? "오라클 설정을 확인하고 있어요…" : "아직 시도 기록이 없어요")
                            .font(.system(size: 11.5)).foregroundStyle(p.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                    } else {
                        ForEach(engine.logs.prefix(4)) { LogRow(p: p, entry: $0) }
                    }
                }
                .padding(4)
                .background(p.logBG, in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 8).padding(.top, 14)
            }
            .opacity(down ? 0.45 : 1)  // 끊긴 동안은 마지막으로 확인한 수치를 흐리게 (시안 7c)

            UpdateBanner(p: p)  // 새 버전 알림 (시안 6a)

            if down {
                VStack(spacing: 6) {
                    Button(action: engine.reconnectNow) {
                        Text("다시 연결").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88), padV: 8))
                    Button {
                        engine.switchRunner(to: nil)
                    } label: {
                        Text("이 맥에서 이어서 찾기").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7), padV: 8))
                }
                .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 12)
            } else {
                HStack(spacing: 8) {
                    Button(action: engine.toggle) {
                        // 누른 즉시 로딩: 실제로 멈추거나 시작될 때까지 돈다
                        ZStack {
                            // 글자 자리는 그대로 두고(버튼 높이 유지) 기다리는 동안엔 스피너만
                            Text(toggleLabel).font(.system(size: 12, weight: .semibold))
                                .opacity(engine.toggleWait == nil ? 1 : 0)
                            if engine.toggleWait != nil {
                                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7)))
                    .disabled(engine.toggleWait != nil)
                    GhostButton(p: p, title: "설정", action: onSettings)
                    GhostButton(p: p, title: "종료") { quitApp() }
                }
                .padding(12)
            }
        }
    }

    private var down: Bool { engine.isRemote && engine.remoteDownSince != nil }

    private var startCaption: String {
        if down, let t = engine.remoteDownSince { return "마지막으로 확인한 실행 시간 · \(Fmt.hm(t))" }
        guard let s = engine.firstStart else { return "실행 시간" }
        return "실행 시간 · \(Fmt.hm(s)) 시작"
    }

    private var toggleLabel: String {
        switch engine.phase {
        case .running, .preparing: return "일시정지"
        case .idle: return "시작"
        default: return "다시 시작"
        }
    }
}

private struct Stat: View {
    let p: Palette
    let label: String
    let value: String
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 10.5)).foregroundStyle(p.secondary)
            Text(value).font(.system(size: size, weight: .semibold)).monospacedDigit().lineLimit(1).fixedSize()
        }
    }
}

private struct LogRow: View {
    let p: Palette
    let entry: LogEntry

    var body: some View {
        let (fg, bg) = p.code(entry.code)
        HStack(spacing: 8) {
            Text(entry.code)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(bg, in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(fg)
            Text(entry.msg).font(.system(size: 11.5)).foregroundStyle(p.text.opacity(0.78))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Text(Fmt.hm(entry.time)).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(p.tertiary)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
    }
}

// MARK: - 찾았을 때

private struct SuccessBody: View {
    let p: Palette
    let info: InstanceInfo
    @Environment(EngineController.self) private var engine
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("서버를 확보했어요").font(.system(size: 22, weight: .semibold)).kerning(-0.44)
                Text(caption).font(.system(size: 11.5)).foregroundStyle(p.secondary)
            }
            .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 4)

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(info.name).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("실행 중").font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(p.successBG, in: Capsule()).foregroundStyle(p.successText)
                }
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                    GridRow {
                        Text("공인 IP").foregroundStyle(p.secondary)
                        Text(info.ip.isEmpty ? "확인 중…" : info.ip)
                            .font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    }
                    GridRow {
                        Text("스펙").foregroundStyle(p.secondary)
                        Text(Fmt.spec(engine.config))
                    }
                    if let created = info.createdAt {
                        GridRow {
                            Text("생성").foregroundStyle(p.secondary)
                            Text(Fmt.hm(created))
                        }
                    }
                }
                .font(.system(size: 11.5))
            }
            .padding(12)
            .background(p.cardBG, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 8).padding(.top, 14)

            HStack(spacing: 8) {
                Text(info.sshCommand)
                    .font(.system(size: 11.5, design: .monospaced))
                    .lineLimit(1).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(copied ? "복사됨" : "복사") { copy() }
                    .buttonStyle(
                        FillButtonStyle(
                            bg: p.copyBG, fg: p.text, hover: p.copyBG.opacity(1.25),
                            font: .system(size: 11.5, weight: .semibold),
                            padH: 10, padV: 4, radius: 6))
            }
            .padding(.leading, 12).padding([.trailing, .vertical], 6)
            .background(p.sshBG, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 8).padding(.top, 8)

            UpdateBanner(p: p)

            HStack(spacing: 8) {
                Button {
                    if let url = info.consoleURL { NSWorkspace.shared.open(url) }
                } label: {
                    Text("콘솔에서 보기").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88)))
                // 확보한 서버는 목록의 "확보함"으로 넘기고, 다른 빈 자리를 찾으러 메인 화면으로 (시안 3a)
                GhostButton(p: p, title: "다시 찾기") { engine.acknowledgeSuccess() }
                GhostButton(p: p, title: "종료") { quitApp() }
            }
            .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 12)
        }
    }

    private var caption: String {
        if engine.successAttempt == 0 { return "이미 만들어 둔 서버를 찾았어요" }
        return "\(Fmt.duration(engine.elapsed)) · \(engine.successAttempt)번째 시도에서 성공"
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(info.sshCommand, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }
}

// MARK: - 공용 부품

struct PulseDot: View {
    let color: Color
    let live: Bool
    var size: CGFloat = 7
    @State private var animate = false

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .background {
                if live {
                    Circle().fill(color.opacity(0.55))
                        .scaleEffect(animate ? 2.7 : 1)
                        .opacity(animate ? 0 : 1)
                        .animation(.easeOut(duration: 1.8).repeatForever(autoreverses: false), value: animate)
                        .onAppear { animate = true }
                        .onDisappear { animate = false }
                }
            }
    }
}

struct FillButtonStyle: ButtonStyle {
    let bg: Color
    let fg: Color
    let hover: Color
    var font: Font = .system(size: 12, weight: .semibold)
    var padH: CGFloat = 7
    var padV: CGFloat = 7
    var radius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        HoverBox(radius: radius, normal: bg, hover: hover) {
            configuration.label.font(font).foregroundStyle(fg)
                .padding(.horizontal, padH).padding(.vertical, padV)
        }
        .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct GhostButton: View {
    let p: Palette
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12)).foregroundStyle(p.muted)
        }
        .buttonStyle(
            FillButtonStyle(
                bg: .clear, fg: p.muted, hover: p.ghostHover,
                font: .system(size: 12), padH: 12, padV: 7))
    }
}

private struct HoverBox<Content: View>: View {
    let radius: CGFloat
    let normal: Color
    let hover: Color
    @ViewBuilder let content: Content
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        content
            .background(hovering && isEnabled ? hover : normal, in: RoundedRectangle(cornerRadius: radius))
            .contentShape(RoundedRectangle(cornerRadius: radius))
            .onHover { hovering = $0 }
            .pointerCursor()  // 누를 수 있는 버튼에만 손가락 커서 (Cursor.swift)
    }
}

@MainActor func quitApp() {
    EngineController.shared.shutdown()
    NSApp.terminate(nil)
}
