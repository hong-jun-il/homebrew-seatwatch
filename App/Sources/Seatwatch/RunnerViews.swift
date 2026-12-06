import AppKit
import SwiftUI

// 시안 "Menu Bar Popover v2" 7a·7b·7c 와 3a 의 러너 카드: 요청을 실제로 보내는 곳(이 맥 / 원격 러너)을 고르고 붙인다.

// MARK: - 메인 화면의 러너 카드 (3a)

struct RunnerCard: View {
    let p: Palette
    let onChange: () -> Void
    @Environment(EngineController.self) private var engine

    private var updater: RunnerUpdater { .shared }

    var body: some View {
        let r = Runners.active
        VStack(spacing: 0) {
            card(r)
            // 러너 엔진을 바꾸지 못함 (시안 7b). 연결이 끊긴 동안은 끊김 화면이 따로 있어서 띄우지 않는다
            if r != nil, updater.state == .failed, engine.remoteDownSince == nil {
                HStack(spacing: 9) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("러너 엔진을 바꾸지 못했어요").font(.system(size: 12, weight: .semibold))
                        Text("예전 엔진으로 계속 찾아요").font(.system(size: 11)).opacity(0.85)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("다시 시도") { updater.retry() }
                        .buttonStyle(
                            FillButtonStyle(
                                bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7),
                                font: .system(size: 12, weight: .semibold), padH: 10, padV: 5))
                }
                .foregroundStyle(p.warnText)
                .padding(.leading, 12).padding(.trailing, 10).padding(.vertical, 9)
                .background(p.warnBG, in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 12).padding(.top, 8)
            }
        }
    }

    private func card(_ r: RemoteRunner?) -> some View {
        Button(action: onChange) {
            HStack(spacing: 9) {
                Image(systemName: r == nil ? "laptopcomputer" : "cloud")
                    .font(.system(size: 13)).foregroundStyle(p.accent).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text("러너").font(.system(size: 10, weight: .semibold)).foregroundStyle(p.secondary)
                    Text(r.map { "\($0.name)에서 실행 중" } ?? "이 맥에서 실행 중")
                        .font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    // 러너 엔진을 새 버전으로 바꾸는 중 (시안 7a)
                    if r != nil, updater.state == .updating {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 11, height: 11)
                            Text("엔진을 새 버전으로 바꾸는 중…")
                        }
                        .font(.system(size: 11)).foregroundStyle(p.secondary)
                    }
                }
                Spacer(minLength: 0)
                Text("변경 ›").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(p.accent)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(
            FillButtonStyle(
                bg: p.cardBG, fg: p.text, hover: p.rowSelectedBG,
                font: .system(size: 12), padH: 0, padV: 0, radius: 9)
        )
        .padding(.horizontal, 12).padding(.top, 12)
    }
}

// MARK: - 공용: 뒤로 가기 머리줄

struct PanelHeader: View {
    let p: Palette
    let title: String
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onBack) {
                Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(
                FillButtonStyle(
                    bg: .clear, fg: p.muted, hover: p.ghostHover,
                    font: .system(size: 13), padH: 8, padV: 4, radius: 6)
            )
            .keyboardShortcut(.cancelAction)
            Text(title).font(.system(size: 13, weight: .bold))
            Spacer()
        }
        .padding(.horizontal, 10).padding(.top, 12)
    }
}

// MARK: - 7a 러너 선택

struct RunnerPanel: View {
    let p: Palette
    let onBack: () -> Void
    let onAdd: () -> Void
    var onEdit: (RemoteRunner) -> Void = { _ in }
    @Environment(EngineController.self) private var engine
    @State private var selected: String = AppSettings.remoteHost  // "" = 이 맥
    @State private var runners: [RemoteRunner] = Runners.list
    @State private var pendingDelete: RemoteRunner?
    /// 서버까지 지우는 중이거나 지운 결과 (목록 아래 한 줄)
    @State private var purgeNote: (text: String, failed: Bool)?
    @State private var purging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(p: p, title: "러너", onBack: onBack)
            Text("요청을 실제로 보내는 곳이에요. 맥이 꺼져 있어도 계속 돌리려면 원격 러너를 붙이세요.")
                .font(.system(size: 11.5)).foregroundStyle(p.text.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.top, 6)

