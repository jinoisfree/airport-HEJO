// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 오른쪽 채팅 카드: 탑승권 머리, 메시지(허락한 일은 CLEARED 도장), 허락·질문 카드, 입력창.
/// 파일·글 끌어다 놓기는 카드 전체(메시지 목록과 입력창 어디든)가 한 곳(`chatDrop`)에서 받는다.
struct ChatView: View {
    let model: TerminalModel
    var inHub = false
    /// 다른 창(금융 창)이 이 채팅 화면을 쓸 때 입력창 위에 얹는 자리. 일반 채팅은 비워 둔다.
    var composerSlot = ChatComposerSlot()
    @Environment(\.palette) private var palette
    @Environment(\.isLightTerminal) private var light
    @Environment(\.chatDropProbe) private var dropProbe
    /// 끌어다 놓은 것 중 받지 않은 폴더 안내(한 줄). 다음 놓기·주제 바꾸기·글 입력·모델의 새 안내가 오면 지운다.
    @Local private var dropNotice: String?
    @Environment(\.isEnabled) private var enabled
    @EffectiveReduceMotion private var reduceMotion
    @Local private var flip = DevFlipModel()
    /// 지금 화면에 붙인 개발실 연결. 앞면의 개발실 창과 뒷면이 함께 쓴다. 보관은 `model.devRooms`가 한다.
    @Local private var devRoom: DevRoom? = nil
    /// 창이 보이는지 확인될 때만 개발실과 미니 모니터를 갱신한다.
    @Local private var windowVisible = false
    /// 창에 시트(푸시 검토, 금고 승인 등)가 떠 있다. 그동안 스스로 뒤집으면 시트를 띄운 면이 내려가 시트가 닫힌다.
    @Local private var sheetOpen = false

    var body: some View {
        let session = devSession
        let side = flip.state.mounted(topicID: devPair?.topicID, paired: session != nil)
        // 뒷면이거나 도는 동안에는 놓기를 받지 않는다(놓은 파일이 보이지 않는 앞면 초안에 붙는다).
        let showsTower = side == .tower && !flip.state.blocksInput
        // 뒷면을 보는 동안에는 개발실 입력창이 끌기를 직접 받는다.
        let showsDev = side == .dev && !flip.state.blocksInput
        DevFlipCard(flip: flip, active: session != nil, onWindowVisible: { windowVisible = $0 }, onSheet: { sheetOpen = $0 }) {
            VStack(spacing: 0) {
                if let topic = model.selectedTopic {
                    ChatBoardingPass(topic: topic, project: model.selectedProject, model: model, side: side) {
                        flip.flip(reduceMotion: reduceMotion) { model.navigation.clearFocus() }
                    }
                    if side == .dev, let session, let link = devLink {
                        let waiting = frontRequests(topic, light: light).count
                        if waiting > 0 {
                            Label("헤드 · 내 답 대기 \(waiting)", systemImage: "bell")
                                .font(.caption.bold()).foregroundStyle(.orange)
                        }
                        // 머리 카드 우클릭 명령의 안내는 그 바로 아래에 둔다(입력창과 최근 기록을 밀지 않는다).
                        if let notice = model.notice {
                            noticeLine(notice).padding(.top, 6)
                                .accessibilityIdentifier("chat.devRoom.notice")
                        }
                        DevRoomBackView(session: session, link: link, model: model)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(alignment: .bottom) { copiedToast(topic) }
                        // 위쪽 막대는 고른 주제에 통화 줄이 있으면 끊기 버튼을 감춘다. 뒷면에서도 끊을 수 있게 같은 줄을 둔다.
                        voiceBar(topic.id)
                    } else {
                        towerSide(topic, session: session)
                            .environment(\.macPreviewVisible, showsTower && windowVisible && !sheetOpen)
                    }
                } else {
                    if !light, model.isHeadSelected, !model.isHeadSpaceReadOnly {
                        VaultApprovalEntry(model: model).id(ObjectIdentifier(model.vaultApproval))
                    }
                    emptyState
                    voiceBar(nil)
                }
            }
            .modifier(StudioFlightScope(workspace: side == .dev ? session?.workspace : nil, link: devLink))
        }
        // 카드(질문창 등)가 떠 있는 동안에는 채팅 칸이 놓기를 받지 않는다(질문창의 받는 곳이 따로 있다).
        .chatDrop(enabled: showsTower && model.overlay == nil && (model.selectedTopic.map { !$0.archived } ?? false),
                  passthrough: showsDev && model.overlay == nil, cornerRadius: 16, onDropFiles: dropFiles)
        .onChange(of: model.selectedTopicID) { _, _ in dropNotice = nil }
        .task(id: light) {
            if !light { await model.resumeVaultPollingIfNeeded() }
        }
        .onChange(of: model.draft.text) { _, _ in dropNotice = nil }
        .onChange(of: model.notice) { _, notice in if notice != nil { dropNotice = nil } }
        .onChange(of: flipScope(session), initial: true) { _, scope in
            flip.sync(topicID: scope.topicID, paired: scope.paired)
            guard scope.paired == true else { return }
            // 창이 가려져 있으면 볼 사람이 없으므로 회전 없이 바꾼다.
            flip.follow(requests: scope.requests, held: scope.held, reduceMotion: reduceMotion || !windowVisible) {
                model.navigation.clearFocus()
            }
        }
        .onChange(of: backReady(session)) { _, ready in if ready { flip.backReady() } }
        .onChange(of: !inHub && enabled && showsTower && windowVisible && !sheetOpen && model.isHeadSelected,
                  initial: true) { _, visible in
            if visible { model.visibleTower = flip }
            else if model.visibleTower === flip { model.visibleTower = nil }
        }
        // 채팅 카드는 설정·금융 화면에 가려져도 내려가지 않고 막히기만 하므로(`TerminalRootView`), 막혔거나 창이 가려졌으면 갱신을 멈춘다.
        .task(id: DevWatch(topicID: model.selectedTopic?.id, pair: devPair, watching: enabled && windowVisible)) { await watchDevRoom() }
        .onDisappear {
            if model.visibleTower === flip { model.visibleTower = nil }
            closeDevRoom()
        }
        .foregroundStyle(palette.cardInk)
        .shadow(color: .black.opacity(palette.isDark ? 0.45 : 0.18), radius: 24, y: 12)
    }

    /// 앞면(관제실 대화): 머리 아래의 대화 목록·안내·입력창.
    @ViewBuilder private func towerSide(_ topic: Topic, session: HeadDevSession?) -> some View {
        if !light, model.isHeadSelected, !model.isHeadSpaceReadOnly {
            VaultApprovalEntry(model: model)
                .id(ObjectIdentifier(model.vaultApproval))
                .id(model.avatars.generation)
        }
        MessageList(model: model, topic: topic, devRoom: devRoomSlot(session))
            .id(topic.id)
            .environment(\.agentPhotoClient, model.pluginClient)
            .frame(maxWidth: .infinity, maxHeight: .infinity)   // 머리·입력창을 뺀 높이를 모두 쓴다
            .overlay(alignment: .bottom) { copiedToast(topic) }
        if let notice = dropNotice ?? model.notice {
            noticeLine(notice)
        } else if !model.writingNewTopic, !topic.archived, let hint = model.draft.attachmentTextHint {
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
        // 보안 입력 카드(75·83~86차): 목록은 모델이 읽고, 그 헤드 주제를 보는 동안 전체·라이트 모두 입력창 바로 위에 고정한다.
        if SecureInputCardRules.isMounted(
            isHeadSelected: model.isHeadSelected, isHeadSpaceReadOnly: model.isHeadSpaceReadOnly,
            watchedTopicID: model.headSecureInputTopicID, topicID: topic.id) {
            SecureInputCards(center: model.secureInputs, topicID: topic.id)
                .id(topic.id)
        }
        if !light, DeviceActivityModel.shared.request?.topicID == topic.id {
            DeviceApprovalView()
        }
        voiceBar(topic.id)
        ChatComposer(model: model, topic: topic)
            .disabled(composerSlot.lock != nil)
    }

    /// 실패 안내 한 줄. 앞면과 뒷면이 같은 모양을 쓴다.
    private func noticeLine(_ notice: String) -> some View {
        Text(notice)
            .font(.system(size: 12)).foregroundStyle(TerminalPalette.error)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 6)
    }

    @ViewBuilder private func copiedToast(_ topic: Topic) -> some View {
        if let status = model.conversationCopyStatus, status.topicID == topic.id {
            ConversationCopiedToast(text: status.text)
        }
    }

    // MARK: 짝인 개발실

    /// 보는 주제의 짝. 라이트 화면에는 개발 모양이 없다.
    private var devLink: DevLink? { light ? nil : model.selectedTopic?.devLink }

    /// 짝의 신원(단계·상태가 바뀌어도 같다).
    private var devPair: DevPair? {
        guard !inHub else { return nil }
        guard let topic = model.selectedTopic, let link = devLink else { return nil }
        return DevPair(topicID: topic.id, jobID: link.jobID)
    }

    /// 지금 보는 짝의 개발실 연결. 이전 주제의 것은 쓰지 않는다.
    private var devSession: HeadDevSession? {
        guard let devRoom, devRoom.pair == devPair else { return nil }
        return devRoom.session
    }

    private func devRoomSlot(_ session: HeadDevSession?) -> DevRoomSlot? {
        guard let session, let link = devLink else { return nil }
        return DevRoomSlot(link: link, session: session, flip: flip)
    }

    /// 뒤집기가 맞출 값. 고른 주제의 내용이 아직 없으면 `paired`가 `nil`이다.
    private func flipScope(_ session: HeadDevSession?) -> DevFlipScope {
        let side = flip.state.side, resting = !flip.state.blocksInput
        guard let topic = model.selectedTopic else {
            return DevFlipScope(topicID: model.selectedTopicID, paired: nil, side: side, resting: resting)
        }
        guard session != nil else { return DevFlipScope(topicID: nil, paired: false, side: side, resting: resting) }
        // 가려졌거나 카드·시트가 떠 있으면 풀린 뒤에 뒤집는다. 금고 결정은 보내는 동안 목록에서 먼저 빠지므로 끝날 때까지 돌아가지 않는다.
        let writing = side == .dev ? session?.workspace.text.isEmpty == false :
            !model.draft.text.isEmpty || model.topicStart?.hasContent == true
        let held = writing || !enabled || model.overlay != nil || sheetOpen || (model.isHeadSelected && model.vaultApproval.busy)
        return DevFlipScope(
            topicID: topic.id, paired: true, requests: frontRequests(topic, light: light), held: held, side: side, resting: resting)
    }

    /// 앞면에서 사용자의 답을 기다리는 것들의 id. 조건은 앞면(`towerSide`, 대기 카드는 `MessageList`)이 그리는 조건과 같다.
    func hubRequests(_ topic: Topic) -> Set<String> {
        var ids = frontRequests(topic, light: false)
        for message in model.messages.items where message.topicID == topic.id &&
            message.authorKind == .agent && message.state == .completed {
            for card in message.choiceCards ?? [] where card.isActionable { ids.insert("choice-" + card.id) }
        }
        return ids
    }

    private func frontRequests(_ topic: Topic, light: Bool) -> Set<String> {
        var ids = Set(model.pendingForSelectedTopic.map { "pending-" + $0.id })
        if !light, model.isHeadSelected, !model.isHeadSpaceReadOnly {
            let now = Int(Date().timeIntervalSince1970)
            ids.formUnion(model.vaultApproval.items.filter { $0.expires > now }.map { "vault-" + $0.id })
        }
        if SecureInputCardRules.isMounted(
            isHeadSelected: model.isHeadSelected, isHeadSpaceReadOnly: model.isHeadSpaceReadOnly,
            watchedTopicID: model.headSecureInputTopicID, topicID: topic.id) {
            ids.formUnion(model.secureInputs.items.map { "secure-" + $0.id })
        }
        // 허락이 끝나 실행 중인 요청도 `request`에 남는다. 카드(`DeviceApprovalView`)는 답을 기다릴 때만 뜬다.
        let device = DeviceActivityModel.shared
        if !light, device.state == .pending, let request = device.request, request.topicID == topic.id {
            ids.insert("device-" + request.id)
        }
        return ids
    }

    /// 뒷면 채팅이 열렸는가(`DevRoomBackView`가 '여는 중' 글 대신 채팅을 그리는 조건).
    private func backReady(_ session: HeadDevSession?) -> Bool {
        guard let session, let link = devLink else { return false }
        return session.workspace.selectedID == link.jobID
    }

