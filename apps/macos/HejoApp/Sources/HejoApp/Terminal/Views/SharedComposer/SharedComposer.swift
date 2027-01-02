import HejoCore
import SwiftUI

/// 초안과 허용 동작은 호출자가 소유한다. 일반 채팅은 전용 키·첨부·선택 창을 주입한다.
struct SharedComposer<Header: View, Attachment: View, Context: View>: View {
    let bindings: ComposerBindings
    let editor: ComposerTextView
    var side: ComposerSide? = nil
    var prefix: ComposerPrefix? = nil
    var allowsQueuedSend = false
    var pressTime: () -> ContinuousClock.Instant = { .now }
    var showsModelControls = true
    var pickers: ComposerPickerSession? = nil
    var notice: String? = nil
    let contextHelp: String
    let sendHelp: String
    @ViewBuilder let header: () -> Header
    @ViewBuilder let attachment: () -> Attachment
    @ViewBuilder let context: () -> Context
    @Local private var showsContext = false
    @Local private var input = ComposerInputReference()
    @Environment(\.palette) private var palette
    @Environment(\.isLightTerminal) private var isLight
    @Environment(\.composerCompositionChanged) private var compositionChanged

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header()
            HStack(alignment: .top, spacing: 8) {
                prefix
                styledEditor.frame(minHeight: isLight ? nil : ComposerTextView.minimumHeight)
                    .overlay(alignment: .topLeading) {
                        if bindings.text.wrappedValue.isEmpty {
                            Text(bindings.placeholder)
                                .font(.system(size: 14)).foregroundStyle(prefix.map { ComposerPrefix.color($0.side, palette) } ?? palette.composerDim)
                                .lineLimit(isLight ? 1 : nil)
                                .padding(.top, ComposerTextView.verticalInset)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
            }
            if isLight { nextTurnNotice }
            HStack(spacing: 6) {
                attachment()
                if showsModelControls {
                    ComposerControls(pickers: pickers, model: bindings.model, reasoning: bindings.reasoning,
                                     permission: bindings.permission, disabledReason: bindings.disabledReason,
                                     chooseModel: bindings.chooseModel, chooseReasoning: bindings.chooseReasoning,
                                     choosePermission: bindings.choosePermission, notice: isLight ? nil : notice)
                }
                Spacer(minLength: 0)
                if showsModelControls { contextButton }
                sendOrStop
            }
        }
        .modifier(ComposerSurface())
    }

    private var styledEditor: ComposerTextView {
        var field = editor
        field.reportsMarkedText = allowsQueuedSend || compositionChanged != nil
        field.onCompositionChange = compositionChanged
        field.textColor = NSColor(palette.composerInk)
        field.onEmptyTab = prefix?.toggle
        let ready = field.onEditorReady
        field.onEditorReady = { [input] coordinator in
            input.coordinator = coordinator
            ready?(coordinator)
        }
        if isLight {
            field.expandsFromSingleLine = true
            field.maxLines = 6
        }
        return field
    }

    @ViewBuilder private var nextTurnNotice: some View {
        if let notice {
            Text(notice).font(.system(size: 11)).foregroundStyle(palette.composerDim)
        }
    }

    // MARK: 보내기·정지

    private var sendOrStop: some View {
        // 첨부 상태는 보내기 가능 여부만 바꾼다. 대기 전송이 없는 화면은 정지를 유지한다.
        let empty = bindings.text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let stopping = bindings.running && (!allowsQueuedSend || empty)
        // 단추 누름은 초점을 옮기지 않는다. 조합 중인 마지막 글자를 확정한 뒤 보낸다(조합 중 Enter는 키 규칙이 막는다).
        let send = { [input, bindings] in
            input.coordinator?.textView?.finishMarkedTextForTransition()
            bindings.send()
        }
        return ComposerSendButton(side: side, enabled: stopping || bindings.canSend, size: 32,
                                  stopping: stopping, pressTime: pressTime,
                                  action: stopping ? bindings.stop : send)
            .help(stopping ? "답 멈추기 (Esc)" : sendHelp)
            .accessibilityLabel(stopping ? "정지" : "보내기")
            .accessibilityIdentifier(stopping ? "composer.stop" : "composer.send")
    }

