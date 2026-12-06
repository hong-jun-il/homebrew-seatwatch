import AppKit
import SwiftUI

// MARK: - 구름 아이콘 (목록 줄)

/// 시안의 18×18 구름 외곽선. fill 은 아래에서부터 차오르는 비율(0…1).
struct CloudGlyph: View {
    var fill: Double
    var fillOpacity: Double
    var color: Color
    var size: CGFloat = 20

    private static let path = Path(SVGPath.parse(MenuBarIcon.cloudSVG).cgPath)

    var body: some View {
        Canvas { ctx, sz in
            let s = sz.width / 18
            let p = Self.path.applying(CGAffineTransform(scaleX: s, y: s))
            if fill > 0 {
                // 구름 높이(3…14.25) 안에서 아래부터 채운다
                let top = (14.25 - fill * 11.25) * s
                var clip = ctx
                clip.clip(to: p)
                clip.fill(
                    Path(CGRect(x: 0, y: top, width: sz.width, height: sz.height - top)),
                    with: .color(color.opacity(fillOpacity)))
            }
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.5 * s, lineJoin: .round))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 메인 화면 서버 목록 (시안 2a)

struct ServerListSection: View {
    let p: Palette
    var onOpen: (CloudServer) -> Void
    @Environment(EngineController.self) private var engine
    @State private var fleet = Fleet.shared
    /// "찾기"를 눌러 사양을 고르는 중인 빈 자리 (시안 4a·4b)
    @State private var expanded: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("서버 목록").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
                Spacer()
                if fleet.loading { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 4)

