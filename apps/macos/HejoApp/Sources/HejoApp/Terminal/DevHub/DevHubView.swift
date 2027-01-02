import AppKit
import HejoCore
import SwiftUI

struct DevHubView: View {
    let model: TerminalModel
    let client: PluginClient
    let close: () -> Void
    let paired: [HubPairedMonitor]
    let showingPair: Bool
    let selectedPaired: HubPairedMonitor.ID?
    let pairDetail: AnyView?
    let detailActive: Bool
    let choosePaired: (HubPairedMonitor) -> Void
    let chooseIndependent: ((HubItem) -> Void)?
    @Local var hub: DevHub
    @Local private var visible = false
    @Environment(\.isEnabled) private var enabled

    init(model: TerminalModel, client: PluginClient, close: @escaping () -> Void, hub: DevHub? = nil,
         paired: [HubPairedMonitor] = [], showingPair: Bool = false, selectedPaired: HubPairedMonitor.ID? = nil,
         pairDetail: AnyView? = nil, detailActive: Bool = true, choosePaired: @escaping (HubPairedMonitor) -> Void = { _ in },
         chooseIndependent: ((HubItem) -> Void)? = nil) {
        self.model = model
        self.client = client
        self.close = close
        self.paired = paired
        self.showingPair = showingPair
        self.selectedPaired = selectedPaired
        self.pairDetail = pairDetail
        self.detailActive = detailActive
        self.choosePaired = choosePaired
        self.chooseIndependent = chooseIndependent
        _hub = Local(wrappedValue: hub ?? DevHub(work: model.hubWork))
    }

    static func holdsAutomaticTurn(hub: DevHub, side: DevSide, sheet: Bool, enabled: Bool, overlayVisible: @autoclosure () -> Bool,
                                   vaultBusy: @autoclosure () -> Bool, headHasDraft: @autoclosure () -> Bool) -> Bool {
        if sheet || !enabled || overlayVisible() || vaultBusy() || hub.work.answering { return true }
        if side != .dev { return headHasDraft() }
        if !hub.draft.isEmpty || hub.sending { return true }
        guard let item = hub.current, let page = hub.details.page(item) else { return false }
        return page.questions.contains { request in
            hub.work.answers[HubAnswerKey(item, request)]?.values.contains(where: { !$0.isEmpty }) == true
        }
    }

    var body: some View {
        let watching = visible && enabled
        HubRoomColumns {
            HubWall(hub: hub, client: client, active: watching, paired: paired,
                    selected: showingPair ? nil : hub.selected, selectedPaired: selectedPaired, close: close,
                    choosePaired: choosePaired) { item in
                if let chooseIndependent { chooseIndependent(item) }
                else { hub.selected = item.id }
            }
        } detail: {
            GeometryReader { area in
                ZStack {
                    DevFlipCard {
                        HubConversation(hub: hub, client: client, showsComposer: detailActive && !showingPair)
                    }
                    .offset(x: showingPair ? area.size.width : 0)
                    .disabled(showingPair)
                    .accessibilityHidden(showingPair)
                    if showingPair {
                        DevFlipCard {
                            if let pairDetail { pairDetail } else {
                                Text("연결된 개발 작업을 확인하는 중이에요.")
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                    }
                }
                .clipped()
            }
        }
        .background(WindowVisibilityReader { visible = $0 })
        .task(id: watching && !showingPair ? hub.current.map { hub.details.key($0) } : nil) {
            if watching, !showingPair, let item = hub.current { await hub.details.read(item, client: client) }
        }
        .task(id: watching) {
            if watching { await hub.watch { try await client.hubList() } }
        }
    }
}

/// 개발실 벽과 상세에 같은 전체 폭을 제안한다.
struct HubRoomColumns<Wall: View, Detail: View>: View {
    @ViewBuilder let wall: Wall
    @ViewBuilder let detail: Detail

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 24) {
                wall
                detail.frame(width: geo.size.width * 0.52)
            }
        }
        .padding(.top, 16)
        .padding(.trailing, TerminalColumnLayout.rightInset)
        .padding(.bottom, 24)
    }
}

