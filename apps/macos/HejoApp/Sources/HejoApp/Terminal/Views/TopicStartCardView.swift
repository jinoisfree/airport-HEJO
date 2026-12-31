// hejo-v1-2 REQ-HV12-03: `+ New Topic`의 "무엇을 할까요?" 질문창. 상태는 모델(`TerminalModel.topicStart`)에 있고 이 뷰는 그리기만 한다.
// 입력칸은 채팅 입력창과 **같은 부품** `ComposerTextView`(여러 줄·편집 명령·한글 조합·보내기 키 설정·붙여넣기 첨부)이고,
// 끌어다 놓기는 채팅 칸과 같은 받는 곳(`chatDrop`: 파일 → 첨부, 글 → 커서 자리), @ 후보는 채팅 입력창과 같은 `MentionQuery`다.
import AppKit
import HejoCore
import SwiftUI

struct TopicStartCardView: View {
    static let width: CGFloat = 460

    let model: TerminalModel
    let inline: Bool
    let prefix: ComposerPrefix?
    @Local private var pickers: ComposerPickerSession

    init(model: TerminalModel, inline: Bool = false, prefix: ComposerPrefix? = nil) {
        self.model = model
        self.inline = inline
        self.prefix = prefix
        _pickers = Local(wrappedValue: ComposerPickerSession(model: model, starting: true))
    }

    @Environment(\.palette) private var palette
    @Environment(\.isLightTerminal) private var light
    @Local private var showsRecipients = false
    @Local private var caret = 0
    @Local private var caretRequest = CaretRequest()
    @Local private var mentionIndex = 0
    @Local private var dismissedMentionStart: Int?
    private var dim: Color { inline && !palette.isDark ? Color(hex: 0x394150) : palette.composerDim }

    var body: some View {
        if let card = model.topicStart {
            if inline {
                content(card)
                    .modifier(ComposerSurface())
                    .padding(EdgeInsets(top: 0, leading: 12, bottom: 12, trailing: 12))
            } else {
                content(card)
                    .chatDrop(enabled: card.isEditable, cornerRadius: 18) { urls in
                        model.submit(.attachURLsToTopicStart(urls))
                    }
            }
        }
    }

