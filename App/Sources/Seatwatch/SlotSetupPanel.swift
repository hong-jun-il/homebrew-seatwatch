import SwiftUI

/// 빈 자리의 "찾기"를 누르면 펼쳐지는 사양 고르기 (시안 4a ARM · 4b AMD Micro).
/// ARM 은 남은 무료 한도 안에서 코어·메모리를 고르고, Micro 는 사양이 고정이라 이름·운영체제만 고른다.
struct SlotSetupPanel: View {
    let p: Palette
    let slot: Fleet.Slot
    var onCancel: () -> Void
    var onStart: (SearchTarget) -> Void

    @State private var name: String
    @State private var ocpus: Int
    @State private var memory: Int
    @State private var os: String

    init(p: Palette, slot: Fleet.Slot, onCancel: @escaping () -> Void, onStart: @escaping (SearchTarget) -> Void) {
        self.p = p
        self.slot = slot
        self.onCancel = onCancel
        self.onStart = onStart
        // 기본값: 남은 한도 전부, 예전 설정 화면에 저장해 둔 운영체제
        let o = slot.kind == .arm ? max(1, min(slot.capOCPUs, SearchTarget.arm.ocpus)) : 1
        let m = slot.kind == .arm ? Self.defaultMemory(ocpus: o, capO: slot.capOCPUs, capM: slot.capMemory) : 1
        _name = State(initialValue: slot.targetName)
        _ocpus = State(initialValue: o)
        _memory = State(initialValue: m)
        _os = State(initialValue: AppSettings.legacyOS)
    }

    private var isARM: Bool { slot.kind == .arm }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                CloudGlyph(fill: 0, fillOpacity: 0.4, color: p.fill)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isARM ? "ARM" : "AMD Micro").font(.system(size: 12.5, weight: .semibold))
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(p.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.top, 9).padding(.bottom, 4)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    label("이름")
                    TextField("", text: $name)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(p.fieldBG, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(p.hairline, lineWidth: 0.5))
                }
                if isARM {
                    GridRow {
                        label("코어")
                        HStack(spacing: 2) {
                            ForEach(1...max(1, slot.capOCPUs), id: \.self) { n in
                                Button {
                                    ocpus = n
                                    // 고른 메모리는 그대로 두고, 이 코어 수로 만들 수 없는 값이면 가장 가까운 값으로 맞춘다
                                    memory = min(max(memory, Self.memMin(ocpus: n)), Self.memCap(ocpus: n, slot: slot))
                                } label: {
                                    Text("\(n)코어").font(.system(size: 11.5, weight: .semibold))
                                        .frame(maxWidth: .infinity).padding(.vertical, 4)
                                        .background(
                                            ocpus == n ? Color.white.opacity(p.dark ? 0.16 : 1) : .clear,
                                            in: RoundedRectangle(cornerRadius: 5)
                                        )
                                        .shadow(color: .black.opacity(ocpus == n ? 0.12 : 0), radius: 1, y: 1)
                                        .foregroundStyle(ocpus == n ? p.text : p.muted)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .pointerCursor(ocpus != n)
                            }
                        }
                        .padding(2)
                        .background(p.pillBG, in: RoundedRectangle(cornerRadius: 7))
                    }
                    GridRow {
                        label("메모리")
                        HStack(spacing: 8) {
                            stepButton("−", enabled: memory > Self.memMin(ocpus: ocpus)) { memory -= 1 }
                            Text("\(memory)GB").font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                                .frame(minWidth: 44)
                            stepButton("+", enabled: memory < memCap) { memory += 1 }
                        }
                    }
                } else {
                    GridRow {
                        label("사양")
                        HStack(spacing: 4) {
                            Text("1/8코어 · 1GB").font(.system(size: 12, weight: .semibold))
                            Text("· 고정").font(.system(size: 12)).foregroundStyle(p.secondary)
                        }
                    }
                }
                GridRow {
                    label("운영체제")
                    Picker("", selection: $os) {
                        ForEach(AppSettings.osChoices, id: \.label) { Text($0.label).tag($0.label) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .pointerCursor()
                }
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)

            if isARM {
                Text(note).font(.system(size: 10.5)).foregroundStyle(p.text.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 84).padding(.trailing, 12).padding(.top, 2)
            }

            HStack(spacing: 6) {
                Spacer()
                GhostButton(p: p, title: "취소", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(action: start) {
                    Text("찾기 시작").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(
                    FillButtonStyle(
                        bg: p.primaryBG, fg: p.primaryText, hover: p.primaryBG.opacity(0.88),
                        padH: 12, padV: 6)
                )
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
            .padding(10)
        }
        .background(p.rowSelectedBG, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(p.fill.opacity(0.45), lineWidth: 1))
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    private var subtitle: String {
        isARM
            ? "남은 무료 한도 \(slot.capOCPUs)코어 · \(slot.capMemory)GB"
            : "무료 \(SearchTarget.microFreeCount)대 중 남은 \(slot.capOCPUs)대"
    }

    private var memCap: Int { Self.memCap(ocpus: ocpus, slot: slot) }

    /// 오라클 ARM 은 코어 하나에 메모리가 최소 1GB 라, 메모리는 코어 수보다 적게 고를 수 없다
    static func memMin(ocpus: Int) -> Int { max(1, ocpus) }

    /// 코어를 남기면 남는 코어마다 1GB 씩 남겨 둬야 남은 자리로도 서버를 만들 수 있다
    static func memCap(ocpus: Int, slot: Fleet.Slot) -> Int {
        max(memMin(ocpus: ocpus), slot.capMemory - max(0, slot.capOCPUs - ocpus))
    }

    /// 코어당 6GB, 고를 수 있는 범위 안으로
    private static func defaultMemory(ocpus: Int, capO: Int, capM: Int) -> Int {
        let cap = max(memMin(ocpus: ocpus), capM - max(0, capO - ocpus))
        return min(max(ocpus * 6, memMin(ocpus: ocpus)), cap)
    }

    private var note: String {
        let leftO = slot.capOCPUs - ocpus
        let leftM = slot.capMemory - memory
        if leftO > 0 { return "잡고 나면 남은 \(leftO)코어 · \(leftM)GB가 새 빈 자리로 생겨요." }
        if leftM > 0 { return "코어를 다 쓰면 남은 메모리는 다른 서버에 쓸 수 없어요." }
        return slot.capOCPUs == SearchTarget.armFreeOCPUs
            ? "무료 한도를 전부 써요. 나눠 잡으려면 1\u{2060}코어를 고르세요."  // 1 과 코어가 줄바꿈으로 갈리지 않게
            : "남은 무료 한도를 전부 써요."
    }

    private func label(_ s: String) -> some View {
        Text(s).foregroundStyle(p.secondary).frame(width: 62, alignment: .leading)
    }

    private func stepButton(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).frame(width: 22, height: 22)
        }
        .buttonStyle(FillButtonStyle(bg: p.toggleBG, fg: p.text, hover: p.toggleBG.opacity(1.7), padH: 0, padV: 0, radius: 6))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    private func start() {
        guard !trimmedName.isEmpty else { return }
        onStart(
            SearchTarget(
                kind: slot.kind, name: trimmedName,
                ocpus: isARM ? ocpus : 1, memory: isARM ? memory : 1, os: os))
    }
}
