// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit
import HejoCore
import SwiftUI
import UniformTypeIdentifiers

/// 입력창: ＋ · 모델 · 추론 · 허용 · (여백) · 컨텍스트 · 보내기↔정지(한 자리).
/// 받는 직원(본문의 @멘션 → 마지막으로 답한 직원 → 프로젝트 담당)은 자리표시 문구와 손쉬운 사용 이름으로 알리고,
/// 보낼 수 없을 때(`멤버가 아님`·`받는 직원 없음`)만 붉은 안내 한 줄을 보인다.
/// 모델·추론·허용 칩은 `기호 + 값 + 펼침 표시`이고 누르면 칩 위로 선택 창(`ComposerPickerView`)이 뜬다.
/// 파일 끌어다 놓기는 채팅 칸(`ChatDropZone`) 한 곳이 받는다.
/// 글·첨부·전달 상태는 모델(`TerminalModel.drafts`)이 주제별로 메모리에만 들고 있고, 키 규칙은 `ComposerKeyPolicy`에 설정 창 채팅 값(`ChatPreferences.resolve`)을 입힌 것이 정한다.
struct ComposerView: View {
    let model: TerminalModel
    let topic: Topic
    let focusOnAppear: Bool
    let prefix: ComposerPrefix?
    private let connectionID: UUID?
    @Environment(\.isLightTerminal) private var isLight
    @Environment(\.palette) private var palette
    @Local private var caret = 0
    @Local private var caretRequest = CaretRequest()
    @Local private var mentionIndex = 0
    @Local private var dismissedMentionStart: Int?
    @Local private var pickers: ComposerPickerSession

    init(model: TerminalModel, topic: Topic, focusOnAppear: Bool = false, prefix: ComposerPrefix? = nil) {
        self.model = model
        self.prefix = prefix
        self.topic = topic
        self.focusOnAppear = focusOnAppear
        connectionID = model.pluginClient?.connectionID
        _pickers = Local(wrappedValue: ComposerPickerSession(model: model))
    }

    private var draft: TopicDraft { model.draft }
    private var recipient: RecipientDisplay { model.composerRecipient }

    /// 파일 선택기나 편집기가 열린 뒤 연결·주제가 바뀔 수 있다.
    private var isCurrent: Bool {
        model.overlay == nil && !model.writingNewTopic && model.pluginClient?.connectionID == connectionID && model.selectedTopicID == topic.id &&
            (model.presentation.mode == .full || model.lightReady)
    }

    /// 지금 열려 있어야 하는 @ 자동완성(조각과 후보).
    private var mention: (query: MentionQuery, members: [Member])? {
        guard !topic.archived, let query = MentionQuery.detect(text: draft.text, caret: caret),
              query.start != dismissedMentionStart else { return nil }
        let members = MentionQuery.suggestions(for: query.query, members: model.crew)
        return members.isEmpty ? nil : (query, members)
    }

    private var keyContext: ComposerKeyContext {
        ComposerKeyContext(
            mentionOpen: mention != nil, running: model.isRunning, draftIsEmpty: draft.text.isEmpty,
            browsingHistory: draft.isBrowsingHistory)
    }

