// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 오른쪽 채팅 카드: 탑승권 머리, 메시지(허락한 일은 CLEARED 도장), 허락·질문 카드, 입력창.
/// 파일·글 끌어다 놓기는 카드 전체(메시지 목록과 입력창 어디든)가 한 곳(`chatDrop`)에서 받는다.
struct ChatView: View {
    let model: TerminalModel
    /// 다른 창(금융 창)이 이 채팅 화면을 쓸 때 입력창 위에 얹는 자리. 일반 채팅은 비워 둔다.
    var composerSlot = ChatComposerSlot()
    @Environment(\.palette) private var palette
    @Environment(\.chatDropProbe) private var dropProbe
    /// 끌어다 놓은 것 중 받지 않은 폴더 안내(한 줄). 다음 놓기·주제 바꾸기·글 입력·모델의 새 안내가 오면 지운다.
    @Local private var dropNotice: String?

    var body: some View {
        VStack(spacing: 0) {
            if let topic = model.selectedTopic {
                ChatBoardingPass(topic: topic, project: model.selectedProject, model: model)
                if model.isHeadSelected, !model.isHeadSpaceReadOnly {
                    VaultApprovalEntry(model: model)
                }
                MessageList(model: model, topic: topic)
                    .environment(\.agentPhotoClient, model.pluginClient)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)   // 머리·입력창을 뺀 높이를 모두 쓴다
                    .overlay(alignment: .bottom) {
                        if let status = model.conversationCopyStatus, status.topicID == topic.id {
                            ConversationCopiedToast(text: status.text)
                        }
                    }
                if let notice = dropNotice ?? model.notice {
                    Text(notice)
                        .font(.system(size: 12)).foregroundStyle(TerminalPalette.error)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 6)
                } else if !topic.archived, let hint = model.draft.attachmentTextHint {
                    Text(hint)
                        .font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 6)
                }
                if let lock = composerSlot.lock {
                    Text(lock)
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.cardSubtle)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 6)
                        .accessibilityIdentifier("chat.composer.lock")
                } else if let accessory = composerSlot.accessory {
                    accessory.padding(.horizontal, 20).padding(.bottom, 6)
                }
                if DeviceActivityModel.shared.request?.topicID == topic.id {
                    DeviceApprovalView()
                }
                ComposerView(model: model, topic: topic)
                    .disabled(composerSlot.lock != nil)
            } else {
                emptyState
            }
        }
        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.cardBorder, lineWidth: 1))
        // 카드(질문창 등)가 떠 있는 동안에는 채팅 칸이 놓기를 받지 않는다(질문창의 받는 곳이 따로 있다).
        .chatDrop(enabled: model.overlay == nil && (model.selectedTopic.map { !$0.archived } ?? false), cornerRadius: 16, onDropFiles: dropFiles)
        .onChange(of: model.selectedTopicID) { _, _ in dropNotice = nil }
        .onChange(of: model.draft.text) { _, _ in dropNotice = nil }
        .onChange(of: model.notice) { _, notice in if notice != nil { dropNotice = nil } }
        .foregroundStyle(palette.cardInk)
        .shadow(color: .black.opacity(palette.isDark ? 0.45 : 0.18), radius: 24, y: 12)
    }

    /// 놓은 것 중 폴더는 받지 않고 한 줄로 알리며, 나머지 파일은 `attachURLs` 한 번으로 넘긴다(크기·개수 검사는 기존 첨부 규칙).
    private func dropFiles(_ urls: [URL]) {
        let split = ChatDropFiles.split(urls)
        dropNotice = ChatDropFiles.folderNotice(split.folders)
        dropProbe?.record(files: split.files, notice: dropNotice)
        guard !split.files.isEmpty else { return }
        model.submit(.attachURLs(split.files))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "airplane.departure").font(.system(size: 28)).foregroundStyle(palette.cardSubtle)
            Text(model.selectedProject == nil ? "프로젝트를 고르세요" : "주제를 고르거나 새 주제를 만드세요")
                .font(.system(size: 13)).foregroundStyle(palette.cardSubtle)
            if let notice = model.notice {
                Text(notice).font(.system(size: 12)).foregroundStyle(TerminalPalette.error).padding(.horizontal, 20)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// 채팅 화면의 입력창 위 자리. 채팅 화면을 복제하지 않고 다른 창이 끼워 넣을 수 있는 것은 이 둘뿐이다.
struct ChatComposerSlot {
    /// 입력을 막는 이유. 값이 있으면 그 글을 보이고 입력창을 쓸 수 없게 한다.
    var lock: String?
    /// 입력창 바로 위에 붙이는 표시(금융 창의 "금융 총괄에게 묻기" 항목).
    var accessory: AnyView?
}

// MARK: 탑승권 머리

/// 채팅 머리: 모델 값을 갈래 B의 `BoardingPassHeader`(바깥 여백 포함 76pt 고정, 한도 `BoardingPassMetrics.maxHeaderHeight` 80)에 잇는다.
/// 메시지 목록 위에 따로 놓이고(`ChatView`의 `VStack`) 남은 높이는 목록이 쓴다. 문맥 메뉴는 제목 바꾸기·주제 보관·삭제, 복사 버튼은 H9.
struct ChatBoardingPass: View {
    let topic: Topic
    let project: Project?
    let model: TerminalModel

    var body: some View { header }

    /// 모델 값을 채운 탑승권 머리(시험이 같은 값을 본다).
    var header: BoardingPassHeader {
        BoardingPassHeader(
            topic: topic, project: project, gateCode: Self.gateCode(topic: topic, model: model),
            recipient: Self.recipient(topic: topic, project: project, model: model),
            status: topic.status, originBadge: CustomerOriginText.badge(for: topic),
            onCopy: { model.submit(.copyConversation) },
            menu: BoardingPassMenu(
                onRename: { model.submit(.showOverlay(.renameTopic(topic.id))) },
                onArchive: { model.submit(.archiveTopic(id: topic.id)) },
                deletionTarget: model.deletionTarget(for: topic)),
            isCopying: model.isCopyingConversation)
    }

    /// 프로젝트 목록 순서로 매긴 게이트(`G1`…).
    static func gateCode(topic: Topic, model: TerminalModel) -> String {
        model.gateLabel(of: topic.projectID)
    }

    /// 머리에 보일 직원: 대기 중인 허락·질문의 직원, 없으면 기본 수신자, 없으면 주제의 첫 직원(프로젝트 구성원에 없으면 `nil`).
    static func recipient(topic: Topic, project: Project?, model: TerminalModel) -> Member? {
        // 헤드가 넘긴 일의 대기(`origin`이 이 주제인 다른 주제의 대기, V7.7)는 이 주제의 직원이 아니므로 머리에 쓰지 않는다
        let pending = model.pendingForSelectedTopic.first { $0.topicID == topic.id }
        let profile = pending?.profile ?? topic.defaultRecipient?.profile ?? topic.agents.first
        return project?.members.first { $0.profile == profile }
    }
}

/// 대화 복사가 끝났을 때 잠깐(약 2초) 보이는 안내. 메시지 목록 위에 떠서 레이아웃을 밀지 않는다.
struct ConversationCopiedToast: View {
    let text: String
    @Environment(\.palette) private var palette

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.cardInk)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(palette.agentBubble, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
            .padding(.bottom, 10)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityIdentifier("chat.copyConversation.status")
            .transition(.opacity)
    }
}