            VStack(spacing: 2) {
                row(id: "", name: "이 맥", tag: "기본", sub: "맥이 깨어 있을 때만 돌아요")
                ForEach(runners) { r in
                    row(
                        id: r.host, name: r.name, tag: "원격", sub: runnerSub(r), edit: { onEdit(r) },
                        delete: { pendingDelete = r }
                    )
                    .contextMenu {
                        Button("수정…") { onEdit(r) }
                        Button("목록에서 지우기…", role: .destructive) { pendingDelete = r }
                    }
                }
                Button(action: onAdd) {
                    HStack(spacing: 10) {
                        Text("+").font(.system(size: 15)).frame(width: 16)
                        Text("원격 러너 추가").font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                    }
                    .padding(10).contentShape(Rectangle())
                }
                .buttonStyle(
                    FillButtonStyle(
                        bg: .clear, fg: p.accent, hover: p.rowSelectedBG,
                        font: .system(size: 12.5, weight: .semibold), padH: 0, padV: 0, radius: 10))
            }
            .padding(.horizontal, 8).padding(.top, 12)

            if purging || purgeNote != nil {
                HStack(alignment: .top, spacing: 6) {
                    if purging { ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 11, height: 11) }
                    Text(purging ? "서버에서 지우는 중…" : purgeNote?.text ?? "")
                        .font(.system(size: 11)).foregroundStyle(purgeNote?.failed == true ? p.failText : p.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                .padding(.horizontal, 16).padding(.top, 8)
            }

            Divider().padding(.horizontal, 16).padding(.top, 10)
            Text("한 번에 한 러너만 요청을 보내요. 바꾸면 이전 러너를 멈추고, 다음 시도 시각에 맞춰 새 러너가 이어서 찾아요.")
                .font(.system(size: 11)).foregroundStyle(p.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.top, 12)

            Button {
                let target = runners.first { $0.host == selected }
                if selected != AppSettings.remoteHost { engine.switchRunner(to: target) }
                onBack()
            } label: {
                Text("완료").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
            }
            .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88)))
            .keyboardShortcut(.defaultAction)
            .disabled(selected == AppSettings.remoteHost)  // 지금 러너와 다를 때만 바꿀 수 있다
            .opacity(selected == AppSettings.remoteHost ? 0.35 : 1)
            .padding(12).padding(.top, 2)
        }
        .onAppear {
            // 개발용: SEATWATCH_PREVIEW_DELETE=1 이면 첫 원격 러너의 삭제 확인창을 바로 띄운다 (스크린샷 확인용)
            if ProcessInfo.processInfo.environment["SEATWATCH_PREVIEW_DELETE"] == "1" { pendingDelete = runners.first }
        }
        .alert(
            pendingDelete.map { "‘\($0.name)’ 러너를 지울까요?" } ?? "",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { r in
            Button("서버에서도 지우기", role: .destructive) { delete(r, purge: true) }
            Button("목록에서만 지우기") { delete(r, purge: false) }
            Button("취소", role: .cancel) {}
        } message: { r in
            Text(deleteMessage(r))
        }
    }

    private func deleteMessage(_ r: RemoteRunner) -> String {
        let active = r.host == AppSettings.remoteHost ? "지금 요청을 보내는 러너라, 지우면 이 맥에서 이어서 찾아요.\n\n" : ""
        let last = runners.count == 1 ? " 마지막 러너라 오라클의 러너 전용 키도 지워요." : ""
        return active
            + "서버에서도 지우기: 엔진·키·기록과 자동 실행 설정까지 서버에서 지워요.\(last)\n"
            + "목록에서만 지우기: 서버의 엔진만 꺼 둬요.\n\n서버(가상머신) 자체는 어느 쪽이든 지워지지 않아요."
    }

    private func delete(_ r: RemoteRunner, purge: Bool) {
        let wasActive = r.host == AppSettings.remoteHost
        if wasActive { engine.switchRunner(to: nil) }  // 이전 러너 서비스를 멈추고 이 맥으로
        Runners.remove(r)
        runners = Runners.list
        if selected == r.host { selected = "" }
        let lastRunner = runners.isEmpty
        purgeNote = nil
        if purge { purging = true }
        Task {
            guard purge else {
                // 목록에서 빠진 러너는 앱이 더 이상 멈출 수 없으니, 혹시 켜져 있거나 재부팅 때 켜지지 않게 꺼 둔다 (연결이 안 되면 그냥 넘어감)
                if !wasActive { _ = await Runners.stopEngine(on: r) }
                return
            }
            let serverOK = await Runners.purgeServer(r)
            let keyOK = lastRunner ? await Runners.deleteRunnerKey() : true
            purging = false
            let host = AddRunnerPanel.hostOnly(r.host)
            switch (serverOK, keyOK) {
            case (true, true):
                purgeNote = ("\(host) 에서 지웠어요" + (lastRunner ? " · 러너 전용 키도 지웠어요" : ""), false)
            case (false, _):
                purgeNote = (
                    "\(host) 에 접속하지 못해 서버에서 지우지 못했어요. 그 서버에서 직접 지워 주세요: "
                        + "sudo systemctl disable --now seatwatch && sudo rm -f /etc/systemd/system/seatwatch.service /etc/logrotate.d/seatwatch && rm -rf ~/seatwatch",
                    true
                )
            case (true, false):
                purgeNote = ("\(host) 에서 지웠어요. 러너 전용 키는 지우지 못했어요 (오라클 콘솔 > 사용자 seatwatch-runner > API 키)", true)
            }
        }
    }

    /// 러너 줄 아래 글자: 주소 · 엔진 상태 (시안 7c). 확인한 적 없는 러너는 주소만
    private func runnerSub(_ r: RemoteRunner) -> String {
        switch RunnerUpdater.isUpToDate(r.host) {
        case true?: "\(r.host) · 엔진 최신"
        case false?: "\(r.host) · 고르면 엔진을 새로 바꿔요"
        case nil: "\(r.host) · SSH"
        }
    }

    private func row(
        id: String, name: String, tag: String, sub: String, edit: (() -> Void)? = nil,
        delete: (() -> Void)? = nil
    ) -> some View {
        let on = selected == id
        let active = id == AppSettings.remoteHost
        let dot: Color =
            !active
            ? .clear
            : (engine.isRemote && engine.remoteDownSince != nil) ? p.dotStopped : p.dotRunning
        return Button {
            selected = id
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle().strokeBorder(on ? p.fill : p.text.opacity(0.25), lineWidth: 1.5)
                    if on { Circle().fill(p.fill).frame(width: 8, height: 8) }
                }
                .frame(width: 16, height: 16)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(name).font(.system(size: 12.5, weight: .semibold))
                        Text(tag).font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(p.pillBG, in: Capsule()).foregroundStyle(p.text.opacity(0.6))
                    }
                    Text(sub).font(.system(size: 11)).foregroundStyle(p.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if let edit {
                    Button(action: edit) { Image(systemName: "pencil").font(.system(size: 11, weight: .semibold)) }
                        .buttonStyle(
                            FillButtonStyle(
                                bg: .clear, fg: p.muted, hover: p.ghostHover,
                                font: .system(size: 11), padH: 6, padV: 4, radius: 6)
                        )
                        .help("러너 수정")
                }
                if let delete {
                    // 지우기: 누르면 확인창 (지금 쓰는 러너면 이 맥으로 넘어간다는 안내)
                    Button(action: delete) { Image(systemName: "trash").font(.system(size: 11, weight: .semibold)) }
                        .buttonStyle(
                            FillButtonStyle(
                                bg: .clear, fg: p.failText, hover: p.failBG,
                                font: .system(size: 11), padH: 6, padV: 4, radius: 6)
                        )
                        .help("러너 지우기")
                        .accessibilityLabel("러너 지우기")
                }
                Circle().fill(dot).frame(width: 7, height: 7)
            }
            .padding(10).contentShape(Rectangle())
        }
        .buttonStyle(
            FillButtonStyle(
                bg: on ? p.rowSelectedBG : .clear, fg: p.text, hover: p.rowSelectedBG,
                font: .system(size: 12.5), padH: 0, padV: 0, radius: 10))
    }
}

