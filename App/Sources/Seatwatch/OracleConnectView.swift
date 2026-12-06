import AppKit
import SwiftUI

// "오라클 계정 연결" 화면 (팝오버 안, 시안 5b). 연결 방법 고르기 → (브라우저) 진행 → 완료/실패 → 5c 계정 확인.

struct OracleConnectPanel: View {
    let p: Palette
    let onBack: () -> Void
    /// 연결을 마치면 계정 확인 화면(시안 5c)으로
    var onConnected: () -> Void = {}
    @State private var setup = OracleSetup.shared

    /// 연결 방법 (시안 5b)
    enum Mode { case existing, browser }
    @State private var mode: Mode = OracleConfigFile.profiles().isEmpty ? .browser : .existing
    @State private var profile = OracleConfigFile.defaultProfile()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(
                p: p, title: "계정 연결",
                onBack: {
                    if setup.phase == .running { return }  // 진행 중에는 취소 버튼으로만 나간다
                    setup.reset()
                    onBack()
                })
            OnboardingProgress(p: p, step: 1)
            if setup.phase == .idle { intro } else { progress }
        }
    }

    // MARK: 시작 화면 (5b 연결 방법 고르기)

    private var intro: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("연결 방법").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 6)

            VStack(spacing: 6) {
                modeRow(
                    .existing, "이미 있는 설정 파일 사용",
                    "oci CLI를 써봤다면 ~/.oci/config를 그대로 읽어요. 가장 빨라요.")
                modeRow(
                    .browser, "브라우저로 로그인해서 설정",
                    "처음이라면 브라우저로 한 번 로그인하세요. API 키와 네트워크를 앱이 알아서 만들어요.")
            }
            .padding(.horizontal, 12)

            switch mode {
            case .existing: existingFields
            case .browser: browserFields
            }

            HStack(spacing: 8) {
                GhostButton(p: p, title: "취소") { onBack() }
                Button(action: next) {
                    Text(mode == .existing ? "이 설정으로 연결" : "브라우저로 로그인")
                        .font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88)))
                .keyboardShortcut(.defaultAction)
                .disabled(!canNext)
                .opacity(canNext ? 1 : 0.35)
            }
            .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 12)
        }
    }

    private func modeRow(_ m: Mode, _ name: String, _ desc: String) -> some View {
        let on = mode == m
        return HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().strokeBorder(on ? p.fill : p.text.opacity(0.25), lineWidth: 1.5)
                if on { Circle().fill(p.fill).frame(width: 8, height: 8) }
            }
            .frame(width: 16, height: 16).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 12.5, weight: .semibold))
                Text(desc).font(.system(size: 11)).foregroundStyle(p.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(on ? p.rowSelectedBG : .clear, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10).strokeBorder(on ? p.fill : p.hairline, lineWidth: on ? 1.5 : 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture { mode = m }
        .pointerCursor()
    }

    private var existingFields: some View {
        let profiles = OracleConfigFile.profiles()
        let ok = OracleConfigFile.isUsable(profile)
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("파일").foregroundStyle(p.secondary)
                    Text("~/.oci/config").font(.system(size: 12, design: .monospaced))
                }
                GridRow {
                    Text("프로필").foregroundStyle(p.secondary)
                    Picker("", selection: $profile) {
                        ForEach(profiles, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().disabled(profiles.isEmpty)
                }
            }
            .font(.system(size: 11.5))
            HStack(spacing: 6) {
                Circle().fill(ok ? p.dotSuccess : p.dotFailed).frame(width: 6, height: 6)
                Text(
                    profiles.isEmpty
                        ? "설정 파일이 없어요. 브라우저로 로그인해서 설정해 주세요"
                        : ok ? "설정 파일과 키 파일을 찾았어요" : "이 프로필의 키 파일(key_file)을 찾지 못했어요"
                )
                .font(.system(size: 11)).foregroundStyle(p.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.top, 14)
    }

    private var browserFields: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("홈 리전").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
                Picker("", selection: $setup.region) {
                    ForEach(OracleSetup.regions, id: \.id) { r in
                        Text("\(r.name) (\(r.id))").tag(r.id)
                    }
                }
                .labelsHidden()
                Text("가입할 때 고른 리전이에요. 무료 서버는 홈 리전에서만 만들 수 있어요.")
                    .font(.system(size: 11)).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16).padding(.top, 14)

            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(setup.stepIDs.enumerated()), id: \.offset) { i, s in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1)").font(.system(size: 11.5, weight: .bold)).foregroundStyle(p.accent)
                        Text(s.title).font(.system(size: 11.5))
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(p.cardBG, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 12).padding(.top, 12)

            if !OracleSetup.setupAvailable {
                Text("설정 도구를 찾지 못했어요. 앱을 다시 설치해 주세요.")
                    .font(.system(size: 11.5)).foregroundStyle(p.warnText)
                    .padding(.horizontal, 16).padding(.top, 10)
            }
        }
    }

    private var canNext: Bool {
        switch mode {
        case .existing: OracleConfigFile.isUsable(profile)
        case .browser: OracleSetup.setupAvailable
        }
    }

    private func next() {
        switch mode {
        case .existing:
            AppSettings.defaults.set(profile, forKey: AppSettings.Key.profile)
            AppSettings.accountVerified = false  // 확인 화면(5c)을 통과해야 연결된 것으로
            onConnected()
        case .browser:
            setup.start()
        }
    }

    // MARK: 진행·결과 화면

    private var progress: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(setup.stepIDs, id: \.self) { id in
                    let s = setup.steps[id] ?? .init()
                    HStack(alignment: .top, spacing: 9) {
                        icon(s.state).frame(width: 16, height: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(id.title).font(.system(size: 12.5, weight: s.state == .running ? .semibold : .regular))
                                .foregroundStyle(s.state == .pending ? p.secondary : p.text)
                            if !s.msg.isEmpty && s.state != .pending {
                                Text(s.msg).font(.system(size: 11))
                                    .foregroundStyle(s.state == .error ? p.failText : p.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                }
            }
            .padding(.vertical, 4)
            .background(p.cardBG, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 8).padding(.top, 12)

            if case .finished(let ok, let msg) = setup.phase {
                Text(ok ? "\(msg). 마지막으로 계정을 확인할게요." : msg)
                    .font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(ok ? p.successText : p.failText)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ok ? p.successBG : p.failBG, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 12).padding(.top, 10)
            } else if setup.steps[.login]?.state == .running {
                Text("브라우저 창에서 로그인(필요하면 MFA)을 마치면 자동으로 이어져요.")
                    .font(.system(size: 11)).foregroundStyle(p.secondary)
                    .padding(.horizontal, 16).padding(.top, 10)
            }

            HStack(spacing: 8) {
                switch setup.phase {
                case .running:
                    Button {
                        setup.cancel()
                    } label: {
                        Text("취소").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7), padV: 8))
                case .finished(true, _):
                    Button {
                        if (AppSettings.defaults.string(forKey: AppSettings.Key.profile) ?? "").isEmpty {
                            AppSettings.defaults.set("seatwatch", forKey: AppSettings.Key.profile)
                        }
                        setup.reset()
                        onConnected()
                    } label: {
                        Text("다음").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88), padV: 8))
                    .keyboardShortcut(.defaultAction)
                default:
                    Button {
                        setup.reset()
                    } label: {
                        Text("다시 시도").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88), padV: 8))
                    GhostButton(p: p, title: "닫기") {
                        setup.reset()
                        onBack()
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder private func icon(_ s: OracleSetup.StepState) -> some View {
        switch s {
        case .pending: Circle().strokeBorder(p.text.opacity(0.25), lineWidth: 1.5).padding(2)
        case .running: ProgressView().controlSize(.small).scaleEffect(0.7)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(p.dotSuccess)
        case .skip: Image(systemName: "minus.circle").foregroundStyle(p.secondary)
        case .error: Image(systemName: "xmark.circle.fill").foregroundStyle(p.dotFailed)
        }
    }
}

