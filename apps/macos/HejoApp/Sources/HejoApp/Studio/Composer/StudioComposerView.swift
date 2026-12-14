import AppKit
import HejoCore
import SwiftUI

/// 한 개발실에서 수락된 요청만 보관한다. 첨부나 권한은 복원하지 않는다.
struct StudioComposerHistory {
    private var requests: [String] = []
    private var draft = TopicDraft()

    var browsing: Bool { draft.isBrowsingHistory }

    mutating func record(_ request: String) {
        draft = TopicDraft()
        guard requests.last != request else { return }
        requests.append(request)
        if requests.count > TopicDraft.historyMax { requests.removeFirst() }
    }

    mutating func edit(_ text: String) {
        draft.edit(text, history: requests)
    }

    mutating func move(older: Bool, current: String) -> String {
        edit(current)
        if older { _ = draft.historyOlder(requests) }
        else { _ = draft.historyNewer(requests) }
        return draft.text
    }
}

struct StudioComposerView: View {
    let room: StudioDevelopment
    let models: [String]
    let reasoning: [String]
    let available: Bool
    let agents: [SettingsAgentSummary]
    let profile: String?
    let preferences: ChatPreferences
    let attachmentNames: [String]
    let onAttach: ([URL]) -> Void
    let onImage: (PendingFile) -> Void
    let onRemove: (Int) -> Void
    let onAssign: (String) -> Void
    let onSend: () -> Void
    var blocked = false

    @Environment(\.palette) private var palette
    @SettingsLocal private var history = StudioComposerHistory()
    @SettingsLocal private var caret = 0
    @SettingsLocal private var caretRequest = CaretRequest()
    @SettingsLocal private var mentionIndex = 0
    @SettingsLocal private var dismissedStart: Int? = nil

    private var editable: Bool { !room.busy && room.stage != .ready }
    private var canSend: Bool {
        editable && !blocked && profile != nil && !room.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var mention: (query: MentionQuery, members: [Member])? {
        guard editable, let query = MentionQuery.detect(text: room.prompt, caret: caret),
              dismissedStart != query.start else { return nil }
        let members = MentionQuery.suggestions(for: query.query, members: agents.map {
            Member(profile: $0.profile, displayName: $0.displayName, status: .standby, joinedAt: "")
        })
        return members.isEmpty ? nil : (query, members)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            attachments
            if let mention {
                ScrollViewReader { proxy in
                    ScrollView {
                        ComposerMentionList(members: mention.members, mentionIndex: mentionIndex, accept: accept)
                    }
                    .frame(height: min(128, CGFloat(mention.members.count * 28 + 12)))
                    .onChange(of: mentionIndex) { _, index in
                        if mention.members.indices.contains(index) { proxy.scrollTo(mention.members[index].id) }
                    }
                }
            }
            input
            HStack {
                ComposerAttachButton(identifier: "settings.studio.attach", onAttach: onAttach)
                    .disabled(!editable || profile == nil)
                Text("비밀번호, 인증 정보, 고객 정보는 입력하지 마세요.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                actionButton
            }
            options.disabled(!editable)
            Text("개발 환경에서 맥락 사용량과 대화 압축을 지원하지 않아요.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.composerBorder))
        .chatDrop(enabled: editable && profile != nil, cornerRadius: 14, onDropFiles: onAttach)
        .onChange(of: mention?.query) { _, _ in mentionIndex = 0 }
        .onChange(of: room.prompt) { _, text in history.edit(text) }
    }

    @ViewBuilder private var attachments: some View {
        if !attachmentNames.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(attachmentNames.indices, id: \.self) { index in
                        Button(attachmentNames[index], systemImage: "xmark.circle") { onRemove(index) }
                            .accessibilityLabel("첨부 빼기 \(attachmentNames[index])")
                            .disabled(!editable)
                    }
                }
            }
        }
    }