// MARK: - 7b 원격 러너 추가

struct AddRunnerPanel: View {
    let p: Palette
    /// 수정할 러너. nil 이면 새로 추가.
    var editing: RemoteRunner? = nil
    let onBack: () -> Void
    let onAdded: () -> Void
    @Environment(EngineController.self) private var engine
    @State private var name = ""  // 비워 두면 "원격 러너"로 저장
    @State private var host = ""
    @State private var key = Runners.detectKey()
    @State private var test: Runners.TestResult = .idle
    @State private var loaded = false
    @State private var installer = RunnerInstaller()
    /// 주소를 바꿀 때 예전 서버의 엔진을 끄는 중 / 끄지 못했을 때 안내
    @State private var stoppingOld = false
    @State private var oldStopFailed: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(p: p, title: editing == nil ? "원격 러너 추가" : "러너 수정", onBack: onBack)

            if editing == nil { runnerKeySection }

            section("1 · 연결 방식") {
                HStack(spacing: 3) {
                    modeButton("SSH", on: true)
                    modeButton("Tailscale · 준비 중", on: false).disabled(true).opacity(0.45)
                }
                .padding(3)
                .background(p.pillBG, in: RoundedRectangle(cornerRadius: 9))
                caption("가지고 있는 SSH 키로 연결해요. 추가로 설치할 게 없어요.")
            }