    private var contextButton: some View {
        Button { showsContext.toggle() } label: {
            ZStack {
                Circle().stroke(palette.composerTrack, lineWidth: 2.2)
                Circle().trim(from: 0, to: CGFloat(bindings.usageFraction ?? 0))
                    .stroke(palette.composerArc, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 16, height: 16).padding(6)
        }
        .buttonStyle(.hejo)
        .help(contextHelp)
        .accessibilityLabel("컨텍스트 " + bindings.usageLabel)
        .accessibilityIdentifier("composer.context")
        .popover(isPresented: $showsContext, arrowEdge: .top, content: context)
    }
}

@MainActor
private final class ComposerInputReference {
    weak var coordinator: ComposerTextView.Coordinator?
}

private struct ComposerCompositionChangedKey: EnvironmentKey {
    static let defaultValue: (@MainActor (UUID, Bool) -> Void)? = nil
}

extension EnvironmentValues {
    var composerCompositionChanged: (@MainActor (UUID, Bool) -> Void)? {
        get { self[ComposerCompositionChangedKey.self] }
        set { self[ComposerCompositionChangedKey.self] = newValue }
    }
}

struct ComposerControls: View {
    let pickers: ComposerPickerSession?
    let model: String
    let reasoning: String
    let permission: String
    let disabledReason: String
    let chooseModel: (() -> Void)?
    let chooseReasoning: (() -> Void)?
    let choosePermission: (() -> Void)?
    var notice: String? = nil
    @Environment(\.palette) private var palette
    @Environment(\.isLightTerminal) private var isLight

    var body: some View {
        if pickers?.starting == true {
            pickerChips
        } else if isLight {
            // 첨부·사용량·보내기·정지를 배치하고 남은 실제 폭에만 맞춘다.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { pickerChips }.fixedSize()
                compactPickers
            }
        } else if pickers != nil {
            // 이름이 길어도 채팅 칸을 밀어내지 않게 차례로 줄인다: 그대로 → 모델 이름만 줄임 → 추론과 기본 허용만 메뉴로.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { pickerChips; nextTurnNotice }.fixedSize()
                VStack(alignment: .leading, spacing: 2) {
                    nextTurnNotice
                    HStack(spacing: 6) {
                        chip(.model, modelChip, action: chooseModel, compact: true).frame(idealWidth: Self.shortModelWidth)
                        settingChips
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    nextTurnNotice
                    compactPickers
                }
            }
        } else {
            pickerChips
            nextTurnNotice
        }
    }

    @ViewBuilder private var nextTurnNotice: some View {
        if let notice {
            Text(notice).font(.system(size: 11)).foregroundStyle(palette.composerDim)
        }
    }

    private var modelChip: ComposerChip {
        pickers?.modelChip ?? ComposerChip(glyph: .otherModel, title: model, help: "모델")
    }

    /// 모델 이름을 줄여서라도 추론·허용 버튼을 함께 둘 때 모델 버튼에 필요한 너비.
    private static var shortModelWidth: CGFloat { 110 }

    private var showsPermissionInCompactRow: Bool {
        guard case .permission(let mode) = pickers?.permissionChip.glyph else { return false }
        return mode != .ask || pickers?.permissionUnapplied == true
    }

    private var compactPickers: some View {
        let dense = showsPermissionInCompactRow
        return HStack(spacing: dense ? 3 : 6) {
            chip(.model, modelChip, action: chooseModel, compact: true, dense: dense)
            settingsMenu
            if dense { permissionButton(dense: true) }
        }
    }

    @ViewBuilder private var pickerChips: some View {
        chip(.model, modelChip, action: chooseModel)
        settingChips
    }

    @ViewBuilder private var settingChips: some View {
        chip(.reasoning, pickers?.reasoningChip ?? ComposerChip(
            glyph: .reasoning, title: reasoning, help: "추론"), action: chooseReasoning)
        permissionButton()
    }

    private func permissionButton(dense: Bool = false) -> some View {
        chip(.permission, ComposerChip(
            glyph: pickers?.permissionChip.glyph ?? .permission(.ask), title: permission,
            help: pickers?.permissionChip.help ?? "권한"), action: choosePermission, dense: dense)
    }