    var body: some View {
        let recipient = recipient
        let summary = ContextSummary.make(context: model.composer.context)
        let running = model.isRunning
        let preferences = model.chatPreferences
        let enabled = model.composer.profile != nil
        let bindings = ComposerBindings(
            text: Binding(get: { draft.text }, set: { if isCurrent { model.setDraftText($0) } }),
            placeholder: topic.archived ? "보관된 주제예요" : model.isHeadSpaceReadOnly ? Self.readOnlyPlaceholder :
                prefix != nil && recipient.canSend ? "메시지 쓰기" : recipient.placeholder,
            running: running, canSend: model.canSendDraft,
            model: pickers.modelChip.title, reasoning: pickers.reasoningChip.title,
            permission: pickers.permissionChip.title,
            disabledReason: "",
            send: { if isCurrent { model.submit(.sendDraft(ComposerSendHints.buttonMode(preferences, running: running))) } },
            stop: { if isCurrent { model.submit(.stopAll) } },
            usage: summary.percent.map { Double($0) / 100 },
            chooseModel: enabled ? { pickers.toggle(.model) } : nil,
            chooseReasoning: enabled ? { pickers.toggle(.reasoning) } : nil,
            choosePermission: enabled && model.composer.settings != nil ? { pickers.toggle(.permission) } : nil)
        SharedComposer(
            bindings: bindings, editor: inputField(bindings), side: model.offersComposerSwitch ? .chat : nil, prefix: prefix,
            allowsQueuedSend: true, pickers: pickers,
            notice: Self.nextTurnNotice(model), contextHelp: summary.helpText,
            sendHelp: ComposerSendHints.help(preferences, running: running)
        ) {
            if model.isHeadSpaceReadOnly { readOnlyNotice }
            else if let warning = model.draftHeadWarning {
                Text(warning).font(.system(size: 11)).foregroundStyle(TerminalPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
            } else { recipientNotice(recipient) }
            if let failure = model.composer.failure {
                HStack(spacing: 6) {
                    Text(failure).lineLimit(1).help(failure).foregroundStyle(TerminalPalette.error)
                    Button("다시 읽기") {
                        if isCurrent { model.retryComposerSettings() }
                    }
                    .buttonStyle(.hejo).fixedSize().foregroundStyle(palette.accent)
                }
                .font(.system(size: 11))
            }
            deliveryLines
            attachmentRow
            if let session = model.recallChat, !session.start {
                RecallChatControls(model: model, session: session)
            }
        } attachment: {
            ComposerAttachButton(identifier: "composer.attach") { urls in
                guard isCurrent else { return }
                model.submit(.attachURLs(urls))
            }
            .disabled(topic.archived || model.isHeadSpaceReadOnly)
        } context: {
            ContextPopover(model: model, summary: summary, flightCode: topic.flightCode, agent: recipient.title) {
                if isCurrent && recipient.primaryProfile == model.composer.profile { model.submit(.compressContext) }
            }
        }
        // 주제 교체 때 이전 조합 문자·실행 취소 기록과 팝오버를 함께 내린다.
        .id(isLight ? topic.id : nil)
        .overlay(alignment: .topLeading) {
            if let mention {
                ComposerMentionList(members: mention.members, mentionIndex: mentionIndex) {
                    accept($0, mention.query)
                }
                .alignmentGuide(.top) { $0[.bottom] + 6 }
            }
        }
        .foregroundStyle(palette.composerInk)
        .padding(EdgeInsets(top: 0, leading: 12, bottom: 12, trailing: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.recipientAccessibilityLabel(recipient))
        .onAppear { model.composerTargetChanged(profile: recipient.primaryProfile) }
        .onChange(of: recipient.primaryProfile) { _, profile in
            pickers.close()
            model.composerTargetChanged(profile: profile)
        }
        .onChange(of: topic.id) { _, _ in
            pickers.close()
            caret = (model.draft.text as NSString).length
            dismissedMentionStart = nil
            model.composerTargetChanged(profile: model.composerRecipient.primaryProfile)
        }
        .onChange(of: mention?.query) { _, _ in mentionIndex = 0 }
    }

    // MARK: 받는 직원·전달 상태

    static let readOnlyPlaceholder = "헤드가 지정되지 않아 보낼 수 없어요 · 지난 대화는 볼 수 있어요"
    static let readOnlyNoticeText = "헤드가 없어 관제실은 읽기 전용이에요"

    /// 헤드를 해제해 남은 관제실(읽기 전용)의 안내 줄과 [관제실 설정].
    private var readOnlyNotice: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock").font(.system(size: 10))
            Text(Self.readOnlyNoticeText)
            Button("관제실 설정") { model.navigation.openSettings(.controlRoom) }
                .buttonStyle(.hejo)
                .foregroundStyle(palette.accent)
                .accessibilityIdentifier("composer.controlRoomSettings")
        }
        .font(.system(size: 11)).foregroundStyle(palette.composerDim)
    }