    /// 짝에 맞는 연결을 꺼내고, 보이는 동안 갱신한다. 주제를 떠나거나 뷰가 사라지면 `.task`가 취소돼 끝난다.
    private func watchDevRoom() async {
        guard let pair = devPair, let link = devLink else {
            closeDevRoom()
            // 주제는 있는데 짝이 없다: 짝이 사라진 것이 확인됐다. 라이트 화면은 짝을 보지 않을 뿐이라 버리지 않는다.
            if !light, !inHub, let topic = model.selectedTopic { model.devRooms.drop(topicID: topic.id) }
            // 고른 주제의 내용만 잠시 없으면 `devRoom`을 둔다. 돌아왔을 때 앞면이 비치지 않고 보던 뒷면이 바로 나온다.
            if let devRoom, model.selectedTopic != nil || devRoom.pair.topicID != model.selectedTopicID { self.devRoom = nil }
            return
        }
        if devRoom?.pair != pair { closeDevRoom() }
        let session = model.devRooms.session(topicID: pair.topicID, jobID: pair.jobID) { HeadDevSession.make(for: model) }
        guard let session else {
            devRoom = nil
            return
        }
        // 서버가 바뀌어 보관함이 비워졌으면 같은 짝이라도 연결이 새것이다.
        if devRoom?.pair != pair || devRoom?.session !== session { devRoom = DevRoom(pair: pair, session: session) }
        guard enabled, windowVisible else {
            session.detach()
            return
        }
        await session.attach(link)
        guard !Task.isCancelled else { return }
        await session.run()
    }

    /// 갱신만 멈춘다. 연결(뒷면의 초안·고른 탭)은 `model.devRooms`에 남는다.
    private func closeDevRoom() {
        guard let devRoom else { return }
        devRoom.session.detach()
    }

    /// 놓은 것 중 폴더는 받지 않고 한 줄로 알리며, 나머지 파일은 `attachURLs` 한 번으로 넘긴다(크기·개수 검사는 기존 첨부 규칙).
    private func dropFiles(_ urls: [URL]) {
        let split = ChatDropFiles.split(urls)
        dropNotice = ChatDropFiles.folderNotice(split.folders)
        dropProbe?.record(files: split.files, notice: dropNotice)
        guard !split.files.isEmpty else { return }
        model.submit(model.writingNewTopic ? .attachURLsToTopicStart(split.files) : .attachURLs(split.files))
    }