            if let err = fleet.error, !fleet.loaded {
                Text("서버 목록을 못 불러왔어요 · \(err)")
                    .font(.system(size: 11)).foregroundStyle(p.secondary).lineLimit(2)
                    .padding(.horizontal, 4)
            } else {
                ForEach(fleet.slots(searching: searchingTarget)) { slot in
                    if expanded == slot.id && slot.state == .idle && canSearch {
                        SlotSetupPanel(p: p, slot: slot, onCancel: { expanded = nil }) { target in
                            expanded = nil
                            engine.search(target)
                        }
                        .transition(.opacity)
                    } else {
                        ServerRow(
                            p: p, slot: slot, canSearch: canSearch, onOpen: onOpen,
                            onExpand: { expanded = slot.id })
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.top, 16)
        .animation(.easeInOut(duration: 0.15), value: expanded)
        .onAppear {
            fleet.refreshIfStale()
            StatsReporter.shared.refreshIfStale()  // 헤더의 "N명 찾는 중"
        }
    }

    /// 엔진이 지금 찾고 있는 대상 (찾는 중·일시정지일 때 그 칸을 "찾는 중"으로)
    private var searchingTarget: SearchTarget? {
        switch engine.phase {
        case .running, .preparing, .paused, .failed: return engine.target
        case .idle, .success: return nil
        }
    }

    /// 한 번에 한 자리만 찾는다: 찾는 중이 아니고, 원격 러너와 연결돼 있을 때만 "찾기"를 누를 수 있다
    private var canSearch: Bool {
        !engine.isLive && !(engine.isRemote && engine.remoteDownSince != nil) && fleet.loaded
    }
}

private struct ServerRow: View {
    let p: Palette
    let slot: Fleet.Slot
    let canSearch: Bool
    var onOpen: (CloudServer) -> Void
    var onExpand: () -> Void = {}
    @Environment(EngineController.self) private var engine
    @State private var fleet = Fleet.shared
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            CloudGlyph(fill: fill, fillOpacity: fillOpacity, color: iconColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isIdle && !canSearch ? p.tertiary : p.text)
                Text(spec).font(.system(size: 11)).foregroundStyle(p.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
            pill
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ring, lineWidth: isSearching ? 1 : 0.5))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hovering = $0 && caught != nil }
        .pointerCursor(caught != nil)  // 잡은 서버 줄은 눌러서 8a 로
        .onTapGesture { if let s = caught { onOpen(s) } }
    }

    private var caught: CloudServer? {
        if case .caught(let s) = slot.state { return s }
        return nil
    }
    private var isSearching: Bool { slot.state == .searching }
    private var isIdle: Bool { slot.state == .idle }

    private var title: String {
        if let s = caught, !s.isARM && !s.isMicro { return s.shape.replacingOccurrences(of: "VM.Standard.", with: "") }
        return slot.kind == .arm ? "ARM" : "AMD Micro"
    }

    private var spec: String {
        if let s = caught {
            let size = s.isMicro ? "1GB" : "\(Fmt.num(s.ocpus))코어 · \(Fmt.num(s.memory))GB"
            let state = s.running ? "확보함" : stateName(s.state)
            return "\(state) · \(size) · \(s.name)"
        }
        if isSearching {
            // 찾는 중: 고른 사양과 이름 (시안 4c)
            return "\(engine.target.specLine) · \(engine.target.name)"
        }
        return slot.kind == .arm ? "\(slot.capOCPUs)코어 · \(slot.capMemory)GB" : "1/8코어 · 1GB"
    }

    private func stateName(_ st: String) -> String {
        switch st {
        case "PROVISIONING", "STARTING": return "켜는 중"
        case "STOPPED": return "꺼짐"
        case "STOPPING": return "끄는 중"
        default: return st.lowercased()
        }
    }

    // 구름: 잡음 = 꽉 찬 초록, 찾는 중 = 다음 시도까지 차오름, 빈 자리 = 외곽선만
    private var fill: Double {
        if caught != nil { return 1 }
        if isSearching { return engine.phase == .running ? max(0.04, engine.nextProgress) : 0.4 }
        return 0
    }
    private var fillOpacity: Double { caught != nil ? 1 : 0.4 }
    private var iconColor: Color {
        if caught != nil { return p.dotSuccess }
        if isSearching { return p.fill }
        return p.tertiary
    }

    private var background: Color {
        if caught != nil { return hovering ? p.rowSelectedBG : p.cardBG.opacity(0.6) }
        if isSearching { return p.rowSelectedBG }
        return .clear
    }
    private var ring: Color { isSearching ? p.fill.opacity(0.45) : p.hairline }

    @ViewBuilder private var pill: some View {
        if let s = caught {
            let v = Verdict.of(fleet.metrics[s.id], payg: fleet.isPAYG)
            let (bg, fg) = tone(v.tone)
            Text(s.running ? "\(v.tone == .note && fleet.isPAYG ? "안전" : v.label) ›" : "보기 ›")
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(bg, in: Capsule()).foregroundStyle(fg)
        } else if isSearching {
            Text(engine.phase == .running || engine.phase == .preparing ? "찾는 중" : "일시정지")
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(p.fill.opacity(0.14), in: Capsule()).foregroundStyle(p.fill)
        } else {
            Button(action: onExpand) {
                Text("찾기").font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(canSearch ? p.primaryBG : .clear, in: Capsule())
                    .overlay(Capsule().strokeBorder(canSearch ? .clear : p.hairline, lineWidth: 1))
                    .foregroundStyle(canSearch ? p.primaryText : p.tertiary)
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .disabled(!canSearch)
            .opacity(canSearch ? 1 : 0.7)
            .help(canSearch ? "사양을 고르고 찾기 시작해요" : "한 번에 한 자리만 찾아요")
        }
    }

    private func tone(_ t: Verdict.Tone) -> (Color, Color) {
        switch t {
        case .ok: return (p.successBG, p.successText)
        case .risk: return (p.failBG, p.failText)
        case .note: return fleet.isPAYG ? (p.successBG, p.successText) : (p.pillBG, p.text)
        }
    }
}

// MARK: - 서버 지키기 (시안 8a)

struct ServerMonitorPanel: View {
    let p: Palette
    let serverID: String
    var onBack: () -> Void
    var onSettings: () -> Void
    @State private var fleet = Fleet.shared
    @State private var copied = false

    private var server: CloudServer? { fleet.servers.first { $0.id == serverID } }
    private var metrics: ServerMetrics? { fleet.metrics[serverID] }