    private func content(_ card: TopicStartCard) -> some View {
        let recipient = model.topicStartRecipient
        let mention = mention(card)
        return VStack(alignment: .leading, spacing: inline ? 6 : 12) {
            if !inline {
                Text(TopicStartText.title).font(.system(size: 17, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
            }
            if card.isEditable, let line = ComposerView.recipientNoticeText(recipient) {
                Text(line).font(.system(size: 11)).foregroundStyle(TerminalPalette.error)
                    .accessibilityIdentifier("topicstart.recipient")
            }
            if !card.attachments.isEmpty { attachmentRow(card) }
            if let session = model.recallChat, session.start {
                RecallChatControls(model: model, session: session)
            }
            HStack(alignment: .top, spacing: 8) {
                prefix
                input(card, recipient: recipient, mention: mention)
            }
                .overlay(alignment: .topLeading) {
                    if let mention {
                        ComposerMentionList(members: mention.members, mentionIndex: mentionIndex) {
                            guard isCurrent(card), model.topicStart?.text == card.text else { return }
                            accept($0, mention.query)
                        }
                        .alignmentGuide(.top) { $0[.bottom] + 6 }
                    }
                }
                .zIndex(1)
            if let notice = model.topicStartWarning ?? card.notice {
                Text(notice).font(.system(size: 12)).foregroundStyle(TerminalPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("topicstart.notice")
            }
            if case .mentioned(let members) = recipient {
                ForEach(members.dropFirst(), id: \.profile) { member in
                    if let choice = card.settings[member.profile] {
                        let values = [member.displayNameOrProfile, choice.model?.id, choice.reasoning?.rawValue]
                            .compactMap { $0 }.joined(separator: " · ")
                        let permission = choice.permission.map {
                            ComposerGlyph.permission($0).titleText($0.rawValue, palette: palette)
                        }
                        (permission.map { Text("\(values) · \($0)") } ?? Text(verbatim: values))
                            .font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("topicstart.additional.settings")
                    }
                }
            }
            StartControlLayout(hasAttachmentButton: inline) {
                if inline {
                    ComposerAttachButton(identifier: "topicstart.attach") { urls in
                        guard isCurrent(card) else { return }
                        model.submit(.attachURLsToTopicStart(urls))
                    }
                    .disabled(!card.isEditable)
                }
                settingsControls(card, recipient)
                if inline { recipientMenu(card, recipient: recipient) }
                if model.offersSecretTopic { secretToggle(card) }
                if card.isSending { ProgressView().controlSize(.small) }
                if inline && !card.isLocked {
                    ComposerSendButton(side: .newTopic, enabled: model.canSendTopicStart, size: 32) {
                        if isCurrent(card) { model.submit(.sendTopicStart) }
                    }
                    .accessibilityLabel("새 주제에 보내기").accessibilityIdentifier("topicstart.send")
                } else {
                    HStack {
                        ForEach(card.buttons, id: \.self) { button(for: $0, card: card) }
                    }
                }
            }
            if card.secret {
                Text(TopicStartText.secretGuide).font(.system(size: 11)).foregroundStyle(dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("topicstart.secret.guide")
            }
        }
        .task(id: recipient.primaryProfile) {
            pickers.close()
            await pickers.loadStartDefaults()
        }
        .onChange(of: mention?.query) { _, _ in mentionIndex = 0 }
    }

    private func settingsControls(_ card: TopicStartCard, _ recipient: RecipientDisplay) -> some View {
        ComposerControls(pickers: pickers, model: pickers.modelChip.title, reasoning: pickers.reasoningChip.title,
                         permission: pickers.permissionChip.title, disabledReason: "",
                         chooseModel: { pickers.toggle(.model) }, chooseReasoning: { pickers.toggle(.reasoning) },
                         choosePermission: { pickers.toggle(.permission) })
            .disabled(!card.isEditable || recipient.primaryProfile == nil)
    }

    private func isCurrent(_ card: TopicStartCard) -> Bool {
        model.topicStart?.clientMessageID == card.clientMessageID && inline == model.writingNewTopic
    }

    // MARK: 입력칸

    private func keyContext(_ card: TopicStartCard, mentionOpen: Bool) -> ComposerKeyContext {
        ComposerKeyContext(mentionOpen: mentionOpen, running: false, draftIsEmpty: card.text.isEmpty, browsingHistory: false, escapeCancels: true)
    }

    private func input(_ card: TopicStartCard, recipient: RecipientDisplay, mention: (query: MentionQuery, members: [Member])?) -> some View {
        let field = ComposerTextView(
            text: card.text, owner: card.clientMessageID, isEditable: card.isEditable, keyContext: keyContext(card, mentionOpen: mention != nil),
            preferences: model.chatPreferences, caretRequest: caretRequest,
            textColor: NSColor(inline ? palette.composerInk : palette.cardInk), caretColor: nil,
            maxLines: inline ? (light ? 6 : 5) : 8, expandsFromSingleLine: inline && light,
            onTextChange: { text, newCaret in
                guard isCurrent(card) else { return }
                caret = newCaret
                dismissedMentionStart = nil
                model.setTopicStartText(text)
            },
            onCaretChange: { caret = $0 },
            onKeyAction: { if isCurrent(card) { handle($0) } },
            onPasteImage: { file in if isCurrent(card) { model.submit(.attachToTopicStart([file])) } },
            onPasteURLs: { urls in if isCurrent(card) { model.submit(.attachURLsToTopicStart(urls)) } },
            accessibilityLabel: inline ? "New topic, 새 주제 첫 글, " + ComposerView.recipientAccessibilityLabel(recipient) : TopicStartText.inputLabel,
            accessibilityIdentifier: TopicStartText.inputIdentifier,
            focusOnAppear: true,
            onEmptyTab: prefix?.toggle,
            onEditorReady: { editor in
                if !inline && isCurrent(card) { model.topicStartEditor = editor }
            })
        return field
            .frame(minHeight: inline ? (light ? nil : ComposerTextView.minimumHeight) : 88, alignment: .top)
            .padding(.horizontal, inline ? 0 : 10).padding(.vertical, inline ? 0 : 6)
            .background(inline ? Color.clear : palette.composerBackground, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(inline ? .clear : palette.composerBorder, lineWidth: 1))
            .overlay(alignment: .topLeading) {
                if card.text.isEmpty {
                    Text(inline && recipient.canSend ? "메시지 쓰기" : TopicStartText.placeholder(recipient))
                        .font(.system(size: 14)).foregroundStyle(inline ? ComposerPrefix.color(.newTopic, palette) : dim)
                        .lineLimit(inline && light ? 1 : nil)
                        .padding(.top, ComposerTextView.verticalInset + (inline ? 0 : 6)).padding(.leading, inline ? 0 : 10)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .opacity(card.isLocked ? 0.75 : 1)
    }

    private func handle(_ action: ComposerKeyAction) {
        guard let card = model.topicStart else { return }
        let mention = mention(card)
        switch action {
        case .send: model.submit(.sendTopicStart)   // 질문창은 `mode`를 보내지 않는다(계약)
        case .cancel:
            if inline { model.switchComposer(toNew: false) }
            else { model.submit(.dismissOverlay) }
        case .acceptMention:
            if let mention, mention.members.indices.contains(mentionIndex) { accept(mention.members[mentionIndex], mention.query) }
        case .mentionNext:
            if let mention { mentionIndex = (mentionIndex + 1) % mention.members.count }
        case .mentionPrevious:
            if let mention { mentionIndex = (mentionIndex + mention.members.count - 1) % mention.members.count }
        case .closeMention: dismissedMentionStart = mention?.query.start
        case .stop, .historyOlder, .historyNewer, .cycleModel, .cycleReasoning, .cyclePermission, .insertNewline, .passThrough:
            break   // 새 주제의 설정은 선택창에서만 바꾼다.
        }
    }

    // MARK: @ 후보(채팅 입력창과 같은 규칙)

    private func mention(_ card: TopicStartCard) -> (query: MentionQuery, members: [Member])? {
        guard card.isEditable, let query = MentionQuery.detect(text: card.text, caret: caret),
              query.start != dismissedMentionStart else { return nil }
        let members = MentionQuery.suggestions(for: query.query, members: model.crew)
        return members.isEmpty ? nil : (query, members)
    }

    private func accept(_ member: Member, _ query: MentionQuery) {
        let location = model.applyTopicStartMention(member, query: query)
        caret = location
        caretRequest = CaretRequest(id: caretRequest.id + 1, location: location)
        mentionIndex = 0
    }

    // MARK: 첨부 표시(이름·지우기)

    private func attachmentRow(_ card: TopicStartCard) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(card.attachments) { file in
                    HStack(spacing: 6) {
                        Image(systemName: file.kind == .image ? "photo" : "doc").font(.system(size: 11))
                        Text(file.name).font(.system(size: 11, weight: .medium)).lineLimit(1).frame(maxWidth: 140, alignment: .leading)
                        Text(AttachmentRules.sizeText(file.data.count)).font(.system(size: 10)).foregroundStyle(dim)
                        Button { model.submit(.removeTopicStartAttachment(id: file.id)) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        }
                        .buttonStyle(.hejo).disabled(!card.isEditable)
                        .help("첨부 빼기").accessibilityLabel("첨부 빼기 \(file.name)")
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(palette.composerHover, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.composerBorder, lineWidth: 1))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("topicstart.attachment")
                }
            }
        }
    }

    // MARK: 단추

    /// 질문창의 기존 @멘션 규칙으로 받는 직원을 추가한다.
    private func recipientMenu(_ card: TopicStartCard, recipient: RecipientDisplay) -> some View {
        let title = recipient.title.isEmpty ? "직원" : recipient.title
        return Button { showsRecipients = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "person")
                Text(title).fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 12)).padding(.horizontal, 6).frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.hejo)
        .disabled(!card.isEditable || model.crew.isEmpty)
        .help("받는 직원 \(title) · 멘션 추가")
        .accessibilityLabel("받는 직원 \(title), 직원 멘션 추가")
        .accessibilityIdentifier("topicstart.recipient.menu")
        .popover(isPresented: $showsRecipients, arrowEdge: .top) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    ForEach(model.crew, id: \.profile) { member in
                        Button(member.displayNameOrProfile) {
                            showsRecipients = false
                            guard isCurrent(card), model.crew.contains(where: { $0.profile == member.profile }) else { return }
                            accept(member, MentionQuery(start: 0, length: 0, query: ""))
                        }
                        .buttonStyle(.hejo(.row))
                        .disabled(recipient.explicitRecipients?.contains(member.profile) == true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }.frame(width: 260, height: min(320, 64 + CGFloat(model.crew.count) * 32))
        }
    }