    /// 통화 줄. 통화 중에는 음성대화 주제에만, 준비할 일과 실패는 버튼을 누른 자리의 채팅에 보인다.
    @ViewBuilder private func voiceBar(_ topicID: String?) -> some View {
        if VoiceCallPlacement.showsBar(model.voiceCall, topicID: topicID) {
            VoiceCallBar(calling: model.voiceCall, openHeadSettings: {
                guard model.ensureFullMode() else { return }
                model.navigation.openSettings(.controlRoom)
            })
        }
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

/// 통화 줄이 놓일 자리. 위쪽 막대와 채팅이 같은 규칙을 쓴다.
@MainActor
enum VoiceCallPlacement {
    static func showsBar(_ calling: any VoiceCalling, topicID: String?) -> Bool {
        guard calling.phase.isInCall, let callTopic = calling.topicID else { return true }
        return callTopic == topicID
    }
}

/// 채팅 화면의 입력창 위 자리. 채팅 화면을 복제하지 않고 다른 창이 끼워 넣을 수 있는 것은 이 둘뿐이다.
struct ChatComposerSlot {
    /// 입력을 막는 이유. 값이 있으면 그 글을 보이고 입력창을 쓸 수 없게 한다.
    var lock: String?
    /// 입력창 바로 위에 붙이는 표시(금융 창의 "금융 총괄에게 묻기" 항목).
    var accessory: AnyView?
}

/// 짝의 신원: 헤드 주제와 개발 작업.
private struct DevPair: Equatable {
    let topicID: String
    let jobID: String
}

/// 짝에 맞춰 연 개발실 연결.
private struct DevRoom {
    let pair: DevPair
    let session: HeadDevSession
}

/// 뒤집기 상태를 맞출 때: 주제가 바뀌거나 짝이 생기고 사라질 때, 앞면 요청이 바뀌거나 회전이 끝날 때.
private struct DevFlipScope: Equatable {
    /// 짝이 있거나 아직 내용이 없는 고른 주제. 짝이 없으면 `nil`이다(짝 없는 주제끼리 옮길 때 다시 그리지 않는다).
    let topicID: String?
    /// 짝의 유무. 고른 주제의 내용이 아직 없으면 `nil`(보던 면을 그대로 둔다).
    let paired: Bool?
    /// 앞면에서 사용자의 답을 기다리는 것들.
    var requests: Set<String> = []
    /// 지금은 스스로 뒤집지 않는다.
    var held = false
    let side: DevSide
    let resting: Bool
}

/// 개발실 갱신을 새로 걸 때: 주제나 짝이 바뀌거나 채팅이 가려지고 다시 보일 때.
private struct DevWatch: Equatable {
    /// 내용을 읽은 주제. 짝이 없는 주제로 바뀌어도 그 주제의 옛 연결을 버리게 짝과 따로 본다.
    let topicID: String?
    let pair: DevPair?
    let watching: Bool
}

// MARK: 탑승권 머리

/// 채팅 머리: 모델 값을 갈래 B의 `BoardingPassHeader`(바깥 여백 포함 76pt 고정, 한도 `BoardingPassMetrics.maxHeaderHeight` 80)에 잇는다.
/// 메시지 목록 위에 따로 놓이고(`ChatView`의 `VStack`) 남은 높이는 목록이 쓴다. 문맥 메뉴는 제목 바꾸기·주제 보관·삭제, 복사 버튼은 H9.
struct ChatBoardingPass: View {
    let topic: Topic
    let project: Project?
    let model: TerminalModel
    /// 짝이 있는 주제의 DEV PASS가 보일 지금 면과, 오른쪽 칸을 눌렀을 때 할 일.
    var side = DevSide.tower
    var onFlip: () -> Void = {}

    @Environment(\.isLightTerminal) private var light
    @Environment(\.palette) private var palette
    @Local private var pendingDeletion: TopicDeleteConfirmation?
    @Local private var showingVault = false

    var body: some View {
        if light {
            // 상단 선택기에 있는 주제 제목을 반복하지 않고, 같은 탑승권의 편명·상태·조작을 한 줄에 둔다.
            let pass = header
            HStack(spacing: 10) {
                Text(CustomerOriginText.line(topic.flightCode, topic: topic))
                    .font(.mono(12, .semibold)).foregroundStyle(palette.ticketNumber).lineLimit(1)
                FlapTiles(cells: Array(shownStatus.rawValue), ink: TerminalPalette.tileInk(StatusTone(shownStatus)),
                          size: BoardingPassMetrics.flapCellSize, fontSize: BoardingPassMetrics.flapFontSize)
                Spacer(minLength: 0)
                if model.isHeadSelected, !model.isHeadSpaceReadOnly {
                    Button { showingVault = true } label: {
                        Image(systemName: "lock.shield").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.hejo)
                    .help("금고 및 잠금 요청").accessibilityLabel("금고 및 잠금 요청")
                    .popover(isPresented: $showingVault) {
                        VaultApprovalEntry(model: model, style: .full).padding(.top, 12).frame(width: 360)
                    }
                }
                BoardingPassCopyButton(isCopying: pass.isCopying, action: pass.onCopy)
                Menu {
                    ForEach(Array(pass.menu.items(archived: topic.archived).enumerated()), id: \.offset) { _, item in
                        Button(item.title, action: item.action).disabled(!item.enabled)
                    }
                    if let target = pass.menu.deletionTarget {
                        Divider()
                        TopicDeleteMenuItem(target: target, pending: $pendingDeletion)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("주제 관리").accessibilityLabel("주제 관리")
                .accessibilityIdentifier("chat.topic.menu")
            }
            .padding(.horizontal, 12).padding(.top, 10)
            .topicDeleteAlert($pendingDeletion)
        } else if let link = topic.devLink {
            DevPassHeader(link: link, side: side, onFlip: onFlip)
                .contextMenu {
                    ForEach(Array(devMenuItems.enumerated()), id: \.offset) { _, item in
                        Button(item.title, action: item.action).disabled(!item.enabled)
                    }
                    if let target = header.menu.deletionTarget {
                        Divider()
                        TopicDeleteMenuItem(target: target, pending: $pendingDeletion)
                    }
                }
                .topicDeleteAlert($pendingDeletion)
        } else {
            header
        }
    }

    /// DEV PASS 우클릭 메뉴(삭제 제외). 기본 탑승권의 메뉴에, DEV PASS에 버튼이 없는 '대화 복사'를 더한다.
    var devMenuItems: [BoardingPassMenu.Item] {
        let pass = header
        return pass.menu.items(archived: topic.archived) + [
            BoardingPassMenu.Item(title: BoardingPassHeader.copyTitle, enabled: !pass.isCopying, action: pass.onCopy),
        ]
    }

    /// 머리에 보일 상태. 맡기고 기다리는 동안에는 주제 줄과 같은 상태이고, 그 밖에는 서버의 상태 그대로다.
    private var shownStatus: TopicStatus {
        TopicWaiting.status(for: topic, hasPending: !model.pending.items(forTopic: topic.id).isEmpty)
    }

    /// 모델 값을 채운 탑승권 머리(시험이 같은 값을 본다).
    var header: BoardingPassHeader {
        BoardingPassHeader(
            topic: topic, project: project, gateCode: Self.gateCode(topic: topic, model: model),
            recipient: Self.recipient(topic: topic, project: project, model: model),
            status: shownStatus, originBadge: CustomerOriginText.badge(for: topic),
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

/// 미리 만들어진 행, 가려진 창, 다른 화면에 덮여 막힌 채팅(`TerminalRootView`)은 보인 것으로 세지 않는다.
private struct ReplyVisibility: ViewModifier {
    let model: TerminalModel
    let message: Message
    @Environment(\.appearsActive) private var active
    @Environment(\.isEnabled) private var enabled
    @Local private var inViewport = false

    func body(content: Content) -> some View {
        // 완료될 때 뷰 구조가 바뀌면 행이 새로 만들어져 나타내기와 밀어 올리기가 끊기므로, 대상인지는 값으로만 가른다.
        let counts = message.authorKind == .agent && message.state == .completed
        content
            .onGeometryChange(for: Bool.self) { proxy in
                guard let viewport = proxy.bounds(of: .scrollView) else { return false }
                return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
            } action: { inViewport = $0 }
            .onChange(of: counts && inViewport && active && enabled && model.overlay == nil, initial: true) { _, visible in
                if visible { model.replyDisplayed(message) } else { model.replyHidden(message) }
            }
            .onDisappear { model.replyHidden(message) }
            .environment(\.isRowVisible, inViewport)
    }
}

/// 행 하나에서 지금 화면에 온전히 들어온 커밋·대상 브랜치 줄(`PushNoticeTarget`).
struct PushNoticeLines: PreferenceKey {
    static let defaultValue: Set<MarkdownListItem> = []
    static func reduce(value: inout Set<MarkdownListItem>, nextValue: () -> Set<MarkdownListItem>) { value.formUnion(nextValue()) }
}

/// 본문이 그 줄 뒤에 두어 자리를 잰다. 줄의 일부만 걸치면 보인 것이 아니다(0.5pt까지는 반올림 오차로 본다).
struct PushNoticeLineMark: View {
    let line: MarkdownListItem

    var body: some View {
        GeometryReader { proxy in
            let frame = CGRect(origin: .zero, size: proxy.size)
            let viewport = proxy.bounds(of: .scrollView)?.insetBy(dx: -0.5, dy: -0.5)
            Color.clear.preference(key: PushNoticeLines.self, value: !frame.isEmpty && viewport?.contains(frame) == true ? [line] : [])
        }
    }
}

/// 말로 한 푸시의 자동 서명이 쓰는 '보였음'(계약 6절). 읽음(`ReplyVisibility`)은 행이 조금만 걸쳐도 세므로 쓰지 않는다.
/// 커밋 줄과 대상 브랜치 줄이 같은 때에 온전히 보여야 한다. 가려진 채팅을 세지 않는 조건은 읽음과 같다.
private struct PushTargetVisibility: ViewModifier {
    let model: TerminalModel
    let message: Message
    @Environment(\.appearsActive) private var active
    @Environment(\.isEnabled) private var enabled
    @Local private var lines: Set<MarkdownListItem> = []

    func body(content: Content) -> some View {
        let counts = message.authorKind == .agent && message.state == .completed && active && enabled && model.overlay == nil
        content
            .onPreferenceChange(PushNoticeLines.self) { lines = $0 }
            .onChange(of: counts ? PushNoticeTarget(lines) : nil, initial: true) { _, target in
                if let target { model.pushTargetDisplayed(message, target: target) }
            }
    }
}

/// 보이는 첫 행과 하단 표식을 같은 레이아웃에서 읽는다. 미리 만든 행은 포함하지 않는다.
/// 하단 표식(`bottom`)은 정착 보정에만 쓴다. '맨 아래에 붙어 있는가'는 실제 스크롤 위치(`ChatScrollReading`)로 정한다.
struct ChatViewport: PreferenceKey, Equatable, Sendable {
    var first: ChatReadingPosition.Row?
    var firstHeight: CGFloat = 0
    var firstOffset: CGFloat = 0
    var width: CGFloat?
    var bottom = false
    /// 지난 글 자리(`OlderMessages`)가 보이는 높이.
    var olderRoom: CGFloat = 0
    /// 그 자리에 실제로 보이는 글이 있는가. 흐르는 답과 대기 카드는 그 위가 비어도 보이므로 세지 않는다.
    var showsOlderRow = false
    static let defaultValue = ChatViewport()

    /// 지난 글 자리가 보이는데 글이 하나도 없다. 게으른 목록이 제 높이를 실제보다 길게 어림하면 그렇다. 1pt까지는 반올림 오차로 본다.
    var isBlank: Bool { olderRoom > 1 && !showsOlderRow }

    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        if value.first == nil, next.first != nil {
            value.first = next.first
            value.firstHeight = next.firstHeight
            value.firstOffset = next.firstOffset
            value.width = next.width
        }
        value.bottom = value.bottom || next.bottom
        value.olderRoom = max(value.olderRoom, next.olderRoom)
        value.showsOlderRow = value.showsOlderRow || next.showsOlderRow
    }
}

/// 대화 목록 끝의 개발실 창이 쓰는 값. 클로저를 두지 않아 채팅 카드가 다시 그려져도(글자 입력 등) 값이 같으면 목록은 그대로다.
struct DevRoomSlot: Equatable {
    let link: DevLink
    let session: HeadDevSession
    let flip: DevFlipModel

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.link == rhs.link && lhs.session === rhs.session && lhs.flip === rhs.flip
    }

    /// 창이 생기고 사라지거나 아래 띠가 바뀌면 달라지는 표식. 본문 높이는 고정이라 새 기록에는 바뀌지 않는다.
    var growthMark: String { "|dev|" + (DevRoomWindow.notice(for: link) ?? "") }
}

private struct RowVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// 채팅 행이 화면에 보이는가(채팅 밖에서는 늘 참). 목록은 화면 밖의 행도 만들어 두므로, 보일 때만 해야 하는 일(사진 읽기, 화면 연결)은 이 값을 따른다.
    var isRowVisible: Bool {
        get { self[RowVisibleKey.self] }
        set { self[RowVisibleKey.self] = newValue }
    }
}

/// 개발실 창 한 줄. 팀장 이름을 여기서 읽어, 개발실 갱신이 대화 목록을 다시 그리지 않게 한다.
private struct DevRoomRow: View {
    let slot: DevRoomSlot
    let model: TerminalModel
    @EffectiveReduceMotion private var reduceMotion

    var body: some View {
        DevRoomWindowView(
            link: slot.link, leadName: slot.session.leadName, workspace: slot.session.workspace,
            onOpen: { slot.flip.flip(reduceMotion: reduceMotion) { model.navigation.clearFocus() } })
    }
}

/// 채팅 행 하나를 그리는 데 목록이 넘기는 값. 행이 읽는 모델 값은 행이 스스로 관찰한다.
struct MessageRowKey: Equatable, Identifiable {
    /// 화면용 id, 글, 아직 보내는 중인가.
    let row: ChatRow
    let members: [Member]
    let gate: String
    let cardButtons: [String]
    /// 행 중간의 읽던 자리로 갈 때만 그 행에 표식을 단다.
    let target: ChatReadingPosition.Row?

    var id: String { row.id }
    var message: Message { row.message }

    /// 직원의 답 수(`replyCount`)만 빼고 모두 견준다. 답이 끝날 때마다 늘지만 행은 읽지 않는다. 필드를 더하면 여기에도 더한다.
    static func == (old: Self, new: Self) -> Bool {
        old.row == new.row && old.gate == new.gate && old.cardButtons == new.cardButtons && old.target == new.target
            && old.members.elementsEqual(new.members) { old, new in
                var old = old
                old.replyCount = new.replyCount
                return old == new
            }
    }
}

/// 받은 값이 같으면 다시 그리지 않는 행.
private struct StableRow<Content: View>: View, @MainActor Equatable {
    let key: MessageRowKey
    @ViewBuilder let content: () -> Content

    static func == (old: Self, new: Self) -> Bool { old.key == new.key }

    var body: some View { content() }
}

/// 화면에 보이는 만큼만 만드는 지난 글. 값이 같으면 다시 그리지 않는다.
/// 전혀 보이지 않는 동안에는 글의 내용이 바뀌어도 미뤄 둔다: 다시 그리면 높이를 새로 어림해 아래의 보던 자리가 크게 밀린다.
private struct OlderMessages<Row: View>: View, @MainActor Equatable {
    let rows: [MessageRowKey]
    let isVisible: Bool
    @ViewBuilder let row: (MessageRowKey) -> Row

    static func == (old: Self, new: Self) -> Bool {
        new.isVisible ? old.rows == new.rows : old.rows.map(\.id) == new.rows.map(\.id)
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: BubbleEntrance.rowSpacing) { ForEach(rows, content: row) }
    }
}

/// 게으른 목록 밖의 행. 화면에서 한 화면 넘게 떨어진 채 한동안 바뀌지 않으면 잰 높이의 빈자리로 바꿔, 글이 쌓여도 장면마다 드는 일이
/// 늘지 않게 한다. 어림이 아니라 잰 높이라 보던 자리가 밀리지 않는다.
private struct TailRow<Row: View>: View {
    private struct Place: Equatable {
        let isNear: Bool
        let width: CGFloat
    }

    private struct Change: Equatable {
        let key: MessageRowKey
        let keepsDrawing: Bool
        let width: CGFloat?
    }

    let key: MessageRowKey
    /// 글이 나타나는 중이거나 행 밖의 일로 높이가 바뀔 수 있어 그려 두어야 하는가.
    let keepsDrawing: () -> Bool
    /// 폭이 바뀌어 다시 쟀다.
    let onRemeasure: () -> Void
    @ViewBuilder let row: Row
    @Local private var place: Place?
    /// 마지막으로 그렸을 때 잰 크기.
    @Local private var size: CGSize?
    /// 높이가 더 바뀌지 않는가. 답이 끝난 뒤 사진이 붙고 작업 줄이 접히는 데 2초 남짓 걸린다.
    @Local private var isRested = false

    var body: some View {
        let keepsDrawing = keepsDrawing()
        VStack(alignment: .leading, spacing: 0) {
            if isRested, !keepsDrawing, place?.isNear == false, let size {
                Color.clear.frame(height: size.height)
            } else {
                row
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
                        let widthChanged = size.map { $0.width != new.width } ?? false
                        size = new
                        if widthChanged { onRemeasure() }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Place.self) { proxy in
            let near = proxy.bounds(of: .scrollView).map { $0.insetBy(dx: 0, dy: -$0.height).intersects(CGRect(origin: .zero, size: proxy.size)) }
            return Place(isNear: near ?? true, width: proxy.size.width)
        } action: { place = $0 }
        .task(id: Change(key: key, keepsDrawing: keepsDrawing, width: place?.width)) {
            // 창 크기를 끄는 동안에는 빈자리를 두고, 폭이 멈춘 뒤 한 번만 다시 잰다.
            if isRested, size?.width != place?.width {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
            }
            isRested = false
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { isRested = true }
        }
    }
}

struct MessageList: View {
    let model: TerminalModel
    let topic: Topic
    /// 짝인 개발실. 없으면 목록 끝에 아무것도 두지 않는다.
    var devRoom: DevRoomSlot? = nil
    @Environment(\.palette) private var palette
    @Environment(\.isLightTerminal) private var light
    /// 첫 페이지와 읽던 위치가 정착한 뒤에만 행의 나타남을 미리 받기에 알린다.
    @Local private var settledTopicID: String?
    /// 마지막으로 읽은 보이는 영역(보이는 첫 행, 하단 표식, 위쪽 좌표, 거리)과 맨 아래 고정. 목록을 다시 그리지 않게 참조 상자에 둔다.
    /// 스크롤하거나 고정이 바뀔 때마다 목록을 다시 그리면 게으른 목록이 보이지 않는 행 높이를 다시 어림해,
    /// 긴 답 끝에서 문서 높이가 크게 튀고 문서 끝까지 내린 자리를 잃는다. 고정과 새 답 수는 '맨 아래로 가기' 버튼만 관찰한다.
    @Local private var scrollReading = ChatScrollReading()
    private var viewport: ChatViewport { scrollReading.viewport }
    /// 맨 아래 고정. 따라가기·읽던 위치 지우기·'맨 아래로 가기' 버튼의 조건이다. 정착한 뒤에는 실제 스크롤 뷰가 정하고(`ListFollow.isAway`)
    /// `evaluatePinned`가 여기에 옮긴다. 앱이 고정을 바꾸면 그쪽도 함께 바꾼다.
    private var pinnedToBottom: Bool {
        get { scrollReading.pinnedToBottom }
        nonmutating set {
            scrollReading.follow.isAway = !newValue
            guard scrollReading.pinnedToBottom != newValue else { return }
            scrollReading.pinnedToBottom = newValue
            if newValue { scrollReading.clearReplies() }
        }
    }
    @Local private var latestRequested = false
    /// 이어 맞춘 횟수. 값은 쓰지 않고, 바꿔서 목록을 다시 그리는 데만 쓴다(`settle`, 답이 다 나타났을 때).
    @Local private var followPass = 0
    /// 쓰는 중인 답 앞에 끼어든 내 글(화면용 id). 그 글이 화면 위로 밀려나지 않게 맞추는 동안만 있다.
    @Local private var ownTarget: String?
    /// 새 말풍선의 등장 움직임. `scrollReading`처럼 관찰하지 않는 참조 상자라 목록을 다시 그리지 않는다.
    @Local private var entrance = BubbleEntranceTracker()
    /// 새 답을 어디까지 나타냈는가. 역시 관찰하지 않는다(장면마다 목록을 다시 그리지 않는다).
    @Local private var reveal = AnswerRevealTracker()
    /// 게으른 목록 밖, 목록 끝에 따로 두는 글. 역시 관찰하지 않는다.
    @Local private var tail = MessageTail()
    /// 지난 글이 조금이라도 보이는가.
    @Local private var showsOlder = true
    @EffectiveReduceMotion private var reduceMotion
    @Environment(\.latestGlideProbe) private var glideProbe
    @Environment(\.bubbleEntranceProbe) private var entranceProbe

    var body: some View {
        let _ = followPass
        let state = model.messages
        let rows = model.chatRows
        let members = model.crew
        let pending = model.pendingForSelectedTopic
        let ended = endedCall
        // 밀어 올리는 것은 글뿐이라, 글 아래에 대기 카드·통화 종료 줄·개발실 창이 있으면 겹치므로 밀지 않는다.
        let hasRowsBelow = !pending.isEmpty || ended != nil || devRoom != nil
            || (light && DeviceActivityModel.shared.request?.topicID == topic.id)
        let canPush = (pinnedToBottom || latestRequested) && !hasRowsBelow
        // 행을 만들기 전에 판정해야 새 말풍선의 첫 장면이 움직임의 시작 모양으로 그려진다.
        let arrival = entrance.observe(
            BubbleEntrance.snapshot(rows: rows, generation: state.generation, hasMoreBelow: state.hasMoreBelow),
            settled: MessageScrollPolicy.isSettled(topicID: topic.id, settledTopicID: settledTopicID), reduceMotion: reduceMotion,
            canPush: canPush)
        let _ = trackReveal(state, last: rows.last, arrived: arrival.bubbles, canPush: canPush)
        let focus = model.presentation.pendingFocusTopicID == topic.id
        let destination = destination(state, rows: rows, pending: pending, focus: focus)
        // 통화 종료 줄은 생기고 사라지거나 이유 줄이 붙으면 높이가 바뀐다.
        let endedMark = ended.map { "|call|" + (VoiceCallText.endReason($0.reason) ?? "") } ?? ""
        // 탑승권은 새 글 없이도 나타나고 접힌다.
        let ticketMark = "|ticket|" + model.ticketMessageIDs(rows.map(\.message)).joined(separator: "|")
        let growth = growthSignature(rows.last?.message) + pending.map(\.id).joined(separator: "|") + endedMark + (devRoom?.growthMark ?? "")
            + ticketMark
        // 고객 카드 버튼은 주제의 마지막 메시지가 카드일 때 그 카드 아래에만 보인다.
        let activeButtons = CustomerCardRules.activeButtons(in: state.items, hasMoreBelow: state.hasMoreBelow)
        let gate = gateCode
        // 조용한 답은 행을 만들지 않는다(카드 버튼 판정은 위처럼 전체 목록 기준 그대로).
        let keys = rows.filter { !SilentReply.isSilent($0.message) }.map { row in
            MessageRowKey(
                row: row, members: members, gate: gate,
                cardButtons: activeButtons?.messageID == row.message.id ? (activeButtons?.labels ?? []) : [],
                target: target(destination, id: row.message.id))
        }
        let tailStart = tail.start(
            in: keys.map(\.id), hasMoreBelow: state.hasMoreBelow,
            lastGrows: keys.last.map { $0.message.authorKind == .agent && $0.message.state == .streaming } ?? false)
        ScrollViewReader { proxy in
            ScrollView {
                // 게으른 목록은 그리지 않은 행의 높이를 어림한다. 줄마다 자라는 답을 그 안에 두면 어림이 실제의 몇 배로 부풀어, 끝까지 내려도
                // 빈 화면만 남는다. 모두 배치하면 여는 데 몇 배가 걸린다. 그래서 자라는 글만 목록 밖에 두고, 그래도 비면 그때만 모두
                // 옮긴다(`settle`). 지난 글은 바뀔 때만 다시 그린다(다시 그릴 때마다 새로 어림해 보던 자리가 밀린다).
                VStack(alignment: .leading, spacing: BubbleEntrance.rowSpacing) {
                    topFooter(state)
                    if tailStart > 0 {
                        OlderMessages(rows: Array(keys[..<tailStart]), isVisible: showsOlder) { row($0, destination: destination) }
                            .equatable()
                            // 글과 자리를 같은 배치에서 읽어야 둘이 어긋나 빈 화면으로 잘못 보지 않는다.
                            .transformPreference(ChatViewport.self) { $0.showsOlderRow = $0.first != nil }
                            .background { measureOlderRoom() }
                            .onGeometryChange(for: Bool.self) { proxy in
                                guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                                return viewport.minY < proxy.size.height
                            } action: { showsOlder = $0 }
                    }
                    ForEach(keys[tailStart...]) { key in
                        TailRow(
                            key: key, keepsDrawing: { keepsDrawing(key.message) }, onRemeasure: rememberGrowth,
                            row: { row(key, destination: destination) })
                    }
                    // `ForEach`·이동 대상·읽던 자리가 모두 대기 id 그대로를 쓴다. 하나라도 다르면 화면 밖의 카드로 갈 수 없다.
                    ForEach(pending) { item in
                        PendingCard(item: item, members: members, model: model)
                            .background { measure(id: item.id, seq: nil, destination: destination) }
                            .id(item.id)
                    }
                    if light, DeviceActivityModel.shared.request?.topicID == topic.id {
                        DeviceApprovalView()
                    }
                    bottomState(state, isEmpty: rows.isEmpty)
                    // 통화 종료 줄과 개발실 창은 읽던 위치 후보(`measure(id:)`)에 넣지 않는다.
                    if let ended { VoiceEndedRow(record: ended, calling: model.voiceCall) }
                    if let devRoom { DevRoomRow(slot: devRoom, model: model) }
                    Color.clear.frame(height: 1)
                        .background { measure(id: nil, seq: nil, destination: destination) }
                        .background { ListFollowAnchor(follow: scrollReading.follow) }
                        .id("bottom")
                }
                // 패딩 전 스택의 높이 = 기준선(맨 아래 표식의 아래 끝). 거리 = 기준선 − 보이는 영역 아래 끝(하단 여백 제외).
                .onGeometryChange(for: ChatScrollReading.Sample?.self) { proxy in
                    guard let visible = proxy.bounds(of: .scrollView) else { return nil }
                    return ChatScrollReading.Sample(
                        top: visible.minY, distance: proxy.size.height - visible.maxY, height: visible.height, width: visible.width)
                } action: { sample in
                    guard let sample else { return }
                    if let width = scrollReading.width, width != sample.width, settledTopicID == topic.id,
                       destination == nil || (destination == .latest && pinnedToBottom) {
                        resizeList(proxy, sample: sample)
                    }
                    scrollChanged(sample)
                }
                .padding(.horizontal, BubbleMetrics.listHorizontalPadding)   // 행 내용 폭 = 목록 폭 − 좌우 20씩(BubbleMetrics)
                // 위 여백 = 탑승권과 목록 사이 간격(머리는 아래 여백 0). 목록 영역이 머리 바로 아래부터 시작한다.
                .padding(.top, BoardingPassMetrics.listSpacing).padding(.bottom, ListFollow.bottomPadding)
            }
            // 기본 고정점(`.defaultScrollAnchor(.bottom)`)은 쓰지 않는다: 빈 목록에 첫 페이지가 들어올 때 게으른 목록이 내용 높이를 짧게 잡아
            // 마지막 행들(실패 답과 '다시 시도')이 끝내 만들어지지 않는 일이 실제 앱에서 있었다(S16, `MessageScrollPolicy` 원인 2).
            .onPreferenceChange(ChatViewport.self) { value in
                let old = scrollReading.viewport
                scrollReading.viewport = value
                prefetch(from: old, to: value)
                rememberIfSettled()
                // 보이던 글이 사라진 소식은 높이가 바뀐 소식보다 늦게 올 수 있다.
                if value.isBlank { evaluateSoon() }
            }
            .task(id: destination) {
                if let destination { await settle(destination, proxy: proxy) }
            }
            .onChange(of: model.browserScrollRevision) { _, _ in
                guard let target = model.browserScrollTarget, topic.id == model.selectedTopicID else { return }
                pinnedToBottom = false
                proxy.scrollTo(rowID(of: target), anchor: .bottom)
            }
            .onChange(of: state.failure) { _, failure in
                guard failure != nil else { return }
                stopFollowing()
                // 최신 글을 받지 못해 맨 아래로 가지 못했다.
                if state.hasMoreBelow { pinnedToBottom = false }
            }
            // 나타내는 중인 답은 글을 받은 때가 아니라 화면에서 줄이 늘 때 따라간다. 그 아래에 새 글이 붙은 뒤에도 같다.
            // 다 나타나면 목록을 한 번 다시 그려 뒤이어 나오는 사진까지 따라가고, 그 뒤 사용자가 펼친 줄은 따라가지 않는다.
            // 상자와 목록이 서로 붙잡지 않게 사라질 때 뗀다.
            .onAppear {
                glideProbe?.push = entrance.push
                entranceProbe?.push = entrance.push
                reveal.onFinished = { followPass += 1 }
                entrance.onRowGrowth = { id in
                    guard reveal.isRevealing(id), model.presentation.pendingFocusTopicID != topic.id, !model.messages.hasMoreBelow else { return }
                    rememberGrowth()
                }
            }
            .onDisappear {
                scrollReading.endResize()
                entrance.onRowGrowth = nil
                reveal.onFinished = nil
            }
            // 버튼 때문에 목록이 다시 그려지지 않게, 새 답은 목록이 바뀐 뒤에 센다.
            .onChange(of: UnseenReplies.snapshot(of: state), initial: true) { _, snapshot in
                scrollReading.observeReplies(
                    snapshot, counting: MessageScrollPolicy.isSettled(topicID: topic.id, settledTopicID: settledTopicID)
                        && !pinnedToBottom && !latestRequested)
            }
            .overlay(alignment: .bottomTrailing) {
                if LatestMessageRules.isMounted(
                    settled: settledTopicID == topic.id, focusing: focus,
                    hasLoadedInitialPage: state.hasLoadedInitialPage, failed: state.failure != nil) {
                    LatestMessageSlot(
                        reading: scrollReading, hasMoreBelow: state.hasMoreBelow, phase: state.phase, following: latestRequested) {
                        if !reduceMotion, !hasRowsBelow, !state.hasMoreBelow { scrollReading.glide.arm(now: .now) }
                        ownTarget = nil
                        pinnedToBottom = true
                        latestRequested = true
                    }
                    .padding(.trailing, BubbleMetrics.listHorizontalPadding).padding(.bottom, 12)
                }
            }
            // 위로 이어 받아 목록 앞에 항목이 붙어도 보던 자리를 지킨다. 맨 아래를 보고 있거나 맨 아래로 가는 중이면 맨 아래를 지킨다.
            // 끼어든 내 글로 가는 중이면 아직 맨 아래에 고정돼 있어도 맨 아래로 끌어내리지 않는다.
            .onChange(of: state.items.first?.id) { old, _ in
                guard !focus,
                      MessageScrollPolicy.keepsPositionOnPrepend(topicID: topic.id, settledTopicID: settledTopicID, previousFirstID: old),
                      let old, state.items.contains(where: { $0.id == old }) else { return }
                if ownTarget == nil, pinnedToBottom || latestRequested, !state.hasMoreBelow {
                    followGrowth()
                } else if !latestRequested {
                    proxy.scrollTo(rowID(of: viewport.first?.id ?? old), anchor: .top)
                }
            }
            // 새 글·대기 카드·진행 중 답의 높이 변화는 맨 아래에 고정된 동안만 따라간다(올려 읽는 중 직원의 새 메시지엔 자리를 지킨다).
            // 새 행이 실제 높이를 얻은 뒤에도 맨 아래를 맞춰야 하므로 모두 최초 진입과 같은 보정(`latestRequested`)을 거친다.
            // 이미 맞추는 도중에 온 증가도 버리지 않고 기억해 그 맞추기가 마저 따라가게 한다.
            .onChange(of: growth, initial: true) { _, _ in
                guard !focus, !state.hasMoreBelow else { return }
                rememberGrowth()
            }
            .onChange(of: rows.last?.id) { _, _ in
                guard !focus, !latestRequested, !state.hasMoreBelow,
                      MessageScrollPolicy.scrollsToNewLastMessage(
                        topicID: topic.id, settledTopicID: settledTopicID, pinnedToBottom: pinnedToBottom, author: rows.last?.message.authorKind)
                else { return }
                followGrowth()
            }
            // 사용자 자신의 새 메시지는 위로 올려 읽는 중이어도 보여 준다. 쓰는 중인 답 앞에 끼어들었으면 마지막 줄이 아니므로 그 글을 따로 맞춘다.
            .onChange(of: OwnMessageScroll.position(rows)) { old, position in
                // 맞추던 글이 보내지 못해 빠졌으면 그만둔다.
                if let target = ownTarget, !rows.contains(where: { $0.id == target }) { ownTarget = nil }
                guard let id = position?.id, !focus, MessageScrollPolicy.isSettled(topicID: topic.id, settledTopicID: settledTopicID),
                      let index = rows.lastIndex(where: { $0.id == id }), rows[index].isLocal || !state.hasMoreBelow else { return }
                // 보내지 못한 글이 빠져 예전 글이 다시 마지막이 된 것이면 그대로 둔다.
                guard old == nil || rows.contains(where: { $0.id == old?.id }) else { return }
                let after = rows[(index + 1)...]
                if let old, old.id == id {
                    // 새 답의 시작이나 위쪽 페이지 추가는 건너뛴다. 이미 보인 답이 글 뒤로 옮겨진 경우만 다시 맞춘다.
                    guard pinnedToBottom || latestRequested,
                          after.contains(where: { old.writingBefore.contains($0.id) && !$0.message.text.isEmpty }) else { return }
                }
                // 위쪽 옛 글을 이어 받아 처음 나온 내 글은 새 글이 아니다.
                guard after.allSatisfy({ $0.message.state == .streaming || $0.message.authorKind == .user }) else { return }
                if after.isEmpty || state.hasMoreBelow {
                    ownTarget = nil
                    pinnedToBottom = true
                    followGrowth()
                } else {
                    // 맨 아래를 따라가던 중이면 그만둔다. 남겨 두면 위로 가는 이 이동을 사용자가 올린 것으로 보고 도중에 멈춘다.
                    stopFollowing()
                    ownTarget = id
                }
            }
            // 새 대기 카드(허락·질문)는 사용자 결정이 필요하므로 위로 올려 읽는 중이어도 맨 아래로 간다.
            .onChange(of: pending.count) { old, new in
                guard new > old, !focus, !state.hasMoreBelow,
                      MessageScrollPolicy.isSettled(topicID: topic.id, settledTopicID: settledTopicID) else { return }
                ownTarget = nil
                pinnedToBottom = true
                followGrowth()
            }
        }
    }

    /// 이 주제에서 끝난 마지막 통화. 다시 통화하는 동안에는 줄을 두지 않는다.
    private var endedCall: VoiceEndedRecord? {
        guard let ended = model.voiceCall.lastEnded, ended.topicID == topic.id, !model.voiceCall.phase.isInCall else { return nil }
        return ended
    }

    /// 나타내는 중인 답과, 펼친 브라우저 화면(다시 보여 달라면 펼쳐진다)이나 접힐 탑승권이 있는 답은 높이가 바뀔 수 있다.
    private func keepsDrawing(_ message: Message) -> Bool {
        reveal.isRevealing(message.id) || model.browserHistory.preview(for: message)?.collapsed == false
            || !model.ticketMessageIDs([message]).isEmpty
    }

    private func row(_ key: MessageRowKey, destination: MessageScrollPolicy.Destination?) -> some View {
        StableRow(key: key) {
            MessageRow(
                message: key.message, members: key.members, gate: key.gate, model: model, cardButtons: key.cardButtons,
                isCustomer: topic.isCustomer, isInstagram: topic.isCustomer && topic.origin?.source == CustomerSource.instagram,
                isSecret: topic.secret,
                entrance: entrance, reveal: reveal, rowID: key.id, isLocal: key.row.isLocal)
                .modifier(ReplyVisibility(model: model, message: key.message))
                .modifier(PushTargetVisibility(model: model, message: key.message))
                // 읽던 자리는 글 id로 기억한다(`rowID(of:)`가 줄로 바꾼다).
                .background { measure(id: key.message.id, seq: key.message.seq, destination: destination) }
        }
        .equatable()
        .id(key.id)
    }

    private func target(_ destination: MessageScrollPolicy.Destination?, id: String) -> ChatReadingPosition.Row? {
        if case .row(let row) = destination, row.id == id { row } else { nil }
    }

    /// 화면이 움직여 보이는 첫 글이나 맨 아래가 바뀌면 불러오기에 알린다(끝이 가까우면 다음 페이지를 미리 받는다).
    private func prefetch(from old: ChatViewport, to new: ChatViewport) {
        guard !latestRequested, MessageScrollPolicy.forwardsRowAppearance(topicID: topic.id, settledTopicID: settledTopicID) else { return }
        let items = model.messages.items
        // 보내는 중인 글은 아직 불러온 글이 아니라 알리지 않는다.
        for id in Self.appeared(from: old, to: new, last: model.messages.hasMoreBelow ? items.last?.id : nil)
        where items.contains(where: { $0.id == id }) {
            model.submit(.messageRowAppeared(id))
        }
    }

    /// 새로 보인 글의 id. `last`는 아래에 더 받을 글이 있을 때의 마지막 글이다. 아래 페이지를 받는 동안 위쪽 페이지가 빠지면
    /// 맨 아래가 계속 보일 수 있으므로, 그대로 보이더라도 첫 글이 바뀌면 다시 알린다.
    static func appeared(from old: ChatViewport, to new: ChatViewport, last: String?) -> [String] {
        let moved = new.first?.id != old.first?.id
        var ids: [String] = []
        // 대기 카드(순번 없음)는 불러온 글이 아니다.
        if moved, let first = new.first, first.seq != nil { ids.append(first.id) }
        if new.bottom, moved || !old.bottom, let last, last != ids.first { ids.append(last) }
        return ids
    }

    /// 맨 아래에 고정된 동안이면(또는 이미 맞추는 중이면) 이번 증가를 따라간다.
    /// 끼어든 내 글로 가는 중이면 기억만 한다. 그 맞추기가 끝날 때 맨 아래가 보이면 이어서 따라가고, 아니면 버린다.
    private func rememberGrowth() {
        guard MessageScrollPolicy.remembersGrowth(
            topicID: topic.id, settledTopicID: settledTopicID, pinnedToBottom: pinnedToBottom, latestRequested: latestRequested)
        else { return }
        if ownTarget == nil { followGrowth() } else { scrollReading.followPending = true }
    }

    /// 따라갈 증가가 남았음을 기억하고 최신으로 맞추기를 시작한다. 이미 맞추는 중이면 기억만 남아 그 맞추기가 이어서 처리한다.
    private func followGrowth() {
        scrollReading.followPending = true
        scrollReading.followAttempts = 0
        latestRequested = true
    }

    /// 남은 증가를 잊고 최신으로 맞추기를 그만둔다(`latestRequested`가 꺼지면 목적지가 사라져 맞추기 task가 취소된다).
    private func stopFollowing() {
        scrollReading.followPending = false
        latestRequested = false
    }

    private var gateCode: String {
        model.gateLabel(of: topic.projectID)
    }

    /// 보내는 중에 붙은 줄은 서버 글이 된 뒤에도 화면용 id를 쓴다. 읽던 자리처럼 글 id로 아는 곳을 줄로 바꾼다.
    private func rowID(of messageID: String) -> String {
        model.chatRows.first { $0.message.id == messageID }?.id ?? messageID
    }

    /// 새로 나타난 말풍선 중 0자부터 흐르게 할 답. 가져온 고객 글(전달 없이 완료로 온다)은 바로 보인다.
    /// 카드만 보이는 조용한 답은 글을 그리지 않아 나타내기가 끝나지 않으므로 뺀다.
    static func flowingReplies(_ bubbles: Set<String>, in items: [Message]) -> Set<String> {
        guard !bubbles.isEmpty else { return [] }
        return Set(items.filter {
            bubbles.contains($0.id) && $0.authorKind == .agent && ($0.state == .streaming || $0.deliveryID != nil)
                && !SilentReply.isMarkerOnly($0)
        }.map(\.id))
    }

    /// 새 답을 나타내기 시작하고, 나타내는 중인 마지막 답을 따라 밀게 한다. 같은 상태로 여러 번 불러도 결과가 같다.
    /// `last`는 화면의 마지막 줄이다(보내는 중인 내 글일 수 있다). 직원 답의 화면용 id는 글 id와 같다.
    private func trackReveal(_ state: ListState<Message>, last: ChatRow?, arrived bubbles: Set<String>, canPush: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        reveal.begin(Self.flowingReplies(bubbles, in: state.items), now: now)
        let reply = revealingReply(last?.message)
        if let reply { reveal.received(reply.id, length: reply.text.utf8.count, now: now) }
        entrance.follow(last: last?.id, revealing: reply != nil, canPush: canPush)
    }

    /// 마지막 글이 나타내는 중인 직원 답이면 그 답.
    private func revealingReply(_ last: Message?) -> Message? {
        last.flatMap { $0.authorKind == .agent && reveal.isRevealing($0.id) ? $0 : nil }
    }

    private func growthSignature(_ last: Message?) -> String {
        // 나타내는 중인 답의 글자 수는 아직 화면 높이가 아니므로 넣지 않는다(`onRowGrowth`가 대신 알린다).
        let text = MessageScrollPolicy.growthSignature(
            lastID: last?.id, textLength: revealingReply(last) == nil ? last?.text.count ?? 0 : 0, state: last.map { "\($0.state)" } ?? "", activityCount: last?.activities.count ?? 0)
        // 카드가 처리되거나 실패 까닭이 붙으면 높이가 바뀐다.
        let settings = (last?.settingChanges ?? []).map { "|set|\($0.state)" }.joined()
        let sms = (last?.smsCards ?? []).map { "|sms|\($0.state)" }.joined()
        let choices = (last?.choiceCards ?? []).map { "|choice|\($0.state)" }.joined()
        return text + settings + sms + choices
    }

    private func measure(id: String?, seq: Int?, destination: MessageScrollPolicy.Destination?) -> some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let visible = geometry.bounds(of: .scrollView)
            let fraction = MessageScrollPolicy.visibleFraction(height: height, viewport: visible)
            if let id, let fraction {
                Color.clear.preference(key: ChatViewport.self, value: ChatViewport(
                    first: .init(id: id, seq: seq, fraction: fraction),
                    firstHeight: height, firstOffset: visible?.minY ?? 0, width: visible?.width))
            } else if id == nil, fraction != nil {
                Color.clear.preference(key: ChatViewport.self, value: ChatViewport(bottom: true))
            }
            if case .row(let row) = destination, row.id == id, row.fraction > 0 {
                Color.clear.frame(height: 1).id("reading-offset").padding(.top, row.fraction * height)
            }
        }
    }

    /// 지난 글 자리가 보이는 높이를 잰다. 글이 그려졌는지와 상관없이 목록이 차지한 자리 전체를 본다.
    private func measureOlderRoom() -> some View {
        GeometryReader { geometry in
            let visible = geometry.bounds(of: .scrollView) ?? .zero
            Color.clear.preference(
                key: ChatViewport.self,
                value: ChatViewport(olderRoom: max(0, min(visible.maxY, geometry.size.height) - max(visible.minY, 0))))
        }
    }

    /// 정착 뒤 사용자가 움직인 자리만 기억한다(정착·대기 이동·최신 이동 중에는 기억하지 않는다).
    private func rememberIfSettled() {
        guard settledTopicID == topic.id, model.presentation.pendingFocusTopicID != topic.id, !latestRequested else { return }
        remember()
    }

    /// 맨 아래에 고정돼 있으면 읽던 위치를 지우고(다시 열면 최신), 아니면 보이는 첫 행을 기억한다.
    private func remember() {
        guard scrollReading.resizeTask == nil, viewport.width == nil || viewport.width == scrollReading.width,
              model.selectedTopicID == topic.id, !model.presentation.switching else { return }
        if pinnedToBottom && !model.messages.hasMoreBelow {
            model.readingPositions.remove(topicID: topic.id)
        } else if let first = viewport.first {
            model.readingPositions[topic.id] = first
        }
    }

    private func destination(
        _ state: ListState<Message>, rows: [ChatRow], pending: [Pending], focus: Bool
    ) -> MessageScrollPolicy.Destination? {
        if !focus, let ownTarget, let own = rows.first(where: { $0.id == ownTarget }) {
            return .row(.init(id: own.message.id, seq: nil, fraction: 0))
        }
        guard state.hasLoadedInitialPage, focus || latestRequested ||
                MessageScrollPolicy.shouldSettle(topicID: topic.id, settledTopicID: settledTopicID, hasLoadedInitialPage: state.hasLoadedInitialPage)
        else { return nil }
        let target = MessageScrollPolicy.destination(
            state: state, saved: model.readingPositions[topic.id], pendingIDs: pending.map(\.id),
            focusPending: focus, latest: latestRequested)
        if case .olderPage = target, state.failure != nil { return nil }
        return MessageScrollPolicy.canStart(target, phase: state.phase) ? target : nil
    }

    private func settle(_ destination: MessageScrollPolicy.Destination, proxy: ScrollViewProxy) async {
        guard model.selectedTopicID == topic.id, !Task.isCancelled else { return }
        // 카드로 가는 이동은 끼어든 내 글로 가던 이동을 대신한다. 남겨 두면 아래에서 내 글로 간 것으로 끝나 카드로 가라는 요청이 지워지지 않는다.
        if model.presentation.pendingFocusTopicID == topic.id { ownTarget = nil }
        switch destination {
        case .olderPage:
            await model.messagesLoader?.loadAbove()
            return
        case .reloadLatest:
            await model.messagesLoader?.reload()
            return
        case .row(let row):
            // 카드로 가는 이동은 목록을 위로도 올린다. 따라가던 중이면 그것을 사용자가 올린 것으로 보고 이 이동을 끝맺지 못하므로 먼저 그만둔다.
            if model.presentation.pendingFocusTopicID == topic.id { stopFollowing() }
            if !restsAtBottom(row) { proxy.scrollTo(rowID(of: row.id), anchor: .top) }
        case .latest:
            scrollToBottomUnlessThere(proxy)
        }
        // 게으른 목록이 실측한 행 높이로 한 번 더 맞춘다. 창이나 선택이 바뀌면 뷰의 task가 취소된다.
        var attempt = 0
        var continues = false
        let requested = latestRequested
        repeat {
            try? await Task.sleep(for: MessageScrollPolicy.settleCorrectionDelay)
            guard !Task.isCancelled, model.selectedTopicID == topic.id else { return }
            // 첫 정착이 끝나기 전에 이미 올렸다면 마지막 내리기를 예약하지 않는다.
            if destination == .latest, scrollReading.follow.leftOpeningBottom { break }
            // 그 사이 사용자가 떠났으면 여기서 그만둔다.
            evaluatePinned()
            // 그만둔 직후에는 task 취소가 아직 닿지 않았을 수 있다. 요청이 꺼졌으면 여기서 끝낸다.
            guard !requested || latestRequested else { return }
            if case .row(let row) = destination {
                attempt += 1
                // 막 만든 목록은 앱이 바쁘면 배치 전에 받은 이동을 흘려버린다. 그 글이 실제로 보일 때까지 다시 옮긴다.
                // 그 글이 그려지기 전에는 행 중간의 읽던 자리 표식(`reading-offset`)도 없어 아래 이동이 아무 일도 하지 않는다.
                if MessageScrollPolicy.shouldRetryRow(attempt: attempt, rowID: row.id, firstID: viewport.first?.id, bottomVisible: viewport.bottom) {
                    proxy.scrollTo(rowID(of: row.id), anchor: .top)
                    followPass += 1
                    continues = true
                    continue
                }
                if !restsAtBottom(row) { proxy.scrollTo(row.fraction > 0 ? "reading-offset" : rowID(of: row.id), anchor: .top) }
                break
            }
            scrollToBottomUnlessThere(proxy)
            attempt += 1
            scrollReading.followAttempts += 1
            // 하단 표식이 보여도 거리는 아직 어림일 수 있다. 따라갈 증가가 남았으면 실제로 맨 아래에 닿을 때까지 이어서 맞춘다.
            // 어림 높이는 목록이 다시 그려져야 실제 높이로 고쳐지므로, 이어 맞출 때마다 한 번 다시 그린다.
            continues = MessageScrollPolicy.continuesFollowing(
                followPending: scrollReading.followPending, attempt: scrollReading.followAttempts, distance: scrollReading.distance)
            if viewport.isBlank, tail.takeOlder() {
                // 맨 아래인데 지난 글 자리가 비었다. 게으른 목록 안의 글로 옮기면 높이를 다시 어림해 도로 비므로, 받아 둔 글을 모두 목록 밖에서 그린다.
                // 옮기면 높이가 바뀌므로 반드시 한 번 더 돌아 맨 아래로 내린다.
                continues = true
                // 이때 위쪽 좌표가 줄어도 사용자가 올린 것으로 보지 않게 한다.
                scrollReading.follow.ignoreNextMove()
                followPass += 1
            } else if continues {
                followPass += 1
            }
        } while continues || MessageScrollPolicy.shouldRetrySettle(attempt: attempt, bottomVisible: viewport.bottom)
        if settledTopicID != topic.id {
            if destination == .latest { scrollReading.follow.isAway = scrollReading.follow.leftOpeningBottom }
            scrollReading.follow.start()
        }
        settledTopicID = topic.id
        latestRequested = false
        if ownTarget != nil {
            ownTarget = nil
            // 답이 화면보다 짧아 맨 아래까지 보이면 계속 따라가고, 길면 내 글을 위쪽에 둔 채 멈춘다.
            let atBottom = (scrollReading.distance ?? 0) <= MessageScrollPolicy.bottomTolerance
            pinnedToBottom = atBottom
            if atBottom, scrollReading.followPending { followGrowth() } else { scrollReading.followPending = false }
            remember()
            return
        }
        scrollReading.followPending = MessageScrollPolicy.staysPending(
            followPending: scrollReading.followPending, distance: scrollReading.distance)
        if destination == .latest {
            // 보정이 끝나는 순간에도 실제로 올린 목록의 고정을 다시 켜지 않는다.
            pinnedToBottom = !scrollReading.follow.isAway
        }
        if model.presentation.pendingFocusTopicID == topic.id {
            model.presentation.pendingFocusTopicID = nil
        }
        // 끝내 닿지 못했으면 지금 보이는 글로 읽던 자리를 덮지 않는다. 뒤에 목록이 움직이면 그때 기억한다.
        if case .row(let row) = destination,
           !MessageScrollPolicy.reachedRow(rowID: row.id, firstID: viewport.first?.id, bottomVisible: viewport.bottom) { return }
        remember()
    }

    /// 맨 아래까지 내려와 그 행이 보이는 첫 행보다 아래에 있는가(더 올릴 수 없다). 이때 부른 `scrollTo`는 처리되지 않은 목표로 남아
    /// 사용자가 다음에 올린 스크롤을 되돌린다(`scrollToBottomUnlessThere`와 같은 까닭).
    private func restsAtBottom(_ row: ChatReadingPosition.Row) -> Bool {
        guard viewport.bottom, let first = viewport.first else { return false }
        // 화면에 그린 순서로 견준다(보내는 중인 내 글과 끼어든 글 포함). `measure`가 재는 것도 화면용 id가 아니라 글 id다.
        let order = SilentReply.visibleMessages(model.chatRows.map(\.message)).map(\.id) + model.pendingForSelectedTopic.map(\.id)
        guard let top = order.firstIndex(of: first.id), let target = order.firstIndex(of: row.id) else { return false }
        return top < target
    }

    /// 애니메이션 없이 맨 아래로 내리는 유일한 자리(정착 보정, 따라가기). 정착한 뒤에는 실제 스크롤 뷰를 바로 내린다. 사용자가 떠났으면
    /// 그쪽이 내리지 않는다. 처음 여는 정착은 `scrollTo`로 한다. 이미 맨 아래에서 부른 `scrollTo`는 처리되지 않은 목표로 남아
    /// 다음 갱신(사용자 스크롤 포함) 때 목록을 맨 아래로 되돌리므로, 다음 런루프에서 실제 거리를 읽어 이미 맨 아래면 부르지 않는다.
    /// 바로 읽지 않는 이유: 높이가 바뀐 직후에는 배치 전 옛 거리가 읽혀 따라가기를 놓친다.
    /// 하단 표식이 아직 그려지지 않았으면(게으른 목록이 내용 높이를 짧게 잡은 경우) 거리와 상관없이 내린다.
    private func scrollToBottomUnlessThere(_ proxy: ScrollViewProxy) {
        let reading = scrollReading
        DispatchQueue.main.async {
            guard settledTopicID != topic.id else { return reading.follow.scrollToBottom() }
            // 예약과 실행 사이의 직접 이동도 첫 정착이 덮어쓰지 않는다.
            guard !reading.follow.leftOpeningBottom else { return }
            reading.follow.observeOpeningBottom()
            // 배치 전 거리로 이미 끝에 닿은 목록에 목표를 남기면 다음 수동 스크롤이 되돌아간다.
            guard !reading.follow.atBottom || !viewport.bottom else { return }
            guard MessageScrollPolicy.needsScrollToBottom(
                bottomVisible: viewport.bottom, followPending: reading.followPending, distance: reading.distance) else { return }
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    /// 폭을 끄는 동안 첫 배치 직전의 행을 유지한다. 새 폭에서 같은 좌표를 차지한 행은 저장하지 않는다.
    private func resizeList(_ proxy: ScrollViewProxy, sample: ChatScrollReading.Sample) {
        let reading = scrollReading
        if reading.resizeTask == nil {
            if !pinnedToBottom {
                guard let row = model.readingPositions[topic.id] else { return }
                reading.resizeRow = row
            }
            reading.follow.onManualScroll = { [weak reading] in reading?.endResize() }
        }
        reading.resizeTask?.cancel()
        // 문서가 줄어 끝에 걸린 첫 배치에서 바로 행을 찾는다. 다음 실행 순서까지 기다리면 끝이 먼저 보인다.
        if reading.resizeRow == nil { reading.follow.placed() } else { reading.follow.locating() }
        let clipped = sample.distance <= MessageScrollPolicy.bottomTolerance
        if let row = reading.resizeRow, clipped, !restsAtBottom(row) {
            proxy.scrollTo(rowID(of: row.id), anchor: .top)
        }
        reading.resizeTask = Task { @MainActor in
            // 게으른 행을 먼저 화면에 올린 뒤 실측 높이로 맞춘다. TailRow가 폭 변경 뒤 300ms에 다시 재는 경우도 포함한다.
            for pass in 0...6 {
                if pass > 0 { try? await Task.sleep(for: MessageScrollPolicy.settleCorrectionDelay) }
                guard !Task.isCancelled else { return }
                guard model.selectedTopicID == topic.id, ownTarget == nil, model.presentation.pendingFocusTopicID != topic.id,
                      !model.presentation.switching else { reading.endResize(); return }
                if let row = reading.resizeRow {
                    guard !latestRequested else { reading.endResize(); return }
                    // 첫 이동이 처리되기 전의 좌표로 보정하면 뒤늦게 도착한 행 머리 이동이 보정을 덮는다.
                    if clipped && pass == 0 { continue }
                    if viewport.first?.id == row.id, viewport.width == reading.width {
                        reading.follow.keepReading(offset: row.fraction * viewport.firstHeight - viewport.firstOffset)
                    } else if viewport.bottom, restsAtBottom(row) {
                        reading.follow.keepReading(offset: 0)
                    } else if pass <= 2 {
                        reading.follow.locating()
                        proxy.scrollTo(rowID(of: row.id), anchor: .top)
                    }
                } else {
                    reading.follow.isAway = false
                    reading.follow.scrollToBottom()
                    reading.follow.placed()
                }
            }
            guard !Task.isCancelled else { return }
            reading.follow.isAway = reading.resizeRow != nil
            reading.endResize()
            evaluateSoon()
            rememberIfSettled()
        }
    }

    /// 목록이 스크롤되거나 내용 높이가 바뀌었다: 거리를 기억하고, 다음 런루프에서 맨 아래 고정을 다시 정한다.
    private func scrollChanged(_ sample: ChatScrollReading.Sample) {
        let reading = scrollReading
        let push = entrance.push
        let pushes = push.step.count
        let travelled = push.travelled
        entrance.scrolled(top: sample.top, following: reading.followPending)
        if let distance = reading.glide.take(
            from: reading.top, to: sample.top, alreadyPushed: push.step.count != pushes, followed: push.travelled - travelled, now: .now) {
            push.start(distance)
            glideProbe?.record(distance)
        }
        reading.top = sample.top
        reading.distance = sample.distance
        if settledTopicID != topic.id, sample.distance <= MessageScrollPolicy.bottomTolerance {
            reading.follow.observeOpeningBottom()
        }
        if OwnMessageScroll.followsHeightChange(previous: reading.height, current: sample.height, pinnedToBottom: pinnedToBottom) {
            reading.sizeChanged = true
            reading.height = sample.height
        } else if reading.height == nil || !pinnedToBottom {
            // 고정된 동안의 작은 변화는 기준을 그대로 두어 쌓이면 알아채게 한다.
            reading.height = sample.height
        }
        // 폭이 바뀌면 글이 다시 접혀 내용 높이가 바뀐다.
        if pinnedToBottom, let width = reading.width, width != sample.width { reading.sizeChanged = true }
        reading.width = sample.width
        evaluateSoon()
    }

    private func evaluateSoon() {
        let reading = scrollReading
        guard !reading.evaluationPending else { return }
        reading.evaluationPending = true
        DispatchQueue.main.async { evaluatePinned() }
    }

    /// 한 런루프 동안 들어온 읽기를 모아 마지막 값으로 고정을 정한다. 떠났으면 따라가기를 그만둔다.
    /// 고정이 바뀌면 읽던 위치도 다시 정한다(맨 아래로 돌아오면 지우고, 올리면 기억한다).
    private func evaluatePinned() {
        let reading = scrollReading
        reading.evaluationPending = false
        guard reading.resizeTask == nil, let distance = reading.distance else { return }
        // 정착 전에는 직전 값을 믿지 않는다: 빈 목록에서 참이 된 고정이, 글이 들어와도 위쪽 좌표가 그대로라 남는다(지난 글을 못 불러와 맨 위에 멈춘 때).
        let settled = MessageScrollPolicy.isSettled(topicID: topic.id, settledTopicID: settledTopicID)
        let pinned = settled ? !reading.follow.isAway
            : MessageScrollPolicy.pinnedToBottom(previous: pinnedToBottom, viewportMoved: true, distance: distance)
        // 맨 아래를 보던 중 입력칸·전달 줄·창 크기가 목록의 보이는 크기를 바꿨다: 고정을 풀지 않고 다시 맨 아래로 맞춘다.
        if reading.sizeChanged {
            reading.sizeChanged = false
            if settled, pinned, model.presentation.pendingFocusTopicID != topic.id, ownTarget == nil, !model.messages.hasMoreBelow,
               distance > MessageScrollPolicy.alreadyAtBottomEpsilon {
                followGrowth()
                return
            }
        }
        // 끼어든 내 글로 올라가는 이동은 사용자가 올린 것이 아니다.
        if settled, ownTarget == nil, reading.followPending || latestRequested {
            if !pinned {
                stopFollowing()
            } else if !latestRequested {
                // 맞추기가 끝난 뒤다. 맨 아래에 닿았으면 잊고, 늦은 배치로 높이가 더 늘었으면 다시 맞춘다.
                reading.followPending = MessageScrollPolicy.staysPending(followPending: reading.followPending, distance: distance)
                if reading.followPending { latestRequested = true }
            }
        }
        // 빈 자리만 남았거나, 맨 아래로 돌아오는 사이에 더 자랐다.
        let grewOnReturn = pinned && !pinnedToBottom && distance > MessageScrollPolicy.bottomTolerance
        if settled, model.presentation.pendingFocusTopicID != topic.id, !latestRequested, !model.messages.hasMoreBelow,
           grewOnReturn || MessageScrollPolicy.lostBottom(pinnedToBottom: pinned, isBlank: viewport.isBlank) {
            followGrowth()
        }
        guard pinned != pinnedToBottom else { return }
        pinnedToBottom = pinned
        rememberIfSettled()
    }

    /// 위쪽(과거) 불러오기 상태: 실패하면 이미 보인 메시지를 두고 그 자리에 재시도.
    @ViewBuilder private func topFooter(_ state: ListState<Message>) -> some View {
        if let failure = state.failure, failure.direction != .below {
            RetryRow(message: "대화를 불러오지 못했어요 · \(failure.error.description)") { model.submit(.retryMessages) }
        } else if state.phase == .loadingAbove || state.phase == .loadingInitial {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func bottomState(_ state: ListState<Message>, isEmpty: Bool) -> some View {
        if isEmpty && state.hasLoadedInitialPage && state.failure == nil {
            Text("아직 대화가 없어요. 아래에서 첫 메시지를 보내 보세요.")
                .font(.system(size: 12)).foregroundStyle(palette.cardSubtle).frame(maxWidth: .infinity).padding(.top, 24)
        }
    }
}

/// '맨 아래로 가기' 버튼의 자리. 맨 아래 고정과 새 답 수를 관찰하는 유일한 뷰다(메시지 목록은 이 값이 바뀌어도 다시 그리지 않는다).
private struct LatestMessageSlot: View {
    @ObservedObject var reading: ChatScrollReading
    let hasMoreBelow: Bool
    let phase: PageLoadPhase
    /// 맨 아래로 가는 중이다. 그동안 고정이 잠깐 풀려도 버튼이 깜빡이지 않게 숨긴다.
    let following: Bool
    let action: () -> Void

    var body: some View {
        LatestMessageButton(
            newReplies: reading.newReplies,
            visible: LatestMessageRules.isVisible(
                pinnedToBottom: reading.pinnedToBottom, hasMoreBelow: hasMoreBelow, following: following),
            enabled: LatestMessageRules.isEnabled(phase: phase, hasMoreBelow: hasMoreBelow, following: following),
            action: action)
    }
}

/// 메시지 목록의 마지막 보이는 영역 읽기와 맨 아래 고정. 목록은 관찰하지 않는 참조 상자라 값을 바꿔도 목록을 다시 그리지 않는다.
/// 고정(`pinnedToBottom`)과 새 답 수(`newReplies`)만 발행하며, 그것을 관찰하는 뷰는 `LatestMessageSlot`뿐이다.
@MainActor private final class ChatScrollReading: ObservableObject {
    struct Sample: Equatable {
        /// 보이는 영역 위쪽(목록 내용 좌표).
        var top: CGFloat
        /// 기준선 − 보이는 영역 아래 끝.
        var distance: CGFloat
        /// 보이는 영역의 높이와 폭.
        var height: CGFloat
        var width: CGFloat
    }

    @Published var pinnedToBottom = false
    /// 사용자가 맨 아래를 떠났는지 알고, 정착한 뒤 맨 아래로 내린다.
    let follow = ListFollow()
    /// 보이는 첫 행(읽던 위치)과 하단 표식.
    var viewport = ChatViewport()
    var resizeTask: Task<Void, Never>?
    var resizeRow: ChatReadingPosition.Row?

    func endResize() {
        resizeTask?.cancel()
        resizeTask = nil
        resizeRow = nil
        follow.onManualScroll = nil
    }
    var top: CGFloat?
    var distance: CGFloat?
    var height: CGFloat?
    var width: CGFloat?
    /// 맨 아래에 고정된 동안 보이는 높이나 폭이 바뀌었다.
    var sizeChanged = false
    var evaluationPending = false
    /// 따라가야 할 증가가 남았다. 실제로 맨 아래에 닿거나 사용자가 위로 올리면 지운다.
    var followPending = false
    /// 마지막 증가 뒤 최신으로 맞추며 보정한 횟수(이어 맞추기의 한도).
    var followAttempts = 0
    /// 버튼을 눌러 맨 아래로 갈 때의 밀어 올리기.
    var glide = LatestGlide()
    /// 올려 읽는 동안 온 새 답 수.
    @Published private(set) var newReplies = 0
    private var replies = UnseenReplies()

    func observeReplies(_ snapshot: UnseenReplies.Snapshot, counting: Bool) {
        replies.observe(snapshot, counting: counting)
        publishReplies()
    }

    func clearReplies() {
        replies.clear()
        publishReplies()
    }

    private func publishReplies() {
        if newReplies != replies.count { newReplies = replies.count }
    }
}

struct MessageRow: View {
    @Local private var rating = AnswerRatingModel()
    @Local private var copyFeedback = MessageCopyFeedback()
    @Environment(\.isLightTerminal) private var light
    let message: Message
    let members: [Member]
    let gate: String
    let model: TerminalModel
    /// 이 메시지가 마지막 카드일 때 카드 아래 보일 `next` 버튼 글자(아니면 빈 배열).
    var cardButtons: [String] = []
    var isCustomer = false
    var isInstagram = false
    /// 시크릿 대화의 답은 평가를 받지 않는다.
    var isSecret = false
    /// 목록이 가진 등장 움직임 상자. 목록 밖에서 그리면 `nil`이고 움직이지 않는다.
    var entrance: BubbleEntranceTracker?
    /// 목록이 가진 나타내기 상자. `nil`이면 글을 바로 모두 보인다.
    var reveal: AnswerRevealTracker?
    /// 나타내기가 끝난 뒤 이 행을 한 번 다시 그리는 데만 쓴다(검색 사진).
    @Local private var revealFinished = false
    /// 목록의 화면용 id. 보내는 중인 글이 서버 글로 바뀌어도 그대로라 움직임을 되풀이하지 않는다. 없으면 글 id.
    var rowID: String?
    /// 서버 목록에 아직 없는 내 글.
    var isLocal = false
    @Environment(\.palette) private var palette
    @Environment(\.bubbleWidthProbe) private var probe

    var body: some View {
        // 움직임은 이 안쪽에만 건다. 목록이 이 행에 붙이는 측정 배경과 `onGeometryChange`는 변환 밖에 남는다.
        Group {
            switch message.authorKind {
            case .user: userRow
            case .agent: agentRow
            }
        }
        .pushedByNewBubble(id: rowID ?? message.id, tracker: entrance)
    }

    private var userRow: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let route = RouteRibbon.route(for: message) { RouteRibbon(route: route, model: model).padding(.bottom, 4) }
            // 검은 말풍선(라이트 테마)은 바탕이 어두우니 서식 색도 다크 계열로 맞춘다.
            VStack(alignment: .leading, spacing: 6) {
                MessageBodyText(
                    source: message.text, isStreaming: false, scheme: palette.isDark ? nil : .dark, members: members, model: model)
                if let attachments = message.attachments, !attachments.isEmpty {
                    MessageAttachmentsView(attachments: attachments, topicID: message.topicID, photos: model.attachmentPhotos)
                }
            }
                .foregroundStyle(palette.userBubbleInk)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(
                    UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14)
                        .fill(palette.userBubble))
                .contextMenu {
                    if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("복사") { model.submit(.copyMessage(messageID: message.id)) }
                    }
                }
                .bubbleWidth(.bubble, trailing: true, probe: probe)
            let receipt = ReadReceiptLine(
                messageID: message.id, delivered: RecipientResolver.receiptText(recipients: message.recipients, members: members),
                model: model)
                // 아직 보내는 중이면 '전달됨'이 아니다. 자리는 비워 둬 행 높이를 지킨다.
                .opacity(isLocal ? 0 : 1).accessibilityHidden(isLocal)
            // 음성이 아닌 글의 행은 통화 기능이 없을 때와 같은 모양으로 둔다. 행 높이가 달라지면 읽던 자리가 어긋난다.
            if message.voice != nil {
                HStack(spacing: 6) {
                    VoiceMessageMark(deep: false)
                    receipt
                }
            } else {
                receipt
            }
        }
        .bubbleEntrance(id: rowID ?? message.id, mine: true, tracker: entrance)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var agentRow: some View {
        let profile = message.authorProfile ?? ""
        let name = members.first { $0.profile == profile }?.displayNameOrProfile ?? profile
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                                AgentMessageHeader(profile: profile, name: name, time: TerminalFormat.clock(iso: message.createdAt))
                    .lineLimit(1)
                if message.voice?.route == .deep { VoiceMessageMark(deep: true).fixedSize() }
                if let schedule = message.schedule {
                    ScheduleMessageMark(schedule: schedule) { model.openSchedule(of: schedule) }
                }
                if AnswerRatingModel.canRate(message) {
                    if !isSecret {
                        AnswerRatingView(message: message, model: model, rating: rating)
                            .fixedSize()
                    }
                }
                if AgentRowRules.showsCopyButton(for: message) {
                    if !SilentReply.isMarkerOnly(message) {
                        MessageCopyButton(message: message, model: model, feedback: copyFeedback)
                            .fixedSize()
                    }
                }
            }
            if rating.failed && AnswerRatingModel.canRate(message) {
                Text("평가를 저장하지 못했어요.").font(.system(size: 11)).foregroundStyle(TerminalPalette.error)
            }

            if let layout = CustomerCardRules.layout(for: message) {
                // 고객 카드: 말풍선 대신 카드 모양(그릴 수 없는 모양이면 아래 글 말풍선으로 대신한다).
                CustomerCardBubble(
                    message: message, layout: layout, model: model, buttons: cardButtons,
                    replyPreviewText: message.card.flatMap {
                        CustomerCardRules.instagramReplyText(card: $0, isInstagram: isInstagram)
                    })
                    .contextMenu {
                        if AgentRowRules.showsCopyButton(for: message) {
                            Button("복사") { model.submit(.copyMessage(messageID: message.id)) }
                        }
                    }
                    .bubbleWidth(.card)
            } else if AgentRowRules.showsTextBubble(for: message) {
                // 답 글이 오기 전(진행 중·빈 글)에는 빈 말풍선을 그리지 않는다(진행 상태는 작업 줄이 보여 준다).
                // 카드만 붙은 조용한 답은 `[SILENT]` 글자를 보이지 않는다.
                if !SilentReply.isMarkerOnly(message) { textBubble }
                // 검색 사진은 완료 당시 헤드가 남긴 첨부다. 이후 헤드가 바뀌어도 그 답에 그대로 표시한다.
                // 글이 다 나타난 뒤에 보인다.
                if message.state == .completed, message.card == nil, revealFinished || reveal?.isRevealing(message.id) != true,
                   let attachments = message.attachments, attachments.count == 1,
                   let photo = attachments.first, photo.kind == .image, photo.mime == "image/jpeg" {
                    MessageAttachmentsView(
                        attachments: attachments, topicID: message.topicID, photos: model.attachmentPhotos,
                        isSearchResult: true)
                        .bubbleWidth(.bubble)
                }
            }

            // 헤드의 답이면 위임 줄(V7.7 `delegations`): 답 아래 위임마다 한 줄, 누르면 그 주제로 간다.
            if let links = message.delegations, !links.isEmpty {
                // 라이트는 위임 링크만 표시한다. 빈 값은 현재 주제로 대체하지 않고 사진 읽기를 막는다.
                DelegationLinksView(links: links, model: model, topicID: light ? "" : message.topicID, headTopicID: message.topicID)
                    .bubbleWidth(.bubble)
            }

            // 헤드가 바꾼 설정(계약 5절 `setting_changes`): 줄마다 이전 값과 새 값, 답을 기다리는 줄은 확인 카드.
            if let changes = message.settingChanges, !changes.isEmpty {
                SettingChangesView(message: message, changes: changes, name: name, model: model)
            }

            // 헤드가 보낼 문자(계약 5절 `sms_cards`): 사용자가 '보내기'를 눌러야 나간다.
            ForEach(message.smsCards ?? []) { card in
                SmsCardView(card: card, message: message, name: name, model: model).bubbleWidth(.card)
            }

            if message.state == .completed {
                ForEach(message.choiceCards ?? []) { card in
                    ChoiceCardView(card: card, message: message, name: name, model: model).bubbleWidth(.card)
                }
            }

            // H4 종료 연출까지 같은 메시지 뷰를 유지한 뒤 H5 사용 목록으로 접는다.
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 0) {
                    if !light, !isSecret, message.state == .streaming, !model.isFinanceSelected,
                       model.selectedProject?.customerChannel == nil, model.messages.failure == nil,
                       let topic = model.selectedTopic, !topic.secret, !topic.archived, topic.origin == nil,
                       message.topicID == topic.id, let head = model.head, head.isAssigned,
                       message.authorProfile == head.profile, let deliveryID = message.deliveryID,
                       model.phase.isConnected, model.eventStream == .live, let client = model.pluginClient {
                        MacPreviewRow(terminal: model, client: client,
                                      target: .init(connection: client.connectionID, topic: topic.id, delivery: deliveryID),
                                      activity: MacPreviewMonitor.activeTool(in: message.activities))
                            .id(deliveryID)
                    }
                    if !light, message.topicID == model.selectedTopicID,
                       model.secureInputs.topicID != message.topicID || model.secureInputs.items.isEmpty,
                       let deliveryID = message.deliveryID, let client = model.pluginClient,
                       let preview = model.browserHistory.preview(for: message) {
                        BrowserPreviewView(client: client, topicID: message.topicID, deliveryID: deliveryID,
                                           preview: preview, history: model.browserHistory,
                                           displayName: { StaffNames.displayName(of: $0, model: model) })
                            .id(ObjectIdentifier(preview))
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

    private var revealContext: AnswerRevealContext? {
        guard let reveal else { return nil }
        let phase: AnswerRevealPhase = switch message.state {
        case .streaming: .streaming
        case .completed: .completed
        case .failed, .cancelled: .stopped
        }
        return AnswerRevealContext(id: message.id, phase: phase, tracker: reveal, sourceLength: message.text.utf8.count) {
            revealFinished = true
            reveal.onFinished?()
        }
    }

    private var textBubble: some View {
        let texts = isCustomer
            ? [CustomerCardRules.fallbackText(for: message)] : model.replyBubbles.texts(for: message)
        return AnswerBubbles(texts: texts, isStreaming: message.state == .streaming, artifacts: message.artifacts ?? [], reveal: revealContext) {
            visible, index, last in
            bubble(visible, source: texts[index], index: index, last: last)
        }
        .bubbleEntrance(id: rowID ?? message.id, mine: false, tracker: entrance)
    }

    private func bubble(_ visible: [AnswerRevealParts.Visible]?, source: String, index: Int, last: Bool) -> some View {
        let stateLine = last ? AgentRowRules.stateLine(for: message) : nil
        return VStack(alignment: .leading, spacing: 4) {
            // 직원 답(·카드를 그릴 수 없을 때의 markdown)은 서식으로 그린다. 글자 선택은 `FormattedMessageText`가 켠다.
            // 스트리밍 표시(▍)는 글에 붙이면 열린 서식·표를 깨므로 두지 않는다(진행 상태는 작업 줄 H4가 보여 준다).
            MessageBodyText(
                source: source, isStreaming: message.state == .streaming,
                scheme: nil, members: model.crew, model: model, artifacts: message.artifacts ?? [], visible: visible,
                reveal: visible == nil ? revealContext : nil)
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
            if index == 0 && message.cleared {
                ClearedStamp(gate: gate, dateText: TerminalFormat.stampDate(iso: message.completedAt ?? message.createdAt))
                    .offset(x: 26, y: -34)
            }
        }
        .contextMenu {
            let useBubble = !isCustomer && message.card == nil
            if !(useBubble ? source : message.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("복사") { model.submit(.copyMessage(messageID: message.id, bubbleIndex: useBubble ? index : nil)) }
            }
            // 직원 글을 인용해 개발실 새 작업 초안으로 넘긴다(아이디어 10). 실제 발주는 개발실에서 사용자가 보낸다.
            if !isSecret, let epoch = model.clients?.health.dbEpoch {
                Button("개발팀장에게 맡기기") {
                    let profile = message.authorProfile ?? ""
                    let name = members.first { $0.profile == profile }?.displayNameOrProfile ?? profile
                    model.handOffToStudio(message, from: name, dbEpoch: epoch)
                }
            }
        }
        .bubbleWidth(.bubble, probe: probe)
    }

    /// 설정 창 '메시지 버튼 표시'(S16)를 입힌, 이 메시지 아래 보일 버튼(다시 시도만. 복사 버튼은 10단계에서 없앴다).
    private var visibleButtons: [ChatMessageButton] {
        MessageButtonRules.visible(for: message, preferences: model.chatPreferences)
    }

    /// 메시지 아래 버튼 줄: 실패한 답 아래 '다시 시도'(H7), 중지된 답 아래 '되돌리기 요청'(H8).
    /// 고르기 답에는 결과를 확인하기 전에 새 지시를 보내는 단추를 두지 않는다.
    @ViewBuilder private var recoveryButtons: some View {
        let shown = visibleButtons
        HStack(spacing: 6) {
            if shown.contains(.retry), let deliveryID = message.deliveryID {
                let done = model.retriedDeliveries.contains(deliveryID)
                recoveryButton(done ? "다시 시도 요청함" : "다시 시도", icon: "arrow.clockwise", disabled: done, id: "message.retry") {
                    model.submit(.retryDelivery(deliveryID: deliveryID))
                }
            }
            if message.state == .cancelled && !message.choiceReply {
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

/// 내 말풍선 아래 줄: "○○에게 전달됨"과 '읽음'. 장부는 이 줄만 관찰해, 전달이 바뀌어도 말풍선을 다시 그리지 않는다.
/// 아직 읽지 않은 글도 '읽음' 자리를 비워 둔다: 나중에 나타나도 행 높이가 그대로라 스크롤 위치가 흔들리지 않는다.
struct ReadReceiptLine: View {
    let messageID: String
    let delivered: String?
    let model: TerminalModel
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion

    var body: some View {
        let read = ReadReceipt.isRead(model.readReceipts.isRead(messageID: messageID))
        HStack(alignment: .lastTextBaseline, spacing: 0) {
            if let delivered { Text(delivered) }
            Text(ReadReceipt.suffix(delivered: delivered))
                .fixedSize()
                .modifier(ReadFade(read: read, reduceMotion: reduceMotion))
                .accessibilityLabel(ReadReceipt.label)
                .accessibilityIdentifier("chat.message.read")
                .accessibilityHidden(!read)
        }
        .font(.system(size: 11)).foregroundStyle(palette.cardSubtle)
    }
}

/// 읽음의 투명도. 화면에 있는 동안 읽음으로 바뀔 때만 서서히 나타난다(처음부터 읽음이면 그대로 보인다).
private struct ReadFade: ViewModifier {
    let read: Bool
    let reduceMotion: Bool
    /// 처음 값은 만들 때 정한다(행이 나타날 때마다 상태를 바꿔 다시 그리지 않게).
    @Local private var shown: (read: Bool, fades: Bool)

    init(read: Bool, reduceMotion: Bool) {
        self.read = read
        self.reduceMotion = reduceMotion
        _shown = Local(wrappedValue: (read, ReadReceipt.fadesIn(previous: nil, current: read, reduceMotion: reduceMotion)))
    }

    func body(content: Content) -> some View {
        let shown = shown
        content
            .animation(shown.fades ? .easeOut(duration: ReadReceipt.fadeDuration) : nil) { $0.opacity(shown.read ? 1 : 0) }
            .onChange(of: read) { old, new in
                self.shown = (new, ReadReceipt.fadesIn(previous: old, current: new, reduceMotion: reduceMotion))
            }
    }
}

/// 음성으로 보낸 글의 '음성', 고급 모델로 받은 답의 '고급' 표시.
private struct VoiceMessageMark: View {
    let deep: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        Label(deep ? "고급" : "음성", systemImage: deep ? "sparkles" : "waveform")
            .font(.system(size: 11, weight: deep ? .semibold : .regular))
            .foregroundStyle(deep ? palette.cardInk : palette.cardSubtle)
            .accessibilityLabel(deep ? "고급 모델 답" : "음성으로 보냄")
            .accessibilityIdentifier(deep ? "message.voice.deep" : "message.voice")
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
    @Environment(\.isLightTerminal) private var light
    @Local private var busy = false
    private var answers: [String: [String]] {
        get { model.answers(for: item) }
        nonmutating set { model.updateAnswers(newValue, for: item) }
    }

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
        if let notice = approval.restrictedVaultNotice {
            Text(notice).font(.system(size: 13, weight: .bold))
        } else {
            Text(approval.description.isEmpty ? "명령을 실행해도 될까요?" : approval.description).font(.system(size: 13, weight: .bold))
            Text(approval.command)
                .font(.mono(12)).textSelection(.enabled)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.isDark ? Color(hex: 0x1B1D22) : Color(hex: 0xF2F2F3), in: RoundedRectangle(cornerRadius: 6))
        }
        let options = Self.options(for: approval)
        choiceButtons(stacks: options.contains { $0.scope == .agent }) {
            ForEach(options, id: \.self) { option in
                if option.scope == .agent, let grant = approval.agentGrant {
                    let help = Self.agentGrantHelp(grant, name: name)
                    approvalButton(option).help(help).accessibilityHint(help)
                } else {
                    approvalButton(option)
                }
            }
        }
    }

    private func approvalButton(_ option: Option) -> some View {
        let choice = option.choice
        return Button { submit(.respondApproval(item, choice, scope: option.scope)) } label: {
            Text(Self.title(choice, scope: option.scope, item: item, selectedTopicID: model.selectedTopicID))
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).frame(minHeight: 28)
                .foregroundStyle(choice == .allowOnce ? TerminalPalette.amberInk : (choice == .deny ? TerminalPalette.error : palette.cardInk))
                .background(choice == .allowOnce ? Color(hex: 0xF2A900) : palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(choice == .allowOnce ? .clear : palette.cardInk.opacity(0.14), lineWidth: 1))
        }
        .buttonStyle(.hejo)
        .disabled(busy)
    }

    /// 허락 카드의 버튼 하나.
    struct Option: Hashable {
        var choice: ApprovalChoice
        var scope: ApprovalScope?
    }

    /// 허락 카드의 버튼들. '이 직원은 항상'은 직원 단위로 허용할 수 있는 요청(`agentGrant`)에만 '항상' 바로 뒤에 붙는다.
    static func options(for approval: ApprovalPending) -> [Option] {
        approval.availableChoices.flatMap { choice -> [Option] in
            choice == .allowAlwaysTopic && approval.agentGrant != nil
                ? [Option(choice: choice), Option(choice: choice, scope: .agent)] : [Option(choice: choice)]
        }
    }

    /// '이 직원은 항상'이 무엇을 허용하고 어디서 취소하는지.
    static func agentGrantHelp(_ grant: AgentGrantOffer, name: String) -> String {
        "\(name) 직원이 \(grant.server)의 \(grant.tool) 도구를 쓸 때 다른 대화에서도 묻지 않아요. 설정 › 직원의 '작업 승인'에서 취소할 수 있어요."
    }

    static func title(_ choice: ApprovalChoice, scope: ApprovalScope? = nil, item: Pending, selectedTopicID: String?) -> String {
        if scope == .agent { return "이 직원은 항상" }
        switch choice {
        case .allowOnce: return "한 번 허락"
        case .allowAlwaysTopic:
            return showsOrigin(item, selectedTopicID: selectedTopicID) ? "\(item.flightCode)에서 항상" : "이 주제에서 항상"
        case .deny: return "거절"
        }
    }

    /// `stacks`면 전체 창에서도 한 줄에 다 들어가지 않을 때 세로로 쌓는다(간단 창은 늘 그렇다).
    @ViewBuilder private func choiceButtons(stacks: Bool = false, @ViewBuilder content: () -> some View) -> some View {
        if light || stacks {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6, content: content).fixedSize()
                VStack(alignment: .leading, spacing: 6, content: content)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(spacing: 6, content: content)
        }
    }

    @ViewBuilder private func questionBody(_ question: QuestionPending, name: String) -> some View {
        label("PAGING · \(name)의 질문")
        ForEach(question.questions, id: \.qid) { entry in
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.question).font(.system(size: 13, weight: .semibold))
                if let choices = entry.choices, !choices.isEmpty {
                    choiceButtons {
                        ForEach(choices, id: \.self) { choice in
                            let selected = QuestionAnswers.isSelected(current: answers[entry.qid], choice: choice)
                            Button { toggle(entry, choice) } label: {
                                Text(choice).font(.system(size: 12))
                                    .padding(.horizontal, 10).frame(minHeight: 26)
                                    .foregroundStyle(selected ? TerminalPalette.amberInk : palette.cardInk)
                                    .background(selected ? Color(hex: 0xF2A900) : palette.cardBackground, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.cardInk.opacity(0.14), lineWidth: 1))
                            }
                            .buttonStyle(.hejo)
                        }
                    }
                } else {
                    TextField("답", text: Binding(get: { answers[entry.qid]?.first ?? "" }, set: { answers[entry.qid] = [$0] }))
                        .textFieldStyle(.roundedBorder).font(.system(size: 12))
                }
            }
        }
        Button { submit(.respondQuestion(item, answers: QuestionAnswers.payload(for: question, answers: answers))) } label: {
            Text("답하기").font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).frame(height: 28)
                .foregroundStyle(TerminalPalette.amberInk).background(Color(hex: 0xF2A900), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.hejo).disabled(busy)
    }

    private func toggle(_ entry: PendingQuestion, _ choice: String) {
        answers[entry.qid] = QuestionAnswers.toggled(current: answers[entry.qid], choice: choice, multiSelect: entry.multiSelect)
    }

    private func submit(_ action: TerminalAction) {
        guard !busy, let topicID = model.selectedTopicID else { return }
        let generation = model.presentation.generation
        busy = true
        Task {
            defer { busy = false }
            guard model.presentation.generation == generation, model.selectedTopicID == topicID,
                  model.pendingForSelectedTopic.contains(item) else { return }
            await model.perform(action)
        }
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

    // 안의 글까지 다시 재지 않게 한다. 둘러싼 배치는 앞·위 가장자리만 맞추므로 따로 정한 기준선이 없다.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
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