// MARK: 메시지 목록

/// 미리 만들어진 행이나 가려진 창은 읽음으로 세지 않는다.
private struct ReplyVisibility: ViewModifier {
    let model: TerminalModel
    let message: Message
    @Environment(\.appearsActive) private var active
    @Local private var inViewport = false

    func body(content: Content) -> some View {
        if message.authorKind == .agent, message.state == .completed, message.deliveryID != nil {
            content
                .onGeometryChange(for: Bool.self) { proxy in
                    guard let viewport = proxy.bounds(of: .scrollView) else { return false }
                    return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
                } action: { inViewport = $0 }
                .onChange(of: inViewport && active && model.overlay == nil, initial: true) { _, visible in
                    if visible { model.replyDisplayed(message) }
                }
        } else {
            content
        }
    }
}

struct MessageList: View {
    let model: TerminalModel
    let topic: Topic
    @Environment(\.palette) private var palette
    /// 맨 아래로 내려 정착한 마지막 주제(10단계 보완 2, S16). 정착 전에는 행 나타남을 불러오기에 알리지 않는다(`MessageScrollPolicy`).
    @Local private var settledTopicID: String?
    /// 맨 아래 표식이 지금 만들어져(보여) 있는가. 정착 보정(`shouldRetrySettle`)에만 쓴다.
    @Local private var bottomVisible = false
    /// 실제 스크롤 위치로 정한 맨 아래 고정(`MessageScrollPolicy.pinnedToBottom`). 따라가기·새 마지막 메시지 이동의 조건이다.
    /// 값이 실제로 바뀔 때만 대입한다(스크롤마다 다시 그리지 않게).
    @Local private var pinnedToBottom = false
    /// 마지막으로 읽은 보이는 영역(위쪽 좌표, 거리). 다시 그리기를 일으키지 않게 참조 상자에 둔다.
    @Local private var viewport = ViewportReading()