    /// 보낼 수 없을 때만 보이는 붉은 안내 한 줄(`멤버가 아님`·`받는 직원 없음`). 보낼 수 있으면 줄이 없다.
    @ViewBuilder private func recipientNotice(_ recipient: RecipientDisplay) -> some View {
        if let notice = Self.recipientNoticeText(recipient) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right").font(.system(size: 10))
                Text(notice).foregroundStyle(TerminalPalette.error)
            }
            .font(.system(size: 11)).foregroundStyle(palette.composerDim)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Self.recipientAccessibilityLabel(recipient))
        }
    }

    /// 받는 직원 안내 줄의 글. 보낼 수 있으면 `nil`(줄 없음).
    static func recipientNoticeText(_ recipient: RecipientDisplay) -> String? {
        recipient.canSend ? nil : recipient.reasonText
    }

    /// 입력창의 손쉬운 사용 이름(`받는 직원 <이름>, <이유>`).
    static func recipientAccessibilityLabel(_ recipient: RecipientDisplay) -> String {
        "받는 직원 \(recipient.title), \(recipient.reasonText)"
    }

    /// 진행 중에 설정을 바꿨을 때 칩 줄에 보이는 안내.
    static func nextTurnNotice(_ model: TerminalModel) -> String? {
        model.settingsChangedWhileRunning && model.isRunning ? "다음 답부터 적용돼요" : nil
    }

    /// 방금 보낸 메시지의 전달 상태(대기·끼워 넣음·진행 중). 끝나면 사라진다.
    @ViewBuilder private var deliveryLines: some View {
        let mode = topic.isCustomer ? draft.deliveryMode : nil
        let lines = DeliveryStatusText.lines(
            deliveries: draft.deliveries, mode: mode, members: model.crew, isLive: model.eventStream == .live,
            queue: model.deliveryQueue, requestedSteer: draft.deliveryMode == .steer, unconfirmed: draft.unconfirmedDeliveryIDs
        )
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
            Text(line).font(.system(size: 11)).foregroundStyle(palette.composerDim)
                .accessibilityLabel("전달 상태 \(line)")
        }
    }

    // MARK: 첨부

    @ViewBuilder private var attachmentRow: some View {
        let attachments = draft.attachments
        if attachments.contains(where: { $0.kind == .file }) {
            let height = AttachmentChipView.rowHeight
            let spacing: CGFloat = 6
            let natural = min(height * 2.5 + 2 * spacing, (height + spacing) * CGFloat(attachments.count) - spacing)
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) {
                    attachmentChips
                }
            }
            .frame(minHeight: isLight ? height : natural, idealHeight: natural, maxHeight: natural)
        } else if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { attachmentChips }
            }
            .frame(height: AttachmentChipView.rowHeight)
        }
    }

    private var attachmentChips: some View {
        ForEach(draft.attachments) { chip in
            AttachmentChipView(chip: chip) { model.removeAttachment(chipID: chip.id) }
        }
    }

}

struct ComposerAttachButton: View {
    let identifier: String
    let onAttach: ([URL]) -> Void

    var body: some View {
        Button(action: pickFiles) { attachLabel }
            .buttonStyle(.hejo)
            .help("파일·이미지 첨부 (한 개 \(AttachmentRules.limitText)까지, 이미지 \(ContractConstants.attachmentMaxImages)개까지)")
            .accessibilityLabel("파일 첨부")
            .accessibilityIdentifier(identifier)
    }

    private var attachLabel: some View {
        Image(systemName: "plus").font(.system(size: 13))
            .padding(.horizontal, 6).frame(height: 28).frame(minWidth: 28)
            .contentShape(Rectangle())
    }

    /// 파일 선택창. 시트 대신 독립 창으로 띄운다(포커스를 빼앗지 않는 패널에서 시트가 막히는 것을 피한다).
    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.begin { response in
            guard response == .OK else { return }
            onAttach(panel.urls)
        }
    }
}

extension ComposerView {
    // MARK: 입력칸

    private func inputField(_ bindings: ComposerBindings) -> ComposerTextView {
        ComposerTextView(
            text: bindings.text.wrappedValue, owner: topic.id, isEditable: !topic.archived, keyContext: keyContext, preferences: model.chatPreferences,
            caretRequest: caretRequest, focusRevision: model.composerFocusRevision,
            onTextChange: { text, newCaret in
                caret = newCaret
                dismissedMentionStart = nil
                bindings.text.wrappedValue = text
            },
            onCaretChange: { caret = $0 },
            onKeyAction: handle,
            onPasteImage: { file in if isCurrent { model.submit(.attach([file])) } },
            onPasteURLs: { urls in if isCurrent { model.submit(.attachURLs(urls)) } },
            focusOnAppear: focusOnAppear)
    }

    /// 키 규칙(`ComposerKeyPolicy`)이 정한 동작을 실행한다.
    private func handle(_ action: ComposerKeyAction) {
        guard isCurrent else { return }
        switch action {
        case .send(let mode): model.submit(.sendDraft(mode))
        case .acceptMention:
            if let mention, mention.members.indices.contains(mentionIndex) { accept(mention.members[mentionIndex], mention.query) }
        case .mentionNext:
            if let mention { mentionIndex = (mentionIndex + 1) % mention.members.count }
        case .mentionPrevious:
            if let mention { mentionIndex = (mentionIndex + mention.members.count - 1) % mention.members.count }
        case .closeMention: dismissedMentionStart = mention?.query.start
        case .stop: model.submit(.stopAll)
        case .historyOlder: model.submit(.historyOlder)
        case .historyNewer: model.submit(.historyNewer)
        case .cycleModel: model.submit(.cycleModel)
        case .cycleReasoning: model.submit(.cycleReasoning)
        case .cyclePermission: model.submit(.cyclePermission)
        case .insertNewline, .passThrough, .cancel: break
        }
    }

