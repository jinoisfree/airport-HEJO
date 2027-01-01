import HejoCore
import SwiftUI

struct DevHubView: View {
    let model: TerminalModel
    let client: PluginClient
    let close: () -> Void
    @Local var hub: DevHub

    init(model: TerminalModel, client: PluginClient, close: @escaping () -> Void, hub: DevHub? = nil) {
        self.model = model
        self.client = client
        self.close = close
        _hub = Local(wrappedValue: hub ?? DevHub(work: model.hubWork))
    }

    private var flip: DevFlipModel { hub.flip }
    @Local private var visible = false
    @Local private var sheet = false
    @Environment(\.isEnabled) private var enabled
    @EffectiveReduceMotion private var reduced

    private var editingAnswer: Bool {
        guard let item = hub.current, let page = hub.details.page(item) else { return false }
        return page.questions.contains { request in
            hub.work.answers[HubAnswerKey(item, request)]?.values.contains(where: { !$0.isEmpty }) == true
        }
    }

    private var held: Bool {
        sheet || !enabled || model.overlay != nil || model.vaultApproval.busy ||
        (flip.state.side == .dev ? !hub.draft.isEmpty || editingAnswer : !model.draft.text.isEmpty || model.topicStart?.hasContent == true)
    }

    private func turn() {
        flip.flip(reduceMotion: reduced) { model.navigation.clearFocus() }
    }

    var body: some View {
        let chat = ChatView(model: model, inHub: true)
        let requests = model.selectedTopic.map { chat.hubRequests($0) } ?? []
        let back = flip.state.side == .dev
        let watching = visible && enabled
        GeometryReader { geo in
            HStack(spacing: 24) {
                HubWall(hub: hub, client: client, active: watching, selected: back ? hub.selected : nil, close: close) { item in
                    guard !flip.state.blocksInput else { return }
                    model.navigation.clearFocus()
                    hub.choose(item.id, headRequests: requests)
                    if !back { turn() }
                }
                VStack(spacing: 6) {
                    if hub.selected != nil {
                        Button(back ? (requests.isEmpty ? "헤드로 돌아가기" : "헤드 · 내 답 대기 \(requests.count)") :
                            "개발로 돌아가기 · " + (hub.current?.name ?? "연결 끊김"), action: turn)
                            .lineLimit(1).disabled(flip.state.blocksInput)
                    }
                    DevFlipCard(flip: flip, active: true, onWindowVisible: { visible = $0 }, onSheet: { sheet = $0 }) {
                        if back {
                            HubConversation(hub: hub, client: client)
                        } else {
                            chat
                        }
                    }
                }.frame(width: geo.size.width * 0.52)
            }
        }
        .padding(20)
        .onAppear { flip.sync(topicID: "hub", paired: true); follow(requests) }
        .onChange(of: requests, initial: true) { _, _ in follow(requests) }
        .onChange(of: held) { _, _ in follow(requests) }
        .onChange(of: flip.state.blocksInput) { _, _ in follow(requests) }
        .task(id: watching && back ? hub.current.map { hub.details.key($0) } : nil) {
            if watching, back, let item = hub.current { await hub.details.read(item, client: client) }
        }
        .task(id: watching) {
            if watching { await hub.watch { try await client.hubList() } }
        }
    }

    private func follow(_ requests: Set<String>) {
        flip.follow(requests: requests, held: held, reduceMotion: reduced || !visible) { model.navigation.clearFocus() }
    }
}

private struct HubConversation: View {
    @Bindable var hub: DevHub
    let client: PluginClient
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let item = hub.current {
                ticket(item)
                if let note = hub.details.notices[item.id], hub.details.page(item)?.questions.contains(where: { hub.details.result($0) != nil }) != true { Text(note).foregroundStyle(.orange) }
                if item.state == "waiting" && hub.details.unsupported {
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
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.defaultScrollAnchor(.bottom).id(item.id)
                .task(id: hub.details.placement) { await hub.details.placed() }
                composer(item).id(item.id)
            } else { Text("목록에서 이 개발을 찾을 수 없어요.") }
        }
        .onChange(of: displayedRequests, initial: true) { _, keys in hub.details.showing(keys) }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(palette.cardInk)
        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 18))
    }

    private var displayedRequests: [HubAnswerKey] {
        guard let item = hub.current, let page = hub.details.page(item) else { return [] }
        return page.questions.map { HubAnswerKey(item, $0) }
    }

    private func ticket(_ item: HubItem) -> some View {
        let inset = BoardingPassMetrics.gateWidth - BoardingPassMetrics.punchDiameter / 2
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("개발실  ·  " + item.statusLine).font(.caption.monospaced().bold())
                Text(item.name).font(.headline).lineLimit(1)
            }
            .padding(.horizontal, BoardingPassMetrics.bodyHorizontalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(palette.ticketInk)
            BoardingPassStub(gateCode: hub.gate(item))
        }
        .frame(height: BoardingPassMetrics.ticketHeight)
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
                Text(label).font(.caption.bold()).foregroundStyle(palette.cardSubtle)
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
