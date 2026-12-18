import HejoCore
import SwiftUI

/// 초안과 허용 동작은 호출자가 소유한다. 일반 채팅은 전용 키·첨부·선택 창을 주입한다.
struct SharedComposer<Header: View, Attachment: View, Context: View>: View {
    let bindings: ComposerBindings
    let editor: ComposerTextView
    var allowsQueuedSend = false
    var pickers: ComposerPickerSession? = nil
    var notice: String? = nil
    let contextHelp: String
    let sendHelp: String
    @ViewBuilder let header: () -> Header
    @ViewBuilder let attachment: () -> Attachment
    @ViewBuilder let context: () -> Context
    @Local private var showsContext = false
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header()
            styledEditor.frame(minHeight: ComposerTextView.minimumHeight)
                .overlay(alignment: .topLeading) {
                    if bindings.text.wrappedValue.isEmpty {
                        Text(bindings.placeholder)
                            .font(.system(size: 14)).foregroundStyle(palette.composerDim)
                            .padding(.top, ComposerTextView.verticalInset)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            HStack(spacing: 6) {
                attachment()
                chip(.model, pickers?.modelChip ?? ComposerChip(
                    glyph: .otherModel, title: bindings.model, help: "모델"), action: bindings.chooseModel)
                chip(.reasoning, pickers?.reasoningChip ?? ComposerChip(
                    glyph: .reasoning, title: bindings.reasoning, help: "추론"), action: bindings.chooseReasoning)
                chip(.permission, pickers?.permissionChip ?? ComposerChip(
                    glyph: .permission(.ask), title: bindings.permission, help: "권한"), action: bindings.choosePermission)
                if let notice {
                    Text(notice).font(.system(size: 11)).foregroundStyle(palette.composerDim)
                }
                Spacer(minLength: 0)
                contextButton
                sendOrStop
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 12))
        .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(palette.composerBorder, lineWidth: 1))
        .foregroundStyle(palette.composerInk)
    }

    private var styledEditor: ComposerTextView {
        var field = editor
        field.textColor = NSColor(palette.composerInk)
        return field
    }

    // MARK: 보내기·정지

    /// 보내기와 정지는 한 자리다. 진행 중이면 정지 버튼이 되고(Esc도 같다), 그때 보낼 글이 있으면 대기 보내기 버튼이 그 옆에 선다.
    @ViewBuilder private var sendOrStop: some View {
        let canSend = bindings.canSend && (!bindings.running || allowsQueuedSend)
        if bindings.running {
            if canSend { sendButton(enabled: true, size: 26) }
            Button { bindings.stop() } label: {
                Image(systemName: "stop.fill").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(TerminalPalette.amberInk)
                    .frame(width: 32, height: 32).background(Color(hex: 0xF2A900), in: Circle())
            }
            .buttonStyle(.hejo).help("답 멈추기 (Esc)")
            .accessibilityLabel("정지").accessibilityIdentifier("composer.stop")
        } else {
            sendButton(enabled: canSend, size: 32)
        }
    }

    private func sendButton(enabled: Bool, size: CGFloat) -> some View {
        Button { bindings.send() } label: {
            Image(systemName: "arrow.up").font(.system(size: size * 0.44, weight: .bold))
                .foregroundStyle(enabled ? TerminalPalette.amberInk : palette.composerDim)
                .frame(width: size, height: size)
                .background(enabled ? Color(hex: 0xF2A900) : palette.composerVoice, in: Circle())
        }
        .buttonStyle(.hejo).disabled(!enabled).help(sendHelp)
        .accessibilityLabel("보내기").accessibilityIdentifier("composer.send")
    }

    private func chip(_ kind: ComposerPickerKind, _ chip: ComposerChip, action: (() -> Void)?) -> some View {
        let palette = palette
        return Button { action?() } label: {
            HStack(spacing: 5) {
                ComposerGlyphView(glyph: chip.glyph, size: 13)
                Text(chip.title).font(.system(size: 13)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(palette.composerDim)
            }
            .padding(.horizontal, 6).frame(height: 28).frame(minWidth: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hejo).fixedSize(horizontal: pickers != nil, vertical: true)
        .disabled(action == nil)
        .help(action == nil && !bindings.disabledReason.isEmpty ? bindings.disabledReason : chip.help)
        .accessibilityLabel(chip.accessibilityLabel)
        .popover(isPresented: Binding(
            get: { pickers?.openKind == kind },
            set: { if !$0, pickers?.openKind == kind { pickers?.close() } }), arrowEdge: .top) {
            if let pickers { ComposerPickerView(session: pickers, kind: kind, palette: palette) }
        }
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
        .popover(isPresented: $showsContext, arrowEdge: .top, content: context)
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