    private func accept(_ member: Member, _ query: MentionQuery) {
        let location = model.applyMention(member, query: query)
        caret = location
        caretRequest = CaretRequest(id: caretRequest.id + 1, location: location)
        mentionIndex = 0
    }

}

/// @ 자동완성 목록(↑↓ Enter Tab Esc는 `ComposerKeyPolicy`). 눌러서 고를 수도 있다.
struct ComposerMentionList: View {
    let members: [Member]
    let mentionIndex: Int
    let accept: (Member) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                Button { accept(member) } label: {
                    HStack(spacing: 8) {
                        AvatarView(profile: member.profile, name: member.displayNameOrProfile, size: 18)
                        Text(member.displayNameOrProfile).font(.system(size: 12, weight: .medium))
                        Text("@" + member.profile).font(.mono(11)).foregroundStyle(palette.composerDim)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).frame(height: 26)
                    .background(index == mentionIndex ? palette.composerHover : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.hejo(.row))
                .accessibilityLabel("멘션 \(member.displayNameOrProfile)")
            }
        }
        .padding(6).frame(width: 240)
        .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.composerBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }

}


struct AttachmentChipView: View {
    private static let previewHeight: CGFloat = 56
    static let rowHeight = previewHeight + 12

    let chip: AttachmentChip
    let remove: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        HStack(spacing: 6) {
            Image(nsImage: preview)
                .resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .frame(width: chip.kind == .image ? Self.previewHeight : 40, height: Self.previewHeight)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: chip.name).font(.system(size: 12, weight: .medium))
                    .lineLimit(1).truncationMode(.middle).help(chip.name)
                HStack(spacing: 4) {
                    if chip.isUploading { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                    if chip.isFailed { Image(systemName: "exclamationmark.triangle").accessibilityHidden(true) }
                    Text(verbatim: detail).lineLimit(1).help(detail)
                }
                .font(.system(size: 11)).foregroundStyle(detailColor)
            }
            .frame(maxWidth: chip.kind == .file ? .infinity : 160, alignment: .leading)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.hejo).help("첨부 빼기").accessibilityLabel("첨부 빼기 \(chip.name)")
        }
        .padding(.horizontal, 6).frame(height: Self.rowHeight)
        .background(palette.composerHover, in: shape)
        .overlay(shape.strokeBorder(chip.isFailed ? TerminalPalette.error : palette.composerBorder, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private var preview: NSImage {
        if let data = chip.previewPNG, let image = NSImage(data: data) { return image }
        let type = UTType(filenameExtension: (chip.name as NSString).pathExtension)
            ?? UTType(mimeType: chip.mime) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }

    private var detail: String {
        switch chip.state {
        case .uploading: return "올리는 중…"
        case .uploaded: return AttachmentRules.sizeText(chip.size)
        case .failed(let message): return message
        }
    }

    private var detailColor: Color { chip.isFailed ? TerminalPalette.error : palette.composerDim }
}

private struct ContextPopover: View {
    let model: TerminalModel
    let summary: ContextSummary
    let flightCode: String
    let agent: String
    let compress: () -> Void
    @Environment(\.isLightTerminal) private var isLight

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("컨텍스트").font(.system(size: 11)).foregroundStyle(.secondary)
            ProgressView(value: Double(summary.percent ?? 0), total: 100)
            row("사용", summary.usageText)
            if isLight, let context = model.composer.context,
               let used = context.used, used >= 0, let limit = context.limit, limit > 0 {
                row("남음", "\(TerminalFormat.tokens(max(0, limit - used))) 토큰")
            }
            row("비율", summary.percentText)
            row("이 주제 세션", "\(flightCode) · \(agent)")
            if summary.estimated { Text("추정값이에요").font(.system(size: 11)).foregroundStyle(.secondary) }
            Divider()
            Button(action: compress) {
                HStack(spacing: 6) {
                    if model.isCompressing { ProgressView().controlSize(.mini) }
                    Text(model.isCompressing ? "압축하는 중…" : "대화 압축").font(.system(size: 12, weight: .medium))
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(model.isRunning || model.isCompressing || model.composer.profile == nil)
            .help(model.isRunning ? "답하는 중에는 압축할 수 없어요" : "오래된 대화를 줄여 컨텍스트를 비워요")
            .accessibilityIdentifier("context.compress")
        }
        .padding(12).frame(width: 240)
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack { Text(key).foregroundStyle(.secondary); Spacer(); Text(value).fontWeight(.medium) }.font(.system(size: 12))
    }
}