/// ~/.oci/config 읽기 (시안 5b "이미 있는 설정 파일 사용")
enum OracleConfigFile {
    static var path: String { NSHomeDirectory() + "/.oci/config" }

    /// 프로필 이름 → 값들
    static func parse() -> [(name: String, values: [String: String])] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        var out: [(String, [String: String])] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                out.append((String(line.dropFirst().dropLast()), [:]))
            } else if let eq = line.firstIndex(of: "="), !out.isEmpty, !line.hasPrefix("#") {
                let k = line[..<eq].trimmingCharacters(in: .whitespaces)
                let v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                out[out.count - 1].1[k] = v
            }
        }
        return out.map { (name: $0.0, values: $0.1) }
    }

    static func profiles() -> [String] { parse().map(\.name) }

    /// 고를 프로필: 앱 설정 값이 있으면 그것, 없으면 seatwatch → DEFAULT → 첫 번째
    static func defaultProfile() -> String {
        let names = profiles()
        let saved = AppSettings.defaults.string(forKey: AppSettings.Key.profile) ?? ""
        for c in [saved, "seatwatch", "DEFAULT"] where names.contains(c) { return c }
        return names.first ?? ""
    }

    /// 키 파일까지 있어서 바로 쓸 수 있는 프로필인지
    static func isUsable(_ profile: String) -> Bool {
        guard let v = parse().first(where: { $0.name == profile })?.values else { return false }
        if v["security_token_file"] != nil { return false }  // 세션 토큰 프로필은 곧 만료돼서 못 쓴다
        guard let key = v["key_file"], v["user"] != nil, v["fingerprint"] != nil, v["tenancy"] != nil else { return false }
        let expanded = key.hasPrefix("~") ? NSHomeDirectory() + key.dropFirst() : key
        return FileManager.default.fileExists(atPath: expanded)
    }
}
