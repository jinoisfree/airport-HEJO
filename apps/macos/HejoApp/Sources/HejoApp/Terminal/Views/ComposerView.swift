// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit
import HejoCore
import SwiftUI
import UniformTypeIdentifiers

/// 입력창: ＋ · 모델 · 추론 · 허용 · (여백) · 컨텍스트 · 보내기↔정지(한 자리).
/// 받는 직원은 본문의 @멘션 → 마지막으로 답한 직원 → 프로젝트 담당 순으로 미리 보여 준다.
/// 글·첨부·전달 상태는 모델(`TerminalModel.drafts`)이 주제별로 메모리에만 들고 있고, 키 규칙은 `ComposerKeyPolicy`에 설정 창 채팅 값(`ChatPreferences.resolve`)을 입힌 것이 정한다.
struct ComposerView: View {
    let model: TerminalModel
    let topic: Topic
    @Environment(\.palette) private var palette
    @Local private var caret = 0
    @Local private var caretRequest = CaretRequest()
    @Local private var mentionIndex = 0
    @Local private var dismissedMentionStart: Int?
    @Local private var showsContext = false

    private var draft: TopicDraft { model.draft }
    private var recipient: RecipientDisplay { model.composerRecipient }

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
        VStack(alignment: .leading, spacing: 6) {
            recipientLine(recipient)
            deliveryLines
            attachmentRow
            inputField(recipient)
            HStack(spacing: 6) {
                attachButton
                modelMenu
                effortMenu
                permissionMenu
                if model.settingsChangedWhileRunning && model.isRunning {
                    Text("다음 답부터 적용돼요").font(.system(size: 11)).foregroundStyle(palette.composerDim)
                }
                Spacer(minLength: 0)
                contextButton
                sendOrStop
            }
        }
        // 10단계 추가 1(개정): 탑승권 머리(76)가 커진 만큼 위·바깥 아래 여백을 2pt씩 줄여 창 높이 700에서 메시지 목록 70%를 지킨다.
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 8, trailing: 12))
        .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(palette.composerBorder, lineWidth: 1))
        .overlay(alignment: .topLeading) {
            if let mention { mentionList(mention.members, query: mention.query).alignmentGuide(.top) { $0[.bottom] + 6 } }
        }
        .foregroundStyle(palette.composerInk)
        .padding(EdgeInsets(top: 0, leading: 12, bottom: 10, trailing: 12))
        .onDrop(of: [.fileURL], isTargeted: nil, perform: dropFiles)
        .onAppear { model.composerTargetChanged(profile: recipient.primaryProfile) }
        .onChange(of: recipient.primaryProfile) { _, profile in model.composerTargetChanged(profile: profile) }
        .onChange(of: topic.id) { _, _ in
            caret = (model.draft.text as NSString).length
            dismissedMentionStart = nil
            model.composerTargetChanged(profile: model.composerRecipient.primaryProfile)
        }
        .onChange(of: mention?.query) { _, _ in mentionIndex = 0 }
    }

    // MARK: 받는 직원·전달 상태

    @ViewBuilder private func recipientLine(_ recipient: RecipientDisplay) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right").font(.system(size: 10))
            if let profile = recipient.primaryProfile {
                AvatarView(profile: profile, name: recipient.title, size: 16)
            }
            if recipient.canSend {
                Text(recipient.title).fontWeight(.medium)
            }
            Text(recipient.canSend ? "· " + recipient.reasonText : recipient.reasonText)
                .foregroundStyle(recipient.canSend ? palette.composerDim : TerminalPalette.error)
        }
        .font(.system(size: 11)).foregroundStyle(palette.composerDim)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("받는 직원 \(recipient.title), \(recipient.reasonText)")
    }

    /// 방금 보낸 메시지의 전달 상태(대기·끼워 넣음·진행 중). 끝나면 사라진다.
    @ViewBuilder private var deliveryLines: some View {
        let lines = DeliveryStatusText.lines(deliveries: draft.deliveries, mode: draft.deliveryMode, members: model.crew)
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
            Text(line).font(.system(size: 11)).foregroundStyle(palette.composerDim)
                .accessibilityLabel("전달 상태 \(line)")
        }
    }

    // MARK: 첨부

    @ViewBuilder private var attachmentRow: some View {
        if !draft.attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(draft.attachments) { chip in
                        AttachmentChipView(chip: chip) { model.removeAttachment(chipID: chip.id) }
                    }
                }
            }
        }
    }

    private var attachButton: some View {
        Button(action: pickFiles) { chipLabel(icon: "plus", label: nil) }
            .buttonStyle(.plain)
            .disabled(topic.archived)
            .help("파일·이미지 첨부 (한 개 \(AttachmentRules.limitText)까지, 이미지 \(ContractConstants.attachmentMaxImages)개까지)")
            .accessibilityLabel("파일 첨부")
            .accessibilityIdentifier("composer.attach")
    }

    /// 파일 선택창. 시트 대신 독립 창으로 띄운다(포커스를 빼앗지 않는 패널에서 시트가 막히는 것을 피한다).
    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        let model = model
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in await model.perform(.attachURLs(urls)) }
        }
    }

    private func dropFiles(_ providers: [NSItemProvider]) -> Bool {
        let accepted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !accepted.isEmpty else { return false }
        let model = model
        for provider in accepted {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in await model.perform(.attachURLs([url])) }
            }
        }
        return true
    }

    // MARK: 입력칸

    private func inputField(_ recipient: RecipientDisplay) -> some View {
        ComposerTextView(
            text: draft.text, isEditable: !topic.archived, keyContext: keyContext, preferences: model.chatPreferences, caretRequest: caretRequest,
            textColor: NSColor(palette.composerInk),
            onTextChange: { text, newCaret in
                caret = newCaret
                dismissedMentionStart = nil
                model.setDraftText(text)
            },
            onCaretChange: { caret = $0 },
            onKeyAction: handle,
            onPasteImage: { file in Task { @MainActor in await model.perform(.attach([file])) } },
            onPasteURLs: { urls in Task { @MainActor in await model.perform(.attachURLs(urls)) } })
            .frame(minHeight: 44)
            .overlay(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text(topic.archived ? "보관된 주제예요" : recipient.placeholder)
                        .font(.system(size: 14)).foregroundStyle(palette.composerDim)
                        .padding(.top, ComposerTextView.verticalInset)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    /// 키 규칙(`ComposerKeyPolicy`)이 정한 동작을 실행한다.
    private func handle(_ action: ComposerKeyAction) {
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
        case .insertNewline, .passThrough: break
        }
    }

    private func accept(_ member: Member, _ query: MentionQuery) {
        let location = model.applyMention(member, query: query)
        caret = location
        caretRequest = CaretRequest(id: caretRequest.id + 1, location: location)
        mentionIndex = 0
    }

    /// @ 자동완성 목록(↑↓ Enter Tab Esc는 `ComposerKeyPolicy`). 눌러서 고를 수도 있다.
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
                .buttonStyle(.plain)
                .accessibilityLabel("멘션 \(member.displayNameOrProfile)")
            }
        }
        .padding(6).frame(width: 240)
        .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.composerBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }

    // MARK: 보내기·정지

    /// 보내기와 정지는 한 자리다. 진행 중이면 정지 버튼이 되고(Esc도 같다), 그때 보낼 글이 있으면 대기 보내기 버튼이 그 옆에 선다.
    @ViewBuilder private var sendOrStop: some View {
        let canSend = model.canSendDraft
        if model.isRunning {
            if canSend { sendButton(enabled: true, size: 26, running: true) }
            Button { model.submit(.stopAll) } label: {
                Image(systemName: "stop.fill").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(TerminalPalette.amberInk)
                    .frame(width: 32, height: 32).background(Color(hex: 0xF2A900), in: Circle())
            }
            .buttonStyle(.plain).help("답 멈추기 (Esc)")
            .accessibilityLabel("정지").accessibilityIdentifier("composer.stop")
        } else {
            sendButton(enabled: canSend, size: 32, running: false)
        }
    }

    private func sendButton(enabled: Bool, size: CGFloat, running: Bool) -> some View {
        let preferences = model.chatPreferences   // S13·S14: 설정이 바뀌면 도움말과 보내는 mode가 바뀐다
        return Button { model.submit(.sendDraft(ComposerSendHints.buttonMode(preferences, running: running))) } label: {
            Image(systemName: "arrow.up").font(.system(size: size * 0.44, weight: .bold))
                .foregroundStyle(enabled ? TerminalPalette.amberInk : palette.composerDim)
                .frame(width: size, height: size)
                .background(enabled ? Color(hex: 0xF2A900) : palette.composerVoice, in: Circle())
        }
        .buttonStyle(.plain).disabled(!enabled).help(ComposerSendHints.help(preferences, running: running))
        .accessibilityLabel("보내기").accessibilityIdentifier("composer.send")
    }

    // MARK: 칩과 메뉴

    private func chipLabel(icon: String, label: String?) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 13))
            if let label { Text(label).font(.system(size: 13)).lineLimit(1) }
            if label != nil { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(palette.composerDim) }
        }
        .padding(.horizontal, 6).frame(height: 28).frame(minWidth: 28)
        .contentShape(Rectangle())
    }

    private var settings: AgentSettings? { model.composer.settings }

    private var modelMenu: some View {
        let list = model.composer.models
        let current = settings?.model.value ?? list?.current
        let label = list?.models.first { $0.ref == current }?.label ?? current?.id ?? "모델"
        return Menu {
            Section("AI 모델 · \(recipient.title) (⌘/)") {
                ForEach(list?.models ?? [], id: \.ref) { option in
                    Button { model.submit(.updateSettings(SettingsUpdate(model: option.ref))) } label: {
                        Label(option.label + (option.providerName.isEmpty ? "" : " · " + option.providerName),
                              systemImage: option.ref == current ? "checkmark" : "")
                    }
                }
            }
        } label: { chipLabel(icon: "sparkles", label: label + unappliedMark(settings?.model.applied)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled((list?.models ?? []).isEmpty)
        .help("AI 모델 (⌘/ 로 순환)")
    }

    private var effortMenu: some View {
        let current = settings?.reasoning.value
        return Menu {
            Section("추론 능력 (⌘⇧/)") {
                ForEach(ReasoningLevel.allCases, id: \.self) { level in
                    Button { model.submit(.updateSettings(SettingsUpdate(reasoning: level))) } label: {
                        Label(level.rawValue + " · " + Self.effortHint(level), systemImage: level == current ? "checkmark" : "")
                    }
                }
            }
        } label: { chipLabel(icon: "brain", label: (current?.rawValue ?? "기본") + unappliedMark(settings?.reasoning.applied)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(model.composer.profile == nil)
        .help("추론 능력 (⌘⇧/ 로 순환)")
    }

    private var permissionMenu: some View {
        let current = settings?.permission.value ?? .ask
        return Menu {
            Section("허용 정도 (⇧Tab)") {
                ForEach(PermissionMode.allCases, id: \.self) { mode in
                    Button { model.submit(.updateSettings(SettingsUpdate(permission: mode))) } label: {
                        Label(mode.rawValue + " · " + Self.permissionHint(mode), systemImage: mode == current ? "checkmark" : "")
                    }
                }
            }
        } label: { chipLabel(icon: "checkmark.shield", label: current.rawValue + unappliedMark(settings?.permission.applied)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(model.composer.profile == nil)
        .help("허용 정도 (⇧Tab 으로 순환)")
    }

    /// Hermes가 지원하지 않아 적용되지 않은 항목은 칩에 표시한다(저장은 됨).
    private func unappliedMark(_ applied: Bool?) -> String { applied == false ? " (미적용)" : "" }

    static func effortHint(_ level: ReasoningLevel) -> String {
        switch level {
        case .low: return "짧게 생각"
        case .medium: return "보통"
        case .high: return "깊게 생각"
        case .max: return "최대한 깊게"
        }
    }

    static func permissionHint(_ mode: PermissionMode) -> String {
        switch mode {
        case .ask: return "명령·파일 쓰기마다 허락 요청"
        case .acceptEdits: return "파일 수정은 자동, 명령은 허락"
        case .plan: return "계획만 세우고 실행 안 함"
        case .bypass: return "허락 없이 모두 실행"
        }
    }

    // MARK: 컨텍스트

    private var contextButton: some View {
        let summary = ContextSummary.make(context: model.composer.context)
        return Button { showsContext.toggle() } label: {
            ZStack {
                Circle().stroke(palette.composerTrack, lineWidth: 2.2)
                Circle().trim(from: 0, to: CGFloat(summary.percent ?? 0) / 100)
                    .stroke(palette.composerArc, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 16, height: 16).padding(6)
        }
        .buttonStyle(.plain)
        .help(summary.helpText)
        .accessibilityLabel("컨텍스트 \(summary.percentText)")
        .popover(isPresented: $showsContext, arrowEdge: .top) {
            ContextPopover(model: model, summary: summary, flightCode: topic.flightCode, agent: recipient.title)
        }
    }
}

private struct AttachmentChipView: View {
    let chip: AttachmentChip
    let remove: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 6) {
            switch chip.state {
            case .uploading: ProgressView().controlSize(.mini)
            case .uploaded: Image(systemName: chip.kind == .image ? "photo" : "doc").font(.system(size: 11))
            case .failed: Image(systemName: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(TerminalPalette.error)
            }
            Text(chip.name).font(.system(size: 11, weight: .medium)).lineLimit(1).frame(maxWidth: 140, alignment: .leading)
            Text(detail).font(.system(size: 10)).foregroundStyle(detailColor).lineLimit(1)
            Button(action: remove) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain).help("첨부 빼기").accessibilityLabel("첨부 빼기 \(chip.name)")
        }
        .padding(.horizontal, 8).frame(height: 24)
        .background(palette.composerHover, in: Capsule())
        .overlay(Capsule().strokeBorder(chip.isFailed ? TerminalPalette.error : palette.composerBorder, lineWidth: 1))
        .accessibilityElement(children: .contain)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("컨텍스트").font(.system(size: 11)).foregroundStyle(.secondary)
            ProgressView(value: Double(summary.percent ?? 0), total: 100)
            row("사용", summary.usageText)
            row("비율", summary.percentText)
            row("이 주제 세션", "\(flightCode) · \(agent)")
            if summary.estimated { Text("추정값이에요").font(.system(size: 11)).foregroundStyle(.secondary) }
            Divider()
            Button { model.submit(.compressContext) } label: {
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