    private func secretToggle(_ card: TopicStartCard) -> some View {
        Toggle(TopicStartText.secret, isOn: Binding(get: { card.secret }, set: { if isCurrent(card) { model.setTopicStartSecret($0) } }))
            .toggleStyle(.switch).controlSize(.small).font(.system(size: 12)).fixedSize()
            .disabled(!card.isEditable)
            .accessibilityLabel(TopicStartText.secret)
            .accessibilityIdentifier("topicstart.secret")
    }

    @ViewBuilder private func button(for kind: TopicStartButton, card: TopicStartCard) -> some View {
        switch kind {
        case .cancel, .close:
            let cancel = Button(kind.title) {
                if inline { model.discardLockedStart() }
                else { model.submit(.dismissOverlay) }
            }
            .accessibilityIdentifier(kind == .cancel ? "topicstart.cancel" : "topicstart.close")
            if inline { cancel } else { cancel.keyboardShortcut(.cancelAction) }
        case .send:
            // 보내기 키는 입력칸이 설정 값(Enter·⌘Enter)대로 처리한다. 단추에 Return 단축키를 따로 걸지 않는다(두 번 보내지 않게).
            Button(kind.title) { model.submit(.sendTopicStart) }
                .disabled(!model.canSendTopicStart)
                .accessibilityIdentifier("topicstart.send")
        case .retry:
            Button(kind.title) { model.submit(.retryTopicStart) }
                .disabled(card.phase != .unknownResult)
                .accessibilityIdentifier("topicstart.retry")
        }
    }
}


