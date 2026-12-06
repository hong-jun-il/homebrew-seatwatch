import AppKit
import SwiftUI

// "오라클 계정 연결" 마법사 화면 (팝오버 안). 시작 → 진행 → 완료/실패.

/// 메인 화면 맨 위: 아직 연결 안 됐을 때 보이는 카드
struct ConnectOracleCard: View {
    let p: Palette
    let onConnect: () -> Void

    var body: some View {
        Button(action: onConnect) {
            HStack(spacing: 9) {
                Image(systemName: "link").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.accent).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text("시작하기").font(.system(size: 10, weight: .semibold)).foregroundStyle(p.secondary)
                    Text("오라클 계정을 연결해 주세요").font(.system(size: 12.5, weight: .semibold))
                }
                Spacer(minLength: 0)
                Text("연결 ›").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(p.accent)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(
            FillButtonStyle(
                bg: p.successBG, fg: p.text, hover: p.rowSelectedBG,
                font: .system(size: 12), padH: 0, padV: 0, radius: 9)
        )
        .padding(.horizontal, 12).padding(.top, 12)
    }
}

struct OracleConnectPanel: View {
    let p: Palette
    let onBack: () -> Void
    @Environment(EngineController.self) private var engine
    @State private var setup = OracleSetup.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(
                p: p, title: "오라클 계정 연결",
                onBack: {
                    if setup.phase == .running { return }  // 진행 중에는 취소 버튼으로만 나간다
                    setup.reset()
                    onBack()
                })
            if setup.phase == .idle { intro } else { progress }
        }
    }

    // MARK: 시작 화면

    private var intro: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("브라우저로 한 번 로그인하면 나머지는 앱이 알아서 준비해요.")
                .font(.system(size: 11.5)).foregroundStyle(p.text.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.top, 6)

            VStack(alignment: .leading, spacing: 7) {
                Text("홈 리전").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
                Picker("", selection: $setup.region) {
                    ForEach(OracleSetup.regions, id: \.id) { r in
                        Text("\(r.name) (\(r.id))").tag(r.id)
                    }
                }
                .labelsHidden()
                Text("가입할 때 고른 리전이에요. 무료 서버는 홈 리전에서만 만들 수 있어요. 잘못 고르면 로그인 뒤 알려 드려요.")
                    .font(.system(size: 11)).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16).padding(.top, 14)

            VStack(alignment: .leading, spacing: 6) {
                Text("이렇게 진행돼요").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.secondary)
                ForEach(Array(setup.stepIDs.enumerated()), id: \.offset) { i, s in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                            .frame(width: 16, height: 16).background(p.pillBG, in: Circle())
                        Text(s.title).font(.system(size: 12))
                    }
                }
                Text("API 키는 이 맥(~/.oci)에만 저장되고 다른 곳으로 보내지 않아요. 네트워크는 무료 자원만 만들어요.")
                    .font(.system(size: 11)).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            .padding(10)
            .background(p.cardBG, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 8).padding(.top, 14)

            if !OracleSetup.setupAvailable {
                Text("설정 도구를 찾지 못했어요. 앱을 다시 설치해 주세요.")
                    .font(.system(size: 11.5)).foregroundStyle(p.warnText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.warnBG, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 12).padding(.top, 12)
            }

            Button {
                setup.start()
            } label: {
                Text("브라우저로 로그인").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
            }
            .buttonStyle(FillButtonStyle(bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88), padV: 8))
            .keyboardShortcut(.defaultAction)
            .disabled(!OracleSetup.setupAvailable)
            .opacity(OracleSetup.setupAvailable ? 1 : 0.35)
            .padding(12)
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
                Text(ok ? "\(msg). 이제 자리 찾기를 시작할 수 있어요." : msg)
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
                        if engine.isRemote || !engine.isLive { engine.start() }
                        onBack()
                    } label: {
                        Text("자리 찾기 시작").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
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