    var body: some View {
        let state = model.messages
        let members = model.crew
        // 고객 카드 버튼은 주제의 마지막 메시지가 카드일 때 그 카드 아래에만 보인다.
        let activeButtons = CustomerCardRules.activeButtons(in: state.items, hasMoreBelow: state.hasMoreBelow)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    topFooter(state)
                    // 조용한 답은 행을 만들지 않는다(카드 버튼 판정은 위처럼 전체 목록 기준 그대로).
                    ForEach(SilentReply.visibleMessages(state.items)) { message in
                        MessageRow(
                            message: message, members: members, gate: gateCode, model: model,
                            cardButtons: activeButtons?.messageID == message.id ? (activeButtons?.labels ?? []) : [],
                            isInstagram: topic.isCustomer && topic.origin?.source == CustomerSource.instagram)
                            .modifier(ReplyVisibility(model: model, message: message))
                            .id(message.id)
                            .onAppear {
                                if MessageScrollPolicy.forwardsRowAppearance(topicID: topic.id, settledTopicID: settledTopicID) {
                                    model.submit(.messageRowAppeared(message.id))
                                }
                            }
                    }
                    ForEach(model.pendingForSelectedTopic) { item in
                        PendingCard(item: item, members: members, model: model).id("pending-" + item.id)
                    }
                    bottomState(state)
                    Color.clear.frame(height: 1).id("bottom")
                        .onAppear { bottomVisible = true }
                        .onDisappear { bottomVisible = false }
                }
                // 패딩 전 스택의 높이 = 기준선(맨 아래 표식의 아래 끝). 거리 = 기준선 − 보이는 영역 아래 끝(하단 여백 제외).
                .onGeometryChange(for: ViewportReading.Sample?.self) { proxy in
                    guard let visible = proxy.bounds(of: .scrollView) else { return nil }
                    return ViewportReading.Sample(top: visible.minY, distance: proxy.size.height - visible.maxY)
                } action: { sample in
                    if let sample { viewportChanged(sample) }
                }
                .padding(.horizontal, BubbleMetrics.listHorizontalPadding)   // 행 내용 폭 = 목록 폭 − 좌우 20씩(BubbleMetrics)
                // 위 여백 = 탑승권과 목록 사이 간격(머리는 아래 여백 0). 목록 영역이 머리 바로 아래부터 시작한다.
                .padding(.top, BoardingPassMetrics.listSpacing).padding(.bottom, 12)
            }
            // 기본 고정점(`.defaultScrollAnchor(.bottom)`)은 쓰지 않는다: 빈 목록에 첫 페이지가 들어올 때 게으른 목록이 내용 높이를 짧게 잡아
            // 마지막 행들(실패 답과 '다시 시도')이 끝내 만들어지지 않는 일이 실제 앱에서 있었다(S16, `MessageScrollPolicy` 원인 2).
            // 주제를 열면 첫 페이지가 온 뒤 맨 아래(최신)로 내려 정착한다. 정착 전엔 과거 페이지를 부르지 않는다(S16: 실패 답의 '다시 시도'가 보이게).
            .onAppear { settleAtBottom(proxy, loaded: state.hasLoadedInitialPage) }
            .onChange(of: state.hasLoadedInitialPage) { _, loaded in settleAtBottom(proxy, loaded: loaded) }
            // 위로 이어 받아 목록 앞에 항목이 붙어도 보던 자리를 지킨다(정착 뒤 사용자가 위로 올린 경우만).
            .onChange(of: state.items.first?.id) { old, _ in
                if MessageScrollPolicy.keepsPositionOnPrepend(topicID: topic.id, settledTopicID: settledTopicID, previousFirstID: old), let old {
                    proxy.scrollTo(old, anchor: .top)
                }
            }
            // 새 마지막 메시지: 맨 아래에 고정 중이거나 사용자 자신의 메시지일 때만 맨 아래로 간다(올려 읽는 중 직원 메시지엔 자리를 지킨다).
            .onChange(of: state.items.last?.id) { _, _ in
                guard MessageScrollPolicy.scrollsToNewLastMessage(
                    topicID: topic.id, settledTopicID: settledTopicID, pinnedToBottom: pinnedToBottom, author: state.items.last?.authorKind)
                else { return }
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: model.pendingForSelectedTopic.count) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            // 진행 중 답이 길어지거나 상태가 바뀌어 마지막 행 높이가 변하면, 맨 아래에 고정된 동안만 따라간다.
            .onChange(of: growthSignature(state)) { _, _ in
                guard MessageScrollPolicy.followsGrowth(topicID: topic.id, settledTopicID: settledTopicID, pinnedToBottom: pinnedToBottom) else { return }
                scrollToBottomUnlessThere(proxy)
            }
            .id(topic.id)
        }
    }

    private var gateCode: String {
        model.gateLabel(of: topic.projectID)
    }

    private func growthSignature(_ state: ListState<Message>) -> String {
        let last = state.items.last
        return MessageScrollPolicy.growthSignature(
            lastID: last?.id, textLength: last?.text.count ?? 0, state: last.map { "\($0.state)" } ?? "", activityCount: last?.activities.count ?? 0)
    }

    /// 첫 페이지를 받았으면 맨 아래로 내리고, 게으른 목록이 실제 행 높이를 잰 뒤 맨 아래 표식이 나타날 때까지(몇 번까지) 다시 내린 다음 정착으로 표시한다.
    private func settleAtBottom(_ proxy: ScrollViewProxy, loaded: Bool) {
        let topicID = topic.id
        guard MessageScrollPolicy.shouldSettle(topicID: topicID, settledTopicID: settledTopicID, hasLoadedInitialPage: loaded) else { return }
        proxy.scrollTo("bottom", anchor: .bottom)
        Task { @MainActor in
            var attempt = 0
            repeat {
                try? await Task.sleep(for: MessageScrollPolicy.settleCorrectionDelay)
                guard model.selectedTopicID == topicID else { return }
                scrollToBottomUnlessThere(proxy)
                attempt += 1
            } while MessageScrollPolicy.shouldRetrySettle(attempt: attempt, bottomVisible: bottomVisible)
            settledTopicID = topicID
            if !pinnedToBottom { pinnedToBottom = true }
        }
    }

    /// 애니메이션 없이 맨 아래로 내리는 유일한 자리(정착 보정, 따라가기). 이미 맨 아래에서 부른 `scrollTo`는 처리되지 않은 목표로 남아
    /// 다음 갱신(사용자 스크롤 포함) 때 목록을 맨 아래로 되돌리므로, 다음 런루프에서 실제 거리를 읽어 이미 맨 아래면 부르지 않는다.
    /// 바로 읽지 않는 이유: 높이가 바뀐 직후에는 배치 전 옛 거리가 읽혀 따라가기를 놓친다.
    private func scrollToBottomUnlessThere(_ proxy: ScrollViewProxy) {
        let viewport = viewport
        DispatchQueue.main.async {
            guard MessageScrollPolicy.needsScrollToBottom(distance: viewport.distance) else { return }
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    /// 목록이 스크롤되거나 내용 높이가 바뀌었다: 거리를 기억하고, 다음 런루프에서 맨 아래 고정을 다시 정한다.
    private func viewportChanged(_ sample: ViewportReading.Sample) {
        let viewport = viewport
        viewport.top = sample.top
        viewport.distance = sample.distance
        guard !viewport.evaluationPending else { return }
        viewport.evaluationPending = true
        DispatchQueue.main.async { evaluatePinned() }
    }

    /// 한 런루프 동안 들어온 읽기를 모아 마지막 값으로 고정을 정한다. 게으른 목록은 `scrollTo`로 움직인 직후 위쪽 좌표만 먼저 바뀌고
    /// 어림한 높이가 같은 갱신 안에서 실제 높이로 고쳐지므로, 중간 읽기(위쪽은 움직였는데 거리는 옛 어림)로 고정을 풀지 않는다.
    private func evaluatePinned() {
        let viewport = viewport
        viewport.evaluationPending = false
        guard let top = viewport.top, let distance = viewport.distance else { return }
        let moved = viewport.evaluatedTop != top
        viewport.evaluatedTop = top
        let pinned = MessageScrollPolicy.pinnedToBottom(previous: pinnedToBottom, viewportMoved: moved, distance: distance)
        if pinned != pinnedToBottom { pinnedToBottom = pinned }
    }

    /// 위쪽(과거) 불러오기 상태: 실패하면 이미 보인 메시지를 두고 그 자리에 재시도.
    @ViewBuilder private func topFooter(_ state: ListState<Message>) -> some View {
        if let failure = state.failure, failure.direction != .below {
            RetryRow(message: "대화를 불러오지 못했어요 · \(failure.error.description)") { model.submit(.retryMessages) }
        } else if state.phase == .loadingAbove || state.phase == .loadingInitial {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func bottomState(_ state: ListState<Message>) -> some View {
        if state.items.isEmpty && state.hasLoadedInitialPage && state.failure == nil {
            Text("아직 대화가 없어요. 아래에서 첫 메시지를 보내 보세요.")
                .font(.system(size: 12)).foregroundStyle(palette.cardSubtle).frame(maxWidth: .infinity).padding(.top, 24)
        }
    }
}

/// 메시지 목록의 마지막 보이는 영역 읽기. 관찰되지 않는 참조 상자라 값을 바꿔도 다시 그리지 않는다.
@MainActor final class ViewportReading {
    struct Sample: Equatable {
        /// 보이는 영역 위쪽(목록 내용 좌표).
        var top: CGFloat
        /// 기준선 − 보이는 영역 아래 끝.
        var distance: CGFloat
    }

    var top: CGFloat?
    var distance: CGFloat?
    /// 고정을 마지막으로 정할 때의 위쪽 좌표.
    var evaluatedTop: CGFloat?
    var evaluationPending = false
}

/// 메시지 본문(직원 답·사용자 메시지·고객 카드 markdown 대체 글)을 서식으로 그린다(10단계 추가 7).
/// 말풍선 배경·여백은 부르는 쪽이 입히고, 여기서는 글만 그린다. 칩 누르기는 컨트롤 R1:
/// `@직원` → 그 직원 정보 팝오버(C8 `showAgentInfo`), `HJ001` → 그 주제 선택(C3 `selectTopic`).
/// 일치하는 직원·주제가 없으면 아무 일도 하지 않는다(`MarkdownChipRouting`).
struct MessageBodyText: View {
    let source: String
    let isStreaming: Bool
    let scheme: MarkdownScheme?
    let members: [Member]
    let model: TerminalModel

    var body: some View {
        // 렌더러는 폭을 끝까지 채우므로, 짧은 말풍선이 늘어나지 않게 글이 원하는 폭까지만 쓰도록 감싼다.
        ShrinkWrapLayout {
            FormattedMessageText(
                source: source,
                style: MessageTextStyle(scheme: scheme, isStreaming: isStreaming),
                onMention: { name in
                    if let action = MarkdownChipRouting.action(forMention: name, members: members) { model.submit(action) }
                },
                onFlight: { code in
                    if let action = MarkdownChipRouting.action(forFlight: code, topics: model.topics.items) { model.submit(action) }
                })
        }
    }
}

struct MessageRow: View {
    let message: Message
    let members: [Member]
    let gate: String
    let model: TerminalModel
    /// 이 메시지가 마지막 카드일 때 카드 아래 보일 `next` 버튼 글자(아니면 빈 배열).
    var cardButtons: [String] = []
    var isInstagram = false
    @Environment(\.palette) private var palette
    @Environment(\.bubbleWidthProbe) private var probe

    var body: some View {
        switch message.authorKind {
        case .user: userRow
        case .agent: agentRow
        }
    }

    private var userRow: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let route = RouteRibbon.route(for: message) { RouteRibbon(route: route, model: model).padding(.bottom, 4) }
            // 검은 말풍선(라이트 테마)은 바탕이 어두우니 서식 색도 다크 계열로 맞춘다.
            VStack(alignment: .leading, spacing: 6) {
                MessageBodyText(
                    source: message.text, isStreaming: false, scheme: palette.isDark ? nil : .dark, members: members, model: model)
                if let attachments = message.attachments, !attachments.isEmpty {
                    MessageAttachmentsView(attachments: attachments)
                }
            }
                .foregroundStyle(palette.userBubbleInk)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(
                    UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14)
                        .fill(palette.userBubble))
                .contextMenu { Button("복사") { model.submit(.copyMessage(messageID: message.id)) } }
                .bubbleWidth(.bubble, trailing: true, probe: probe)
            if let receipt = RecipientResolver.receiptText(recipients: message.recipients, members: members) {
                Text(receipt).font(.system(size: 11)).foregroundStyle(palette.cardSubtle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var agentRow: some View {
        let profile = message.authorProfile ?? ""
        let name = members.first { $0.profile == profile }?.displayNameOrProfile ?? profile
        return VStack(alignment: .leading, spacing: 4) {
            AgentMessageHeader(profile: profile, name: name, time: TerminalFormat.clock(iso: message.createdAt))

            if let layout = CustomerCardRules.layout(for: message) {
                // 고객 카드: 말풍선 대신 카드 모양(그릴 수 없는 모양이면 아래 글 말풍선으로 대신한다).
                CustomerCardBubble(
                    message: message, layout: layout, model: model, buttons: cardButtons,
                    replyPreviewText: message.card.flatMap {
                        CustomerCardRules.instagramReplyText(card: $0, isInstagram: isInstagram)
                    })
                    .contextMenu { Button("복사") { model.submit(.copyMessage(messageID: message.id)) } }
                    .bubbleWidth(.card)
            } else if AgentRowRules.showsTextBubble(for: message) {
                // 답 글이 오기 전(진행 중·빈 글)에는 빈 말풍선을 그리지 않는다(진행 상태는 작업 줄이 보여 준다).
                textBubble
            }

            if AnswerRatingModel.canRate(message) {
                AnswerRatingView(message: message, model: model)
                    .bubbleWidth(.bubble)
            }

            // 헤드의 답이면 위임 줄(V7.7 `delegations`): 답 아래 위임마다 한 줄, 누르면 그 주제로 간다.
            if let links = message.delegations, !links.isEmpty {
                DelegationLinksView(links: links, model: model)
                    .bubbleWidth(.bubble)
            }

            // H4 종료 연출까지 같은 메시지 뷰를 유지한 뒤 H5 사용 목록으로 접는다.
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 0) {
                    if message.state == .streaming, !profile.isEmpty, profile == model.head?.profile,
                       message.topicID == model.selectedTopicID, let deliveryID = message.deliveryID,
                       let client = model.pluginClient {
                        BrowserPreviewView(client: client, topicID: message.topicID, deliveryID: deliveryID)
                            .id(deliveryID)
                    }
                    if message.topicID == model.selectedTopicID, let deliveryID = message.deliveryID,
                       DeviceActivityModel.shared.request?.deliveryID == deliveryID {
                        DeviceWorkPreview(topicID: message.topicID, deliveryID: deliveryID)
                    }
                    FlightProgressView(message: message, name: name, model: model)
                        .id(message.id)
                }
                recoveryButtons
            }
            .bubbleWidth(.bubble)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, message.cleared ? 24 : 0)
    }

    private var textBubble: some View {
        let stateLine = AgentRowRules.stateLine(for: message)   // 실패·중단 안내는 고정 문구라 그냥 Text로 그린다
        return VStack(alignment: .leading, spacing: 4) {
            // 직원 답(·카드를 그릴 수 없을 때의 markdown)은 서식으로 그린다. 글자 선택은 `FormattedMessageText`가 켠다.
            // 스트리밍 표시(▍)는 글에 붙이면 열린 서식·표를 깨므로 두지 않는다(진행 상태는 작업 줄 H4가 보여 준다).
            MessageBodyText(
                source: CustomerCardRules.fallbackText(for: message), isStreaming: message.state == .streaming,
                scheme: nil, members: model.crew, model: model)
            if let line = stateLine { Text(line).font(.system(size: 11)).foregroundStyle(stateColor) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 14, topTrailingRadius: 14)
                .fill(palette.agentBubble))
        .overlay(
            UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 14, topTrailingRadius: 14)
                .strokeBorder(palette.agentBubbleBorder, lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if message.cleared {
                ClearedStamp(gate: gate, dateText: TerminalFormat.stampDate(iso: message.completedAt ?? message.createdAt))
                    .offset(x: 26, y: -34)
            }
        }
        .contextMenu {
            Button("복사") { model.submit(.copyMessage(messageID: message.id)) }
            // 직원 글을 인용해 개발실 새 작업 초안으로 넘긴다(아이디어 10). 실제 발주는 개발실에서 사용자가 보낸다.
            Button("개발실에 맡기기") {
                let profile = message.authorProfile ?? ""
                let name = members.first { $0.profile == profile }?.displayNameOrProfile ?? profile
                StudioDevRoomInbox.shared.put(quote: message.text, from: name)
                model.navigation.openStudioDevelopment()
            }
        }
        .bubbleWidth(.bubble, probe: probe)
    }

    /// 설정 창 '메시지 버튼 표시'(S16)를 입힌, 이 메시지 아래 보일 버튼(다시 시도만. 복사 버튼은 10단계에서 없앴다).
    private var visibleButtons: [ChatMessageButton] {
        MessageButtonRules.visible(for: message, preferences: model.chatPreferences)
    }

    /// 메시지 아래 버튼 줄: 실패한 답 아래 '다시 시도'(H7), 중지된 답 아래 '되돌리기 요청'(H8).
    /// '다시 시도'는 S16이 끄면 숨는다. '되돌리기 요청'은 메시지 버튼이 아니라 중지 뒤 조치라 항상 보인다.
    @ViewBuilder private var recoveryButtons: some View {
        let shown = visibleButtons
        HStack(spacing: 6) {
            if shown.contains(.retry), let deliveryID = message.deliveryID {
                let done = model.retriedDeliveries.contains(deliveryID)
                recoveryButton(done ? "다시 시도 요청함" : "다시 시도", icon: "arrow.clockwise", disabled: done, id: "message.retry") {
                    model.submit(.retryDelivery(deliveryID: deliveryID))
                }
            }
            if message.state == .cancelled {
                let done = model.undoRequested.contains(message.id)
                recoveryButton(done ? "되돌리기 요청함" : "되돌리기 요청", icon: "arrow.uturn.backward", disabled: done, id: "message.undo") {
                    model.submit(.requestUndo(messageID: message.id))
                }
            }
        }
    }

    private func recoveryButton(_ title: String, icon: String, disabled: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 8).frame(height: 22)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.cardInk.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.hejo).disabled(disabled).foregroundStyle(disabled ? palette.cardSubtle : palette.cardInk)
        .accessibilityIdentifier(id)
    }

    private var stateColor: Color {
        message.state == .failed ? TerminalPalette.error : palette.cardSubtle
    }
}