    private var input: some View {
        let context = ComposerKeyContext(mentionOpen: mention != nil, running: room.busy,
                                         draftIsEmpty: room.prompt.isEmpty, browsingHistory: history.browsing)
        return ComposerTextView(
            text: room.prompt, isEditable: editable, keyContext: context, preferences: preferences,
            caretRequest: caretRequest, textColor: NSColor(palette.composerInk),
            onTextChange: { text, location in
                guard editable else { return }
                room.prompt = text
                caret = location
                dismissedStart = nil
            },
            onCaretChange: { caret = $0 }, onKeyAction: handle,
            onPasteImage: onImage, onPasteURLs: onAttach,
            accessibilityLabel: "도구 및 스킬 개발 요청", accessibilityIdentifier: "settings.studio.prompt")
            .frame(minHeight: ComposerTextView.minimumHeight)
            .overlay(alignment: .topLeading) {
                if room.prompt.isEmpty {
                    Text("개발 요청을 입력하세요 · @로 담당 선택")
                        .foregroundStyle(palette.composerDim).padding(.top, ComposerTextView.verticalInset)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder private var actionButton: some View {
        if room.busy {
            Button("정지", systemImage: "stop.fill") { room.cancel() }
                .studioControl("settings.studio.stop", "정지").help("개발 중단 (Esc)")
        } else {
            Button("보내기", systemImage: "arrow.up.circle.fill", action: send)
                .buttonStyle(.borderedProminent)
                .studioControl("settings.studio.send", "개발 요청 보내기")
                .accessibilityHint(available ? "기존 기능을 검색한 뒤 계획을 작성합니다." : "기존 기능만 검색합니다.")
                .help(ComposerSendHints.help(preferences, running: false))
                .disabled(!canSend)
        }
    }

    private var options: some View {
        @Bindable var room = room
        return VStack(alignment: .leading, spacing: 6) {
            Picker("개발 모델", selection: $room.options.model) {
                if models.isEmpty { Text("선택 불가").tag("") }
                let sources = models.map { ModelRef(provider: "", id: $0) }
                ForEach(models, id: \.self) { Text(StudioOptionLabel.model($0, among: sources)).tag($0) }
            }
            .studioControl("settings.studio.model", "개발 모델")
            .disabled(models.isEmpty)
            Picker("추론 단계", selection: $room.options.reasoning) {
                if reasoning.isEmpty { Text("선택 불가").tag("") }
                ForEach(reasoning, id: \.self) { Text(StudioOptionLabel.reasoning($0)).tag($0) }
            }
            .studioControl("settings.studio.reasoning", "추론 단계")
            .disabled(reasoning.isEmpty)
            Picker("개발 권한", selection: $room.options.mode) {
                Text("읽기 전용").tag("read-only")
                Text("승인 후 실행").tag("approval")
                Text("Full Access").tag("full-access").disabled(!available)
            }
            .studioControl("settings.studio.mode", "개발 권한")
            .disabled(!available)
        }
    }

    private func send() {
        guard canSend else { return }
        let request = room.prompt
        onSend()
        if room.busy { history.record(request) }
    }

    private func accept(_ member: Member) {
        guard let mention, mention.members.contains(member) else { return }
        let query = mention.query
        if member.profile != profile {
            dismissedStart = query.start
            onAssign(member.profile)
            return
        }
        // 담당 선택은 본문과 분리한다. 변경 여부와 기존 자료 폐기는 개발실이 결정한다.
        room.prompt = (room.prompt as NSString).replacingCharacters(
            in: NSRange(location: query.start, length: query.length), with: "")
        caret = query.start
        caretRequest = CaretRequest(id: caretRequest.id + 1, location: caret)
        mentionIndex = 0
        onAssign(member.profile)
    }

    private func handle(_ action: ComposerKeyAction) {
        if room.busy && action == .stop { room.cancel(); return }
        guard editable else { return }
        switch action {
        case .send: send()
        case .acceptMention:
            if let mention, mention.members.indices.contains(mentionIndex) { accept(mention.members[mentionIndex]) }
        case .mentionNext, .mentionPrevious:
            if let count = mention?.members.count {
                mentionIndex = (mentionIndex + count + (action == .mentionNext ? 1 : -1)) % count
            }
        case .closeMention: dismissedStart = mention?.query.start
        case .historyOlder, .historyNewer:
            room.prompt = history.move(older: action == .historyOlder, current: room.prompt)
        case .cycleModel: cycle(\.model, models)
        case .cycleReasoning: cycle(\.reasoning, reasoning)
        case .cyclePermission:
            if available { cycle(\.mode, ["read-only", "approval", "full-access"]) }
        case .stop, .insertNewline, .cancel, .passThrough: break
        }
    }

    private func cycle(_ key: WritableKeyPath<DevelopmentOptions, String>, _ values: [String]) {
        guard !values.isEmpty else { return }
        let index = values.firstIndex(of: room.options[keyPath: key]) ?? -1
        room.options[keyPath: key] = values[(index + 1) % values.count]
    }
}