    var body: some View {
        let v = Verdict.of(metrics, payg: fleet.isPAYG)
        let (vbg, vfg, vdot) = colors(v.tone)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 6) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(FillButtonStyle(bg: .clear, fg: p.muted, hover: p.ghostHover, padH: 8, padV: 4, radius: 6))
                .keyboardShortcut(.cancelAction)
                .padding(.leading, -8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(server?.name ?? "서버").font(.system(size: 13, weight: .bold)).kerning(-0.13)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(p.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Circle().fill(vdot).frame(width: 7, height: 7)
                    Text(v.label).font(.system(size: 11.5, weight: .semibold))
                }
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(vbg, in: Capsule()).foregroundStyle(vfg)
            }
            .padding(.horizontal, 16).padding(.top, 14)

            VStack(alignment: .leading, spacing: 3) {
                Text(v.title).font(.system(size: 12.5, weight: .semibold))
                Text(v.body).font(.system(size: 11.5)).opacity(0.9).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(vbg, in: RoundedRectangle(cornerRadius: 10)).foregroundStyle(vfg)
            .padding(.horizontal, 12).padding(.top, 12)

            HStack(spacing: 8) {
                Text("계정").foregroundStyle(p.secondary)
                Spacer()
                HStack(spacing: 6) {
                    Text(planLabel).fontWeight(.semibold)
                    Text(planNote).font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(p.pillBG, in: Capsule()).foregroundStyle(p.secondary)
                }
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 16).padding(.top, 8)

            HStack(alignment: .center) {
                Text("최근 7일").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
                Spacer()
                refreshButton
            }
            .padding(.horizontal, 16).padding(.top, 10)

            VStack(spacing: 2) {
                MetricRow(
                    p: p, name: "CPU", basis: "상위 5% 구간", value: metrics?.cpu,
                    days: metrics?.days.map(\.cpu) ?? [], counts: true)
                MetricRow(
                    p: p, name: "네트워크", basis: "대역폭 대비", value: metrics?.net,
                    days: metrics?.days.map(\.net) ?? [], counts: true)
                MetricRow(
                    p: p, name: "메모리", basis: server?.isMicro == true ? "Micro는 기준에서 빠져요" : "A1만 해당",
                    value: metrics?.mem, days: metrics?.days.map(\.mem) ?? [], counts: server?.isMicro != true)
            }
            .padding(.horizontal, 8).padding(.top, 8)

            Text(
                server?.isMicro == true
                    ? "CPU와 네트워크가 모두 20% 미만일 때만 회수 대상이에요. 하나만 넘어도 안전해요."
                    : "세 가지가 모두 20% 미만일 때만 회수 대상이에요. 하나만 넘어도 안전해요."
            )
            .font(.system(size: 11)).foregroundStyle(p.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.top, 6)

            HStack(spacing: 8) {
                Button(action: copySSH) {
                    Text(copied ? "복사됨" : "SSH 복사").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7)))
                .disabled(server?.ip == nil)
                GhostButton(p: p, title: "콘솔") {
                    if let url = server?.consoleURL(region: fleet.region) { NSWorkspace.shared.open(url) }
                }
                GhostButton(p: p, title: "설정", action: onSettings)
            }
            .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 12)
        }
        .task(id: serverID) { await fleet.loadMetrics(serverID) }
    }

    /// 갱신 시각 + 둥근 새로고침 버튼: 누르면 지표만 다시 읽는다.
    /// 30초 안에 다시 누르거나 읽는 중이면 눌리지 않는다 (오라클 요청 한도 보호).
    @ViewBuilder private var refreshButton: some View {
        let loading = fleet.metricsLoading.contains(serverID)
        let err = fleet.metricsError[serverID]
        TimelineView(.periodic(from: .now, by: 5)) { ctx in
            let can = fleet.canRefreshMetrics(serverID, now: ctx.date)
            HStack(spacing: 6) {
                Text(refreshLabel(loading: loading, error: err, now: ctx.date))
                    .font(.system(size: 10.5))
                    .foregroundStyle(err != nil && !loading ? p.failText : p.tertiary)
                    .help(err ?? "")
                Button {
                    Task { await fleet.loadMetrics(serverID, force: true) }
                } label: {
                    ZStack {
                        if loading {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .bold))
                        }
                    }
                    .frame(width: 22, height: 22)
                }
                .buttonStyle(
                    FillButtonStyle(
                        bg: p.pillBG, fg: p.muted, hover: p.toggleBG.opacity(1.8),
                        padH: 0, padV: 0, radius: 11)
                )
                .disabled(!can)
                .opacity(can || loading ? 1 : 0.4)
                .help(can ? "지표 새로고침" : "30초에 한 번만 새로고침할 수 있어요")
                .accessibilityLabel("지표 새로고침")
            }
        }
    }

    private func refreshLabel(loading: Bool, error: String?, now: Date) -> String {
        if loading { return "갱신 중" }
        if let error { return Fleet.isThrottled(error) || error.hasPrefix("요청이 많아요") ? "잠시 후 다시" : "못 불러옴" }
        guard let m = metrics else { return "불러오는 중" }
        return updatedLabel(m, now: now)
    }

    private var subtitle: String {
        guard let s = server else { return "" }
        return [s.specLine, s.ip].compactMap { $0 }.joined(separator: " · ")
    }

    private var planLabel: String {
        switch fleet.plan {
        case "PAYG": return "종량제 (PAYG)"
        case "": return "확인 못 함"
        default: return "Always Free"
        }
    }
    private var planNote: String {
        switch fleet.plan {
        case "PAYG": return "회수 대상 아님"
        case "": return "권한 필요"
        default: return "회수 기준 적용"
        }
    }

    private func updatedLabel(_ m: ServerMetrics, now: Date = Date()) -> String {
        let mins = Int(now.timeIntervalSince(m.fetchedAt) / 60)
        let ago = mins < 1 ? "방금 갱신" : "\(mins)분 전 갱신"
        if m.hours < 24 * 7 { return "\(m.hours)시간 분량 · \(ago)" }
        return ago
    }

    private func colors(_ t: Verdict.Tone) -> (Color, Color, Color) {
        switch t {
        case .ok: return (p.successBG, p.successText, p.dotSuccess)
        case .risk: return (p.failBG, p.failText, p.dotFailed)
        case .note: return (p.pillBG, p.text, p.dotStopped)
        }
    }

    private func copySSH() {
        guard let s = server else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s.sshCommand, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }
}