/// 직원 메시지 머리줄(사진 · 이름 · 시각). 치수는 `AgentRowRules`가 정한다.
/// 이름은 테마의 진한 글색(`cardInk`)으로 또렷하게, 시각은 옅은 글색(`cardSubtle`)으로 둔다(고정 흰색은 라이트 테마에서 안 보인다).
struct AgentMessageHeader: View {
    let profile: String
    let name: String
    let time: String?
    @Environment(\.palette) private var palette

    init(profile: String, name: String, time: String?) {
        self.profile = profile
        self.name = name
        self.time = time
    }

    var body: some View {
        HStack(spacing: 6) {
            AvatarView(profile: profile, name: name, size: AgentRowRules.avatarSize)
            HStack(spacing: 0) {
                Text(name)
                    .font(.system(size: AgentRowRules.nameFontSize, weight: .semibold))
                    .foregroundStyle(palette.cardInk)
                if let time {
                    Text(" · " + time)
                        .font(.system(size: AgentRowRules.timeFontSize))
                        .foregroundStyle(palette.cardSubtle)
                }
            }
        }
    }
}

// MARK: 허락·질문 카드

struct PendingCard: View {
    let item: Pending
    let members: [Member]
    let model: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var busy = false
    @Local private var answers: [String: String] = [:]