    /// 메뉴에서는 설정을 바꾸지 않고, 각 칩과 같은 선택 창을 연다.
    private var settingsMenu: some View {
        let includePermission = !showsPermissionInCompactRow
        let label = includePermission ? "추론 \(reasoning) · 권한 \(permission)" : "추론 \(reasoning)"
        return Menu {
            Button("추론 능력 · \(reasoning)") { chooseReasoning?() }
                .disabled(chooseReasoning == nil)
            if includePermission {
                Button("허용 정도 · \(permission)") { choosePermission?() }
                    .disabled(choosePermission == nil)
            }
        } label: {
            Image(systemName: "slider.horizontal.3").font(.system(size: 14))
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(chooseReasoning == nil && (!includePermission || choosePermission == nil))
        .help(label).accessibilityLabel(label).accessibilityIdentifier("composer.settings")
        .popover(isPresented: Binding(
            get: { pickers?.openKind == .reasoning || (includePermission && pickers?.openKind == .permission) },
            set: { if !$0, pickers?.openKind == .reasoning || (includePermission && pickers?.openKind == .permission) { pickers?.close() } }), arrowEdge: .top) {
            if let pickers, let kind = pickers.openKind, kind != .model {
                ComposerPickerView(session: pickers, kind: kind, palette: palette)
            }
        }
    }

    private func chip(_ kind: ComposerPickerKind, _ chip: ComposerChip, action: (() -> Void)?, compact: Bool = false, dense: Bool = false) -> some View {
        let palette = palette
        let wrapping = pickers?.starting == true
        let unapplied = kind == .permission && pickers?.permissionUnapplied == true
        let help = compact || wrapping || unapplied ? chip.title + " · " + chip.help : chip.help
        // 좁은 줄에서만 미적용 문구를 기호로 줄인다. 도움말과 화면 읽기는 원래 이름을 쓴다.
        let title: String
        if dense, case .permission(let mode) = chip.glyph { title = mode.rawValue }
        else { title = chip.title }
        return Button { action?() } label: {
            HStack(spacing: dense ? 3 : 5) {
                if !dense { ComposerGlyphView(glyph: chip.glyph, size: 13) }
                chip.glyph.titleText(title, palette: palette).font(.system(size: 13)).lineLimit(wrapping ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                if dense && unapplied {
                    Image(systemName: "exclamationmark.circle").font(.system(size: 11))
                } else {
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(palette.composerDim)
                }
            }
            .padding(.horizontal, dense ? 3 : 6).frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hejo).fixedSize(horizontal: pickers != nil && !compact && !wrapping, vertical: true)
        .disabled(action == nil)
        .help(action == nil && !disabledReason.isEmpty ? disabledReason : help)
        .accessibilityLabel(chip.accessibilityLabel)
        .accessibilityIdentifier("composer.\(kind)")
        .popover(isPresented: Binding(
            get: { pickers?.openKind == kind },
            set: { if !$0, pickers?.openKind == kind { pickers?.close() } }), arrowEdge: .top) {
            if let pickers { ComposerPickerView(session: pickers, kind: kind, palette: palette) }
        }
    }

}

struct ComposerSurface: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18)
        content
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 12))
            .background(palette.composerBackground, in: shape)
            .overlay(shape.strokeBorder(palette.composerBorder, lineWidth: 1))
            .foregroundStyle(palette.composerInk)
    }
}

struct ComposerSendButton: View {
    let side: ComposerSide?
    let enabled: Bool
    let size: CGFloat
    var stopping = false
    var pressTime: () -> ContinuousClock.Instant = { .now }
    let action: () -> Void
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion
    @Local private var acceptedFrom: ContinuousClock.Instant?
    @GestureState private var tracking = false
    @Local private var press = ComposerPress()

    var body: some View {
        let lightSide = side != nil && !palette.isDark
        let ink = lightSide ? Color.white : (enabled ? side?.ink ?? TerminalPalette.amberInk : side?.fill ?? palette.composerDim)
        let tint = lightSide ? Color(hex: side == .newTopic ? 0x222630 : 0x895000) : (side?.fill ?? Color(hex: 0xF2A900))
        let muted = lightSide ? tint.opacity(0.4) : palette.composerVoice
        return Button {
            // 키보드와 손쉬운 사용은 포인터를 누른 시각이 없다.
            if let acceptedFrom, (press.start ?? pressTime()) < acceptedFrom { return }
            action()
        } label: {
            ZStack {
                Image(systemName: "arrow.up").font(.system(size: size * 0.44, weight: .bold))
                    .foregroundStyle(ink).opacity(stopping ? 0 : 1)
                Image(systemName: "stop.fill").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(TerminalPalette.amberInk).opacity(stopping ? 1 : 0)
            }
            .frame(width: size, height: size)
            .background(stopping ? Color(hex: 0xF2A900) : (enabled ? tint : muted), in: Circle())
            .overlay(Circle().strokeBorder(enabled ? palette.composerBorder : side?.rim ?? .clear,
                                           lineWidth: enabled || lightSide ? 0 : 1))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: stopping)
        }
        .buttonStyle(.hejo).disabled(!enabled)
        .onChange(of: stopping) { _, toStop in
            acceptedFrom = pressTime() + (toStop ? .milliseconds(500) : .zero)
        }
        // isPressed는 단추 밖에서 꺼진다. 손을 떼거나 취소할 때까지 처음 누른 시각을 유지한다.
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .updating($tracking) { _, down, _ in
                if !down { press.start = pressTime() }
                down = true
            })
        .onChange(of: tracking) { _, down in
            if !down { press.finish() }
        }
    }
}

