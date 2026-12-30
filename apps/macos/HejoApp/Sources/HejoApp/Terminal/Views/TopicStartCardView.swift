// hejo-v1-2 REQ-HV12-03: `+ New Topic`의 "무엇을 할까요?" 질문창. 상태는 모델(`TerminalModel.topicStart`)에 있고 이 뷰는 그리기만 한다.
// 입력칸은 채팅 입력창과 **같은 부품** `ComposerTextView`(여러 줄·편집 명령·한글 조합·보내기 키 설정·붙여넣기 첨부)이고,
// 끌어다 놓기는 채팅 칸과 같은 받는 곳(`chatDrop`: 파일 → 첨부, 글 → 커서 자리), @ 후보는 채팅 입력창과 같은 `MentionQuery`다.
import AppKit
import HejoCore
import SwiftUI

struct TopicStartCardView: View {
    static let width: CGFloat = 460

    let model: TerminalModel
    var inline = false
    @Environment(\.palette) private var palette
    @Environment(\.isLightTerminal) private var light
    @Local private var caret = 0
    @Local private var caretRequest = CaretRequest()
    @Local private var mentionIndex = 0
    @Local private var dismissedMentionStart: Int?
    private var dim: Color { inline && !palette.isDark ? Color(hex: 0x394150) : palette.composerDim }

    var body: some View {
        if let card = model.topicStart {
            if inline {
                content(card)
                    .modifier(ComposerSurface(side: .newTopic))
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
            input(card, recipient: recipient, mention: mention)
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
            HStack(spacing: inline ? 6 : nil) {
                if inline {
                    ComposerAttachButton(identifier: "topicstart.attach") { urls in
                        guard isCurrent(card) else { return }
                        model.submit(.attachURLsToTopicStart(urls))
                    }
                    .disabled(!card.isEditable)
                    if !light {
                        Text("직원 기본 모델").font(.system(size: 12)).foregroundStyle(dim)
                            .lineLimit(1)
                    }
                    recipientMenu(card, recipient: recipient)
                }
                if model.offersSecretTopic { secretToggle(card) }
                if card.isSending { ProgressView().controlSize(.small) }
                Spacer()
                if inline && !card.isLocked {
                    ComposerSendButton(side: .newTopic, enabled: model.canSendTopicStart, size: 32) {
                        if isCurrent(card) { model.submit(.sendTopicStart) }
                    }
                    .accessibilityLabel("새 주제에 보내기").accessibilityIdentifier("topicstart.send")
                } else {
                    ForEach(card.buttons, id: \.self) { button(for: $0, card: card) }
                }
            }
            if card.secret {
                Text(TopicStartText.secretGuide).font(.system(size: 11)).foregroundStyle(dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("topicstart.secret.guide")
            }
        }
        .onChange(of: mention?.query) { _, _ in mentionIndex = 0 }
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
            textColor: NSColor(inline ? palette.composerInk : palette.cardInk), caretColor: inline ? .white : nil,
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
                    Text(TopicStartText.placeholder(recipient))
                        .font(.system(size: 14)).foregroundStyle(dim)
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
            break   // 질문창에는 정지·지난 글·모델·추론·허용 고르기가 없다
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
        Menu {
            ForEach(model.crew, id: \.profile) { member in
                Button(member.displayNameOrProfile) {
                    guard isCurrent(card), model.crew.contains(where: { $0.profile == member.profile }) else { return }
                    accept(member, MentionQuery(start: 0, length: 0, query: ""))
                }
                .disabled(recipient.explicitRecipients?.contains(member.profile) == true)
            }
        } label: {
            Label(recipient.title.isEmpty ? "직원" : recipient.title, systemImage: "person")
                .lineLimit(1).font(.system(size: 12))
        }
        .menuStyle(.borderlessButton).frame(maxWidth: 120)
        .disabled(!card.isEditable || model.crew.isEmpty)
        .help("받는 직원 멘션을 추가해요. 첫 답은 직원 기본 모델을 사용해요.")
        .accessibilityLabel("받는 직원 \(recipient.title), 직원 멘션 추가")
        .accessibilityIdentifier("topicstart.recipient.menu")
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