    /// "<직원> · <편명>에서 요청" 줄을 보이는가: 헤드가 넘긴 글에서 생긴 대기(`origin`)를, 그 대기의 주제가 아닌 곳
    /// (곧 원래 주제)에서 볼 때만(REQ-HDG-05 AC-02). 그 대기의 주제 자체에서는 보이지 않는다.
    static func showsOrigin(_ item: Pending, selectedTopicID: String?) -> Bool {
        guard let origin = item.origin else { return false }
        return origin.topicID == selectedTopicID && item.topicID != selectedTopicID
    }

    /// 원래 주제에서 볼 때 카드 위 줄 문구.
    static func originText(_ item: Pending, displayName: String) -> String {
        "\(displayName) · \(item.flightCode)에서 요청"
    }

    static let originButtonTitle = "그 대화 보기"

    static func responseHint(_ item: Pending) -> String {
        switch item {
        case .approval: return "아래 작업을 여기서 허락하거나 거절할 수 있어요."
        case .question: return "작업에 필요한 질문에 여기서 답할 수 있어요."
        }
    }

    var body: some View {
        // 다른 프로젝트 직원의 대기도 원래 주제에 보이므로, 모델이 아는 직원 전부에서 찾는다(모르면 프로필 그대로).
        let name = StaffNames.displayName(of: item.profile, among: members + StaffNames.knownMembers(model))
        VStack(alignment: .leading, spacing: 6) {
            if Self.showsOrigin(item, selectedTopicID: model.selectedTopicID) {
                originLine(name: name)
                Text(Self.responseHint(item))
                    .font(.system(size: 12)).foregroundStyle(palette.cardInk)
            }
            switch item {
            case .approval(let approval): approvalBody(approval, name: name)
            case .question(let question): questionBody(question, name: name)
            }
        }
        .padding(12)
        .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(hex: 0xF2A900), lineWidth: 1.5))
        .bubbleWidth(.card)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.mono(10, .semibold)).tracking(1).foregroundStyle(palette.ticketNumber)
    }

    private func originLine(name: String) -> some View {
        HStack(spacing: 8) {
            Text(Self.originText(item, displayName: name))
                .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.cardInk)
            Spacer(minLength: 8)
            Button(Self.originButtonTitle) {
                let topicID = item.topicID
                Task { await model.openTopic(id: topicID) }
            }
            .buttonStyle(.hejo)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.accent)
            .accessibilityIdentifier("chat.pending.origin")
        }
        .padding(.bottom, 2)
    }

    @ViewBuilder private func approvalBody(_ approval: ApprovalPending, name: String) -> some View {
        label("CLEARANCE REQUEST · \(name)")
        Text(approval.description.isEmpty ? "명령을 실행해도 될까요?" : approval.description).font(.system(size: 13, weight: .bold))
        Text(approval.command)
            .font(.mono(12)).textSelection(.enabled)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.isDark ? Color(hex: 0x1B1D22) : Color(hex: 0xF2F2F3), in: RoundedRectangle(cornerRadius: 6))
        HStack(spacing: 6) {
            ForEach(approval.choices, id: \.self) { choice in
                Button { send(choice) } label: {
                    Text(Self.title(choice, item: item, selectedTopicID: model.selectedTopicID)).font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10).frame(height: 28)
                        .foregroundStyle(choice == .allowOnce ? TerminalPalette.amberInk : (choice == .deny ? TerminalPalette.error : palette.cardInk))
                        .background(choice == .allowOnce ? Color(hex: 0xF2A900) : palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(choice == .allowOnce ? .clear : palette.cardInk.opacity(0.14), lineWidth: 1))
                }
                .buttonStyle(.hejo)
                .disabled(busy)
            }
        }
    }

    static func title(_ choice: ApprovalChoice, item: Pending, selectedTopicID: String?) -> String {
        switch choice {
        case .allowOnce: return "한 번 허락"
        case .allowAlwaysTopic:
            return showsOrigin(item, selectedTopicID: selectedTopicID) ? "\(item.flightCode)에서 항상" : "이 주제에서 항상"
        case .deny: return "거절"
        }
    }

    private func send(_ choice: ApprovalChoice) {
        busy = true
        Task { await model.perform(.respondApproval(item, choice)); busy = false }
    }

    @ViewBuilder private func questionBody(_ question: QuestionPending, name: String) -> some View {
        label("PAGING · \(name)의 질문")
        ForEach(question.questions, id: \.qid) { entry in
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.question).font(.system(size: 13, weight: .semibold))
                if let choices = entry.choices, !choices.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(choices, id: \.self) { choice in
                            let selected = isSelected(entry, choice)
                            Button { toggle(entry, choice) } label: {
                                Text(choice).font(.system(size: 12))
                                    .padding(.horizontal, 10).frame(height: 26)
                                    .foregroundStyle(selected ? TerminalPalette.amberInk : palette.cardInk)
                                    .background(selected ? Color(hex: 0xF2A900) : palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.cardInk.opacity(0.14), lineWidth: 1))
                            }
                            .buttonStyle(.hejo)
                        }
                    }
                } else {
                    TextField("답", text: Binding(get: { answers[entry.qid] ?? "" }, set: { answers[entry.qid] = $0 }))
                        .textFieldStyle(.roundedBorder).font(.system(size: 12))
                }
            }
        }
        Button { submitAnswers(question) } label: {
            Text("답하기").font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).frame(height: 28)
                .foregroundStyle(TerminalPalette.amberInk).background(Color(hex: 0xF2A900), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.hejo).disabled(busy)
    }

    private func isSelected(_ entry: PendingQuestion, _ choice: String) -> Bool {
        QuestionAnswers.isSelected(current: answers[entry.qid], choice: choice)
    }

    private func toggle(_ entry: PendingQuestion, _ choice: String) {
        answers[entry.qid] = QuestionAnswers.toggled(current: answers[entry.qid], choice: choice, multiSelect: entry.multiSelect)
    }

    private func submitAnswers(_ question: QuestionPending) {
        let payload = QuestionAnswers.payload(for: question, answers: answers)
        busy = true
        Task { await model.perform(.respondQuestion(item, answers: payload)); busy = false }
    }
}