@MainActor
private final class ComposerPress {
    var start: ContinuousClock.Instant?

    func finish() {
        // 제스처가 Button보다 먼저 종료돼도 같은 이벤트의 동작 판정까지 시작 시각을 보존한다.
        let previous = start
        DispatchQueue.main.async { [weak self] in
            if self?.start == previous { self?.start = nil }
        }
    }
}

extension ComposerBindings {
    var usageFraction: Double? {
        guard let usage, (0...1).contains(usage) else { return nil }
        return usage
    }

    var usageLabel: String {
        usageFraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "알 수 없음"
    }

    @MainActor
    var basicEditor: ComposerTextView {
        ComposerTextView(
            text: text.wrappedValue, isEditable: true,
            keyContext: ComposerKeyContext(running: running, draftIsEmpty: text.wrappedValue.isEmpty),
            preferences: nil, caretRequest: CaretRequest(),
            onTextChange: { value, _ in text.wrappedValue = value },
            onCaretChange: { _ in },
            onKeyAction: { action in
                switch action {
                case .send where canSend && !running: send()
                case .stop where running: stop()
                default: break
                }
            }, onPasteImage: pasteImage, onPasteURLs: pasteURLs)
    }
}

extension SharedComposer where Header == ComposerHeader, Attachment == ComposerPlus, Context == ComposerUsage {
    init(bindings: ComposerBindings) {
        self.init(
            bindings: bindings, editor: bindings.basicEditor,
            contextHelp: "컨텍스트 " + bindings.usageLabel, sendHelp: "보내기 (↩)",
            header: { ComposerHeader(bindings: bindings) },
            attachment: { ComposerPlus(bindings: bindings) },
            context: { ComposerUsage(bindings: bindings) })
    }
}

/// 공통 입력창의 머리: 붙인 사진 칩 줄과 보낼 수 없는 이유.
struct ComposerHeader: View {
    let bindings: ComposerBindings

    var body: some View {
        if !bindings.photos.isEmpty {
            ComposerPhotoStrip(photos: bindings.photos, remove: bindings.removePhoto)
        }
        ComposerReason(reason: bindings.disabledReason)
    }
}

/// 붙인 사진 칩. 축소본과 지우기 버튼만 있다.
struct ComposerPhotoStrip: View {
    let photos: [ComposerPhoto]
    let remove: ((String) -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(photos) { photo in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let preview = photo.preview {
                                Image(nsImage: preview).resizable().scaledToFill()
                            } else {
                                Image(systemName: "photo").font(.system(size: 20)).foregroundStyle(palette.composerDim)
                            }
                        }
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.composerBorder, lineWidth: 1))
                        if let remove {
                            Button { remove(photo.id) } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                            }
                            .buttonStyle(.hejo).padding(2)
                            .help("사진 빼기").accessibilityLabel("사진 빼기 " + photo.name)
                        }
                    }
                    .help(photo.name)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("붙인 사진 " + photo.name)
                }
            }
        }
        .accessibilityIdentifier("composer.photos")
    }
}

struct ComposerReason: View {
    let reason: String
    @Environment(\.palette) private var palette

    var body: some View {
        if !reason.isEmpty {
            Text(reason).font(.system(size: 11)).foregroundStyle(palette.composerDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ComposerPlus: View {
    let bindings: ComposerBindings

    var body: some View {
        Button { bindings.attach?() } label: {
            Image(systemName: "plus").font(.system(size: 13))
                .padding(.horizontal, 6).frame(height: 28).frame(minWidth: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.hejo)
        .disabled(bindings.attach == nil)
        .help(bindings.attach == nil ? bindings.disabledReason : (bindings.pasteImage != nil ? "사진 첨부" : "파일 첨부"))
        .accessibilityLabel("파일 첨부").accessibilityIdentifier("composer.attach")
    }
}

struct ComposerUsage: View {
    let bindings: ComposerBindings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("컨텍스트 " + bindings.usageLabel)
            Button("대화 압축") { bindings.compact?() }
                .disabled(bindings.compact == nil || bindings.running)
                .help(bindings.compact == nil ? bindings.disabledReason : "대화 압축")
                .accessibilityIdentifier("context.compress")
        }
        .padding(12)
    }
}
