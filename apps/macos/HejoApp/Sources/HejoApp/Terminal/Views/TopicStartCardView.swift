// hejo-v1-2 REQ-HV12-03: `+ New Topic`의 "무엇을 할까요?" 질문창. 상태는 모델(`TerminalModel.topicStart`)에 있고 이 뷰는 그리기만 한다.
// 입력칸은 채팅 입력창과 **같은 부품** `ComposerTextView`(여러 줄·편집 명령·한글 조합·보내기 키 설정·붙여넣기 첨부)이고,
// 끌어다 놓기는 채팅 칸과 같은 받는 곳(`chatDrop`: 파일 → 첨부, 글 → 커서 자리), @ 후보는 채팅 입력창과 같은 `MentionQuery`다.
import AppKit
import HejoCore
import SwiftUI

struct TopicStartCardView: View {
    static let width: CGFloat = 460

    let model: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var caret = 0
    @Local private var caretRequest = CaretRequest()
    @Local private var mentionIndex = 0
    @Local private var dismissedMentionStart: Int?

    var body: some View {
        if let card = model.topicStart {
            content(card)
        }
    }

    private func content(_ card: TopicStartCard) -> some View {
        let recipient = model.topicStartRecipient
        let mention = mention(card)
        return VStack(alignment: .leading, spacing: 12) {
            Text(TopicStartText.title).font(.system(size: 17, weight: .bold))
                .accessibilityAddTraits(.isHeader)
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
                    if let mention { mentionList(mention.members, query: mention.query).alignmentGuide(.top) { $0[.bottom] + 6 } }
                }
                .zIndex(1)
            if let notice = card.notice {
                Text(notice).font(.system(size: 12)).foregroundStyle(TerminalPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("topicstart.notice")
            }
            HStack {
                if card.isSending { ProgressView().controlSize(.small) }
                Spacer()
                ForEach(card.buttons, id: \.self) { button(for: $0, card: card) }
            }
        }
        .chatDrop(enabled: card.isEditable, cornerRadius: 18) { urls in
            model.submit(.attachURLsToTopicStart(urls))
        }
        .onChange(of: mention?.query) { _, _ in mentionIndex = 0 }
    }

    // MARK: 입력칸

    private func keyContext(_ card: TopicStartCard, mentionOpen: Bool) -> ComposerKeyContext {
        ComposerKeyContext(mentionOpen: mentionOpen, running: false, draftIsEmpty: card.text.isEmpty, browsingHistory: false, escapeCancels: true)
    }

    private func input(_ card: TopicStartCard, recipient: RecipientDisplay, mention: (query: MentionQuery, members: [Member])?) -> some View {
        ComposerTextView(
            text: card.text, isEditable: card.isEditable, keyContext: keyContext(card, mentionOpen: mention != nil),
            preferences: model.chatPreferences, caretRequest: caretRequest, textColor: NSColor(palette.cardInk), maxLines: 8,
            onTextChange: { text, newCaret in
                caret = newCaret
                dismissedMentionStart = nil
                model.setTopicStartText(text)
            },
            onCaretChange: { caret = $0 },
            onKeyAction: { handle($0) },
            onPasteImage: { file in model.submit(.attachToTopicStart([file])) },
            onPasteURLs: { urls in model.submit(.attachURLsToTopicStart(urls)) },
            accessibilityLabel: TopicStartText.inputLabel, accessibilityIdentifier: TopicStartText.inputIdentifier,
            focusOnAppear: true)
            .frame(minHeight: 88, alignment: .top)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.composerBorder, lineWidth: 1))
            .overlay(alignment: .topLeading) {
                if card.text.isEmpty {
                    Text(TopicStartText.placeholder(recipient))
                        .font(.system(size: 14)).foregroundStyle(palette.composerDim)
                        .padding(.top, ComposerTextView.verticalInset + 6).padding(.leading, 10)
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
        case .cancel: model.submit(.dismissOverlay)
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

    private func mentionList(_ members: [Member], query: MentionQuery) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                Button { accept(member, query) } label: {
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

    // MARK: 첨부 표시(이름·지우기)

    private func attachmentRow(_ card: TopicStartCard) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(card.attachments) { file in
                    HStack(spacing: 6) {
                        Image(systemName: file.kind == .image ? "photo" : "doc").font(.system(size: 11))
                        Text(file.name).font(.system(size: 11, weight: .medium)).lineLimit(1).frame(maxWidth: 140, alignment: .leading)
                        Text(AttachmentRules.sizeText(file.data.count)).font(.system(size: 10)).foregroundStyle(palette.composerDim)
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

    @ViewBuilder private func button(for kind: TopicStartButton, card: TopicStartCard) -> some View {
        switch kind {
        case .cancel:
            Button(kind.title) { model.submit(.dismissOverlay) }.keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("topicstart.cancel")
        case .close:
            Button(kind.title) { model.submit(.dismissOverlay) }.keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("topicstart.close")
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