// MARK: 말풍선 폭

/// 행 내용 폭(이 배치에 제안된 폭)에서 `BubbleMetrics`로 최대 폭을 구해 자식에게 그만큼만 제안하고, 행 폭 안 앞(또는 뒤)에 붙인다.
/// 상태·기하 읽기 없이 제안 폭만으로 정하므로 창 크기·채팅 칸 폭이 바뀌면 같은 배치 단계에서 줄바꿈이 다시 잡힌다.
struct BubbleWidthLayout: Layout {
    enum Kind: Sendable { case bubble, card }

    var kind: Kind
    var trailing = false
    var probe: BubbleWidthProbe?

    func maxWidth(rowContentWidth width: CGFloat) -> CGFloat {
        kind == .card ? BubbleMetrics.cardMaxWidth(rowContentWidth: width) : BubbleMetrics.bubbleMaxWidth(rowContentWidth: width)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        guard let row = proposal.width else { return child.sizeThatFits(proposal) }
        let size = child.sizeThatFits(ProposedViewSize(width: maxWidth(rowContentWidth: row), height: nil))
        return CGSize(width: row, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let limit = maxWidth(rowContentWidth: bounds.width)
        let size = child.sizeThatFits(ProposedViewSize(width: limit, height: nil))
        probe?.record(rowContentWidth: bounds.width, size: size)
        let x = trailing ? bounds.maxX - size.width : bounds.minX
        child.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(size))
    }
}