            VStack(alignment: .leading, spacing: 8) {
                field("이름") { TextField("예: 집 서버", text: $name).textFieldStyle(.plain) }
                field("주소") {
                    TextField("사용자@서버 IP (예: ubuntu@1.2.3.4)", text: $host).textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .onChange(of: host) { test = .idle }
                }
                field("SSH 키") {
                    HStack {
                        TextField("~/.ssh/id_ed25519", text: $key).textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .onChange(of: key) { test = .idle }
                        Text("자동 감지").font(.system(size: 11)).foregroundStyle(p.text.opacity(0.5))
                    }
                }
                installBox
                HStack(spacing: 7) {
                    Circle().fill(testDot).frame(width: 7, height: 7)
                    Text(testLabel).font(.system(size: 11.5)).foregroundStyle(testColor).lineLimit(2)
                }
                .frame(minHeight: 18)
                if needsLocalNetwork {
                    // 권한은 앱마다 한 번만 묻는다. 거절했거나 놓쳤으면 시스템 설정에서 켜야 한다
                    Button {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("로컬 네트워크 설정 열기", systemImage: "network")
                            .font(.system(size: 11.5, weight: .semibold)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FillButtonStyle(bg: p.warnBG, fg: p.warnText, hover: p.warnBG.opacity(1.6), padV: 6))
                    Text("시스템 설정 → 개인정보 보호 및 보안 → 로컬 네트워크에서 Seatwatch 를 켠 뒤 다시 시도하세요.")
                        .font(.system(size: 11)).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16).padding(.top, 14)

            HStack(spacing: 8) {
                Button("연결 테스트") {
                    test = .running
                    let h = host.trimmingCharacters(in: .whitespaces)
                    let k = key
                    Task { test = await Runners.test(host: h, key: k) }
                }
                .buttonStyle(
                    FillButtonStyle(
                        bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7),
                        padH: 14, padV: 7)
                )
                .disabled(host.isEmpty || test == .running)

                Button(action: save) {
                    ZStack {
                        Text(oldStopFailed != nil ? "그래도 저장" : editing == nil ? "추가" : "저장")
                            .font(.system(size: 12, weight: .semibold)).opacity(stoppingOld ? 0 : 1)
                        if stoppingOld { ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14) }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88)))
                .disabled(!canSave || stoppingOld)
                .opacity(canSave ? 1 : 0.35)
            }
            .padding(12)
            if stoppingOld, let old = editing {
                Text("예전 서버(\(Self.hostOnly(old.host)))의 엔진을 끄고 있어요")
                    .font(.system(size: 11)).foregroundStyle(p.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            }
            if let msg = oldStopFailed {
                Text(msg)
                    .font(.system(size: 11)).foregroundStyle(p.failText).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            }
        }
        .onAppear {
            guard !loaded, let r = editing else { return }
            loaded = true
            name = r.name
            host = r.host
            key = r.key.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            test = .idle
        }
    }

    /// 이름만 바꿀 때는 테스트 없이 저장. 주소나 키를 바꾸면 연결 테스트를 통과해야 한다.
    private var connectionChanged: Bool {
        guard let r = editing else { return true }
        return host.trimmingCharacters(in: .whitespaces) != r.host
            || (key as NSString).expandingTildeInPath != r.key
    }
    /// 2 · 서버에 설치: 앱이 SSH 로 엔진·러너 전용 열쇠·설정·서비스를 올린다 (원클릭 설치)
    @ViewBuilder private var installBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(editing == nil ? "2 · 서버에 설치" : "다시 설치 (엔진·설정 업데이트)")
                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
            if installer.phase == .idle {
                Button {
                    installer.install(host: host.trimmingCharacters(in: .whitespaces), key: key)
                } label: {
                    Label(editing == nil ? "서버에 설치" : "다시 설치", systemImage: "arrow.down.to.line")
                        .font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7)))
                .disabled(host.isEmpty || !runnerKey.isReady)
                Text(
                    runnerKey.isReady
                        ? "엔진, 러너 전용 키, 앱 설정(사양·간격·디스코드)을 복사하고 자동 실행을 등록해요. 키는 서버의 내 계정만 읽을 수 있게 저장돼요. 시작은 이 러너를 고를 때예요."
                        : "먼저 위에서 러너 전용 키를 만들어 주세요."
                )
                .font(.system(size: 11)).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(RunnerInstaller.StepID.allCases, id: \.self) { id in
                        let st = installer.steps[id] ?? .init()
                        HStack(alignment: .top, spacing: 7) {
                            Image(
                                systemName: st.state == .done
                                    ? "checkmark.circle.fill"
                                    : st.state == .error ? "xmark.circle.fill" : st.state == .running ? "circle.dotted" : "circle"
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(st.state == .error ? p.dotFailed : st.state == .pending ? p.secondary : p.dotSuccess)
                            Text(st.state == .pending || st.msg.isEmpty ? id.title : st.msg)
                                .font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                                .foregroundStyle(st.state == .error ? p.failText : st.state == .pending ? p.secondary : p.text)
                        }
                    }
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(p.cardBG, in: RoundedRectangle(cornerRadius: 9))
                switch installer.phase {
                case .running:
                    Button("취소") { installer.cancel() }
                        .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7), padH: 14, padV: 6))
                case .finished(false, _):
                    Button("다시 시도") { installer.reset() }
                        .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7), padH: 14, padV: 6))
                default: EmptyView()
                }
            }
        }
        .onChange(of: installer.phase) { _, new in
            // 설치가 끝나면 바로 연결 테스트까지
            if case .finished(true, _) = new {
                test = .running
                let h = host.trimmingCharacters(in: .whitespaces)
                let k = key
                Task { test = await Runners.test(host: h, key: k) }
            }
        }
    }

    /// 새로 추가할 때는 러너 전용 열쇠가 있어야 한다 (서버에는 이 열쇠만 올린다)
    private var canSave: Bool {
        !host.isEmpty && (isOK || !connectionChanged) && (editing != nil || runnerKey.isReady)
    }

    @State private var runnerKey = OracleSetup.runnerKey

    /// 0 · 러너 전용 열쇠: 원격 러너를 처음 추가할 때만 보인다
    @ViewBuilder private var runnerKeySection: some View {
        if !runnerKey.isReady || runnerKey.phase != .idle {
            section("0 · 러너 전용 키 만들기 (처음 한 번)") {
                if runnerKey.phase == .idle {
                    Text("서버에는 내 키 대신 \"서버 만들기만 되는\" 키를 올려요. 서버가 털려도 계정의 다른 것은 건드릴 수 없어요. 오라클 계정에 seatwatch-runner 사용자와 그룹·정책이 만들어져요.")
                        .font(.system(size: 11)).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
                    if OracleSetup.isConfigured {
                        Button {
                            runnerKey.start()
                        } label: {
                            Text("브라우저로 로그인해서 만들기").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88)))
                        .disabled(!OracleSetup.setupAvailable)
                    } else {
                        Text("먼저 설정 → 오라클 계정 연결을 마쳐 주세요.")
                            .font(.system(size: 11.5)).foregroundStyle(p.warnText)
                    }
                } else if let keys = runnerKey.pendingKeys {
                    KeyChoicePanel(p: p, keys: keys, user: "seatwatch-runner") {
                        runnerKey.answerKeys($0)
                    } onCancel: {
                        runnerKey.cancel()
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(runnerKey.stepIDs, id: \.self) { id in
                            let st = runnerKey.steps[id] ?? .init()
                            HStack(spacing: 7) {
                                Image(
                                    systemName: st.state == .done || st.state == .skip
                                        ? "checkmark.circle.fill"
                                        : st.state == .error ? "xmark.circle.fill" : st.state == .running ? "circle.dotted" : "circle"
                                )
                                .font(.system(size: 11))
                                .foregroundStyle(st.state == .error ? p.dotFailed : st.state == .pending ? p.secondary : p.dotSuccess)
                                Text(st.state == .pending || st.msg.isEmpty ? id.title : st.msg)
                                    .font(.system(size: 11.5)).lineLimit(2)
                                    .foregroundStyle(st.state == .error ? p.failText : st.state == .pending ? p.secondary : p.text)
                            }
                        }
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.cardBG, in: RoundedRectangle(cornerRadius: 9))
                    switch runnerKey.phase {
                    case .running:
                        Button(runnerKey.cancelling ? "취소하는 중…" : "취소") { runnerKey.cancel() }
                            .disabled(runnerKey.cancelling)
                            .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7), padH: 14, padV: 6))
                    case .finished(true, _):
                        Text("러너 전용 키를 준비했어요").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(p.successText)
                    case .finished(false, let msg):
                        HStack {
                            Text(msg).font(.system(size: 11)).foregroundStyle(p.failText).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button(runnerKey.resultCode == "auth_mismatch" ? "처음부터 다시" : "다시 시도") {
                                let again = runnerKey.resultCode == "auth_mismatch"
                                runnerKey.reset()
                                if again { runnerKey.start(reset: true) }
                            }
                            .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7), padH: 10, padV: 5))
                        }
                    default: EmptyView()
                    }
                }
            }
        }
    }

    private func save() {
        let new = RemoteRunner(
            name: name.isEmpty ? "원격 러너" : name,
            host: host.trimmingCharacters(in: .whitespaces),
            key: (key as NSString).expandingTildeInPath)
        guard let old = editing else {
            Runners.add(new)
            onAdded()
            return
        }
        guard old.host != new.host else {
            Runners.replace(old, with: new)
            // 지금 쓰는 러너의 키를 바꿨으면 새 키로 다시 붙는다
            if old.host == AppSettings.remoteHost {
                Runners.setActive(new)
                if connectionChanged { engine.reconnectNow() }
            }
            onAdded()
            return
        }
        // 주소를 바꿨으면 예전 서버의 엔진부터 끈다. 안 끄면 두 서버가 한 계정으로 같이 요청한다 (429·서버 두 대)
        if oldStopFailed != nil {  // "그래도 저장": 끄지 못한 채로 진행
            finishMove(old, new)
            return
        }
        stoppingOld = true
        Task {
            let ok = await Runners.stopEngine(on: old)
            stoppingOld = false
            if ok {
                finishMove(old, new)
            } else {
                oldStopFailed =
                    "예전 서버(\(Self.hostOnly(old.host)))에 접속하지 못해 엔진을 끄지 못했어요. 그 서버에서 sudo systemctl disable --now seatwatch 로 직접 꺼 주세요."
            }
        }
    }

    /// user@주소 에서 주소만
    static func hostOnly(_ host: String) -> String { host.split(separator: "@").last.map(String.init) ?? host }

    private func finishMove(_ old: RemoteRunner, _ new: RemoteRunner) {
        let wasActive = old.host == AppSettings.remoteHost
        Runners.replace(old, with: new)
        // 지금 쓰던 러너면 새 서버로 넘긴다: 찾는 대상·설정을 새 서버에 맞추고 켠다
        if wasActive { engine.switchRunner(to: new) }
        onAdded()
    }

    /// 연결 테스트나 설치가 로컬 네트워크 권한 문제로 막혔는지
    private var needsLocalNetwork: Bool {
        let hint = RunnerInstaller.Result.localNetworkHint
        if case .fail(let m) = test, m.contains(hint) { return true }
        if case .finished(false, let m) = installer.phase, m.contains(hint) { return true }
        return false
    }

    private var isOK: Bool { if case .ok = test { return true } else { return false } }
    private var testLabel: String {
        switch test {
        case .idle: return "연결 테스트를 먼저 해주세요"
        case .running: return "연결 확인 중…"
        case .ok(let s), .fail(let s): return s
        }
    }
    private var testColor: Color {
        switch test {
        case .ok: return p.successText
        case .fail: return p.failText
        default: return p.secondary
        }
    }
    private var testDot: Color {
        switch test {
        case .ok: return p.dotSuccess
        case .running: return .hex(0xD29A3A)
        case .fail: return p.dotFailed
        case .idle: return p.text.opacity(0.18)
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
            content()
        }
        .padding(.horizontal, 16).padding(.top, 14)
    }

    private func caption(_ s: String) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
            content()
                .font(.system(size: 12))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(p.fieldBG, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.hairline, lineWidth: 0.5))
        }
    }

    private func modeButton(_ title: String, on: Bool) -> some View {
        Text(title).font(.system(size: 11.5, weight: .semibold))
            .frame(maxWidth: .infinity).padding(.vertical, 5)
            .background(on ? AnyShapeStyle(p.copyBG) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 6))
            .shadow(color: on ? .black.opacity(0.12) : .clear, radius: 1, y: 1)
    }
}

// MARK: - 7c 연결 끊김 배너

struct DisconnectedBanner: View {
    let p: Palette
    @Environment(EngineController.self) private var engine

    var body: some View {
        let mins = Int((engine.now.timeIntervalSince(engine.remoteDownSince ?? engine.now)) / 60)
        VStack(alignment: .leading, spacing: 3) {
            Text(mins >= 1 ? "러너에서 \(mins)분째 응답이 없어요" : "러너가 응답하지 않아요")
                .font(.system(size: 12, weight: .semibold))
            Text("러너는 서버에서 계속 돌고 있을 수 있어요. 서버를 잡으면 디스코드로 알려드려요.")
                .font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(p.warnBG, in: RoundedRectangle(cornerRadius: 10))
        .foregroundStyle(p.warnText)
        .padding(.horizontal, 12).padding(.top, 12)
    }
}