private struct HubConversation: View {
    @Bindable var hub: DevHub
    let client: PluginClient
    let showsComposer: Bool
    @Environment(\.palette) private var palette
    @Local private var positions = HubConversationPositions()
    @Local private var composerHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let item = hub.current {
                ticket(item)
                if let note = hub.details.notices[item.id], hub.details.page(item)?.questions.contains(where: { hub.details.result($0) != nil }) != true { Text(note).foregroundStyle(.orange) }
                if item.monitorState == .waiting && hub.details.unsupported {
                    Text("요청 내용이 제공되지 않아 여기서 허락하거나 질문에 답할 수 없어요. 추가 지시는 결정으로 처리되지 않아요.")
                        .foregroundStyle(.orange)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let page = hub.details.page(item) {
                            if page.timeline.isEmpty && page.questions.isEmpty {
                                Text("아직 대화가 없어요.")
                            }
                            ForEach(page.timeline.indices, id: \.self) { i in
                                let line = page.timeline[i]
                                let mine = line.kind == "user_message"
                                bubble(line.text, mine: mine, label: (mine ? "나" : item.name) +
                                       (line.masked ? " · 일부 가림" : "") + (line.truncated ? " · 일부 생략" : ""))
                            }
                            ForEach(page.questions, id: \.fingerprint) { request in
                                HubRequestView(request: request, item: item, details: hub.details, client: client)
                            }
                        } else if hub.details.unsupported {
                            Text("상세 내용을 제공하지 않는 서버예요.")
                        } else if item.state == "disconnected" {
                            Text("개발 대화 연결 끊김")
                        } else if hub.details.notices[item.id] == nil {
                            Text("대화를 읽는 중이에요.")
                        }
                        if hub.details.canRetry(item) {
                            Button("다시 읽기") {
                                Task { await hub.details.read(item, client: client, force: true) }
                            }
                        }
                        ForEach(Array(hub.messages.enumerated()), id: \.offset) { _, line in
                            bubble(line, mine: true, label: "이 화면에서 보낸 지시와 접수 결과")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(HubConversationScrollAnchor(itemID: item.id, generation: hub.work.accessGeneration,
                                                            loaded: hub.details.page(item) != nil, positions: positions))
                }.id(item.id)
                .task(id: hub.details.placement) { await hub.details.placed() }
                if showsComposer {
                    composer(item).id(item.id)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
                } else {
                    Color.clear.frame(height: composerHeight)
                }
            } else { Text("목록에서 이 개발을 찾을 수 없어요.") }
        }
        .onChange(of: displayedRequests, initial: true) { _, keys in hub.details.showing(keys) }
        .onChange(of: hub.work.accessGeneration, initial: true) { _, generation in positions.configure(generation) }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(palette.cardInk)
        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 18))
    }

    private var displayedRequests: [HubAnswerKey] {
        guard showsComposer, let item = hub.current, let page = hub.details.page(item) else { return [] }
        return page.questions.map { HubAnswerKey(item, $0) }
    }

    private func ticket(_ item: HubItem) -> some View {
        let inset = BoardingPassMetrics.gateWidth - BoardingPassMetrics.punchDiameter / 2
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("개발실  ·  " + item.statusLine).font(.body.monospaced().bold())
                Text(item.name).font(.headline).lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(item.name)
            }
            .padding(.horizontal, BoardingPassMetrics.bodyHorizontalPadding)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(palette.ticketInk)
            BoardingPassStub(gateCode: hub.gate(item))
        }
        .frame(minHeight: BoardingPassMetrics.ticketHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(palette.ticket)
        .clipShape(RoundedRectangle(cornerRadius: BoardingPassMetrics.cornerRadius))
        .overlay(alignment: .topTrailing) { BoardingPassPunch().offset(x: -inset, y: -BoardingPassMetrics.punchDiameter / 2) }
        .overlay(alignment: .bottomTrailing) { BoardingPassPunch().offset(x: -inset, y: BoardingPassMetrics.punchDiameter / 2) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(hub.gate(item)) · \(item.name) · \(item.statusLine)")
    }

    private func bubble(_ text: String, mine: Bool, label: String) -> some View {
        HStack {
            if mine { Spacer(minLength: 36) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                Text(label).font(.body.bold()).foregroundStyle(palette.cardSubtle)
                    .fixedSize(horizontal: false, vertical: true)
                Text(text).textSelection(.enabled).padding(10)
                    .foregroundStyle(mine ? palette.userBubbleInk : palette.cardInk)
                    .background(mine ? palette.userBubble : palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
            }
            if !mine { Spacer(minLength: 36) }
        }
    }

    private func composer(_ item: HubItem) -> some View {
        let bindings = ComposerBindings(
            text: $hub.draft, placeholder: "추가 지시", running: false, canSend: hub.canSend,
            model: "", reasoning: "", permission: "", disabledReason: "",
            send: { if hub.selected == item.id { _ = hub.send(client) } }, stop: {})
        var editor = bindings.basicEditor
        editor.isEditable = !hub.sending
        return SharedComposer(bindings: bindings, editor: editor, side: .chat, showsModelControls: false,
                              contextHelp: "", sendHelp: "추가 지시 보내기") {
            Text("받는 곳  \(hub.gate(item)) · \(item.name)").bold().lineLimit(1)
        } attachment: {
            Text(hub.sending ? "보내는 중" : "일반 지시는 허락이나 질문 답변으로 처리되지 않아요.")
                .font(.caption).foregroundStyle(.secondary)
        } context: { EmptyView() }
    }
}

/// 로그인 동안 이 목록에서 확인한 각 독립 대화의 읽던 위치.
@MainActor private final class HubConversationPositions {
    private var generation: UUID?
    private var offsets: [String: CGFloat] = [:]

    func configure(_ generation: UUID) {
        guard self.generation != generation else { return }
        offsets.removeAll()
        self.generation = generation
    }

    func offset(for id: String, generation: UUID) -> CGFloat? {
        generation == self.generation ? offsets[id] : nil
    }

    func record(_ offset: CGFloat?, for id: String, generation: UUID) {
        guard self.generation == generation else { return }
        offsets[id] = offset
    }
}

private struct HubConversationScrollAnchor: NSViewRepresentable {
    let itemID: String
    let generation: UUID
    let loaded: Bool
    let positions: HubConversationPositions

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.configure(itemID: itemID, generation: generation, loaded: loaded, positions: positions)
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView {
        private struct Layout: Equatable {
            let document: CGSize
            let viewport: CGSize
        }

        private var itemID: String?
        private var generation: UUID?
        private weak var positions: HubConversationPositions?
        private weak var scroll: NSScrollView?
        private var loaded = false
        private var placed: Layout?
        private var scheduled = false
        private var adjusting = false

        func configure(itemID: String, generation: UUID, loaded: Bool, positions: HubConversationPositions) {
            if self.itemID != itemID || self.generation != generation {
                detach()
                self.itemID = itemID
                self.generation = generation
            }
            self.positions = positions
            if self.loaded != loaded { placed = nil }
            self.loaded = loaded
            schedulePlacement()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() } else { schedulePlacement() }
        }

        private func schedulePlacement() {
            guard loaded, !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.place()
            }
        }

        private func attach(_ list: NSScrollView, document: NSView) {
            detach()
            self.scroll = list
            let clip = list.contentView
            let center = NotificationCenter.default
            clip.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
            for view in [document, clip] {
                view.postsFrameChangedNotifications = true
                center.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: view)
            }
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            scroll = nil
            placed = nil
        }

        private func place() {
            guard loaded, window != nil, let list = enclosingScrollView,
                  let document = list.documentView, let itemID, let generation, let positions else { return }
            if scroll !== list { attach(list, document: document) }
            adjusting = true
            defer { adjusting = false }
            list.layoutSubtreeIfNeeded()
            let clip = list.contentView
            let layout = Layout(document: document.frame.size, viewport: clip.bounds.size)
            guard layout != placed, layout.viewport.height > 0 else { return }
            placed = layout

            // 처음엔 최신 글을 보여 주고, 이후에는 사용자가 남긴 문서 위쪽 기준 거리를 복원한다.
            let visible = list.documentVisibleRect
            let end = max(0, document.bounds.height - visible.height)
            let target = min(end, positions.offset(for: itemID, generation: generation) ?? end)
            let delta = target - top(in: document, visible: visible)
            guard abs(delta) > 0.5 else { return }
            let point = CGPoint(x: 0, y: document.isFlipped ? delta : -delta)
            let movement = clip.convert(point, from: document).y - clip.convert(CGPoint.zero, from: document).y
            var bounds = clip.bounds
            bounds.origin.y += movement
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            list.reflectScrolledClipView(clip)
        }

        private func top(in document: NSView, visible: CGRect) -> CGFloat {
            document.isFlipped ? visible.minY - document.bounds.minY : document.bounds.maxY - visible.maxY
        }

        @objc private func scrolled() {
            guard loaded, !adjusting, let scroll, let document = scroll.documentView,
                  let itemID, let generation else { return }
            let clip = scroll.contentView
            guard placed == Layout(document: document.frame.size, viewport: clip.bounds.size) else {
                schedulePlacement()
                return
            }
            let visible = scroll.documentVisibleRect
            let end = max(0, document.bounds.height - visible.height)
            let top = top(in: document, visible: visible)
            positions?.record(end - top <= 2 ? nil : max(0, top), for: itemID, generation: generation)
        }

        @objc private func resized() { schedulePlacement() }
    }
}