/// 지표 한 줄: 이름·기준 / 값·판정, 아래에 7일 막대와 20% 점선 (막대 꼭대기 = 40%)
private struct MetricRow: View {
    let p: Palette
    let name: String
    let basis: String
    let value: Double?
    let days: [Double?]
    /// 회수 기준에 들어가는 지표인지 (Micro 의 메모리는 아님)
    let counts: Bool

    private let top = 40.0

    var body: some View {
        let ok = (value ?? 0) >= 20
        VStack(spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(name).font(.system(size: 12.5, weight: .semibold))
                    Text(basis).font(.system(size: 10.5)).foregroundStyle(p.text.opacity(0.5)).lineLimit(1)
                }
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(value.map(Fmt.pct) ?? "—").font(.system(size: 15, weight: .semibold)).monospacedDigit()
                    Text(tag).font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(counts && ok ? p.successText : p.text.opacity(0.7))
            }
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(Array(paddedDays.enumerated()), id: \.offset) { _, d in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(barColor(d))
                                .frame(height: geo.size.height * barHeight(d))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    Path { path in
                        let y = geo.size.height * (1 - 20 / top)
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geo.size.width, y: y))
                    }
                    .stroke(p.text.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
            }
            .frame(height: 28)
        }
        .padding(.horizontal, 8).padding(.vertical, 9)
        .background(counts && ok ? p.cardBG : .clear, in: RoundedRectangle(cornerRadius: 10))
    }

    private var tag: String {
        guard value != nil else { return "" }
        if !counts { return "기준 밖" }
        return (value ?? 0) >= 20 ? "안전" : "20% 미만"
    }

    private var paddedDays: [Double?] {
        let d = Array(days.suffix(7))
        return Array(repeating: nil, count: max(0, 7 - d.count)) + d
    }

    private func barHeight(_ v: Double?) -> Double {
        guard let v else { return 0.06 }
        return max(0.06, min(v, top) / top)
    }

    private func barColor(_ v: Double?) -> Color {
        guard let v else { return p.track }
        return counts && v >= 20 ? p.dotSuccess : p.text.opacity(0.22)
    }
}