/// 실제 글자 너비대로 줄을 나누고 마지막 보내기 동작만 오른쪽에 둔다.
private struct StartControlLayout: Layout {
    let hasAttachmentButton: Bool
    private let gap: CGFloat = 6

    private func rows(_ subviews: Subviews, width: CGFloat) -> [[CGSize]] {
        var result: [[CGSize]] = []
        var used: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            var size = view.sizeThatFits(.unspecified)
            // 첨부 단추가 한 줄을 혼자 쓰지 않도록 긴 모델명은 남은 폭에서 줄바꿈한다.
            let limit = hasAttachmentButton && index == 1 ? max(0, width - used) : width
            if size.width > limit { size = view.sizeThatFits(.init(width: limit, height: nil)) }
            if result.isEmpty || used + size.width > width {
                result.append([])
                used = 0
            }
            result[result.count - 1].append(size)
            used += size.width + gap
        }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let lines = rows(subviews, width: width)
        let height = lines.reduce(CGFloat.zero) { $0 + ($1.map(\.height).max() ?? 0) + gap }
        let natural = lines.first?.reduce(CGFloat.zero) { $0 + $1.width + gap } ?? 0
        return CGSize(width: width.isFinite ? width : max(0, natural - gap), height: max(0, height - gap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        var index = 0
        for line in rows(subviews, width: bounds.width) {
            let height = line.map(\.height).max() ?? 0
            var x = bounds.minX
            for size in line {
                if index == subviews.count - 1 { x = bounds.maxX - size.width }
                subviews[index].place(at: CGPoint(x: x, y: y + (height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + gap
                index += 1
            }
            y += height + gap
        }
    }
}