/// 말풍선 배치가 실제로 정한 크기를 적는 상자(시험용, 기본은 없음). 화면 동작에는 영향이 없다.
final class BubbleWidthProbe: @unchecked Sendable {
    private(set) var records: [(rowContentWidth: CGFloat, size: CGSize)] = []

    func record(rowContentWidth: CGFloat, size: CGSize) { records.append((rowContentWidth, size)) }

    /// 마지막으로 적힌 말풍선 크기.
    var lastSize: CGSize? { records.last?.size }
}

private struct BubbleWidthProbeKey: EnvironmentKey {
    static let defaultValue: BubbleWidthProbe? = nil
}

extension EnvironmentValues {
    var bubbleWidthProbe: BubbleWidthProbe? {
        get { self[BubbleWidthProbeKey.self] }
        set { self[BubbleWidthProbeKey.self] = newValue }
    }
}

extension View {
    /// 말풍선(·카드) 최대 폭을 행 내용 폭에 비례하게 건다(`BubbleMetrics`).
    func bubbleWidth(_ kind: BubbleWidthLayout.Kind, trailing: Bool = false, probe: BubbleWidthProbe? = nil) -> some View {
        BubbleWidthLayout(kind: kind, trailing: trailing, probe: probe) { self }
    }
}

/// 환승 띠: 헤드가 다른 주제에서 연결해 만든 사용자 글(`Message.route`, 계약 V7.5) 위에 붙는다.
/// 글 본문은 헤드가 답하던 사용자 글 그대로이고, 브리핑은 전달에만 붙어 화면에 없다(계약 9.7절).
struct RouteRibbon: View {
    let route: MessageRoute
    let model: TerminalModel
    @Environment(\.palette) private var palette

    /// 띠를 붙일 글의 연결 정보: 사용자 글이고 `route`가 있을 때만(직원 답·연결 없는 글은 `nil`).
    static func route(for message: Message) -> MessageRoute? {
        message.authorKind == .user ? message.route : nil
    }

    /// 띠 앞 표식("↘ TWR").
    static let badge = "↘ " + TerminalModel.controlRoomGateLabel

    /// 띠 설명: 헤드가 대신 쓴 지시문(`route.authored == "head"`, V7.7)이면 "관제탑이 대신 쓴 지시", 그 밖은 "관제탑이 연결한 글".
    static func caption(for route: MessageRoute) -> String {
        route.isHeadAuthored ? "관제탑이 대신 쓴 지시" : "관제탑이 연결한 글"
    }

    /// 띠 전체 문구(표식 · 설명). 예: "↘ TWR · 관제탑이 대신 쓴 지시".
    static func text(for route: MessageRoute) -> String {
        "\(badge) · \(caption(for: route))"
    }

    var body: some View {
        let caption = Self.caption(for: route)
        HStack(spacing: 8) {
            Text(Self.badge)
                .font(.mono(10, .bold)).foregroundStyle(TerminalPalette.amberInk)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 4))
            Text(caption).font(.system(size: 12, weight: .medium)).foregroundStyle(palette.cardInk)
            Spacer(minLength: 8)
            Button("원래 대화 보기") { Task { await model.openRouteOrigin(route) } }
                .buttonStyle(.hejo)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.accent)
                .accessibilityIdentifier("chat.route.origin")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.accent.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(caption)
    }
}
