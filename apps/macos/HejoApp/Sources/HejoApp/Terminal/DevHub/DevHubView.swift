import HejoCore
import SwiftUI

struct DevHubView: View {
    let model: TerminalModel
    let client: PluginClient
    let close: () -> Void
    @Local var hub = DevHub()
    @Local private var flip = DevFlipModel()
    @Local private var visible = false
    @Local private var sheet = false
    @Environment(\.isEnabled) private var enabled
    @EffectiveReduceMotion private var reduced

    private var held: Bool {
        sheet || !enabled || model.overlay != nil || model.vaultApproval.busy ||
        (flip.state.side == .dev ? !hub.draft.isEmpty : !model.draft.text.isEmpty || model.topicStart?.hasContent == true)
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
                HubWall(hub: hub, active: watching, selected: back ? hub.selected : nil, close: close) { item in
                    guard !flip.state.blocksInput else { return }
                    model.navigation.clearFocus()
                    hub.selected = item.id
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
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let item = hub.current {
                Text("개발실  /  \(hub.gate(item))   \(item.name)").font(.headline)
                Text(item.statusLine).foregroundStyle(.secondary)
                if item.state == "waiting" {
                    Text("요청 내용이 제공되지 않아 여기서 허락하거나 질문에 답할 수 없어요. 추가 지시는 결정으로 처리되지 않아요.")
                        .foregroundStyle(.orange)
                }
            } else { Text("목록에서 이 개발을 찾을 수 없어요.") }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("이 화면에서 보낸 지시와 접수 결과").foregroundStyle(.secondary)
                    ForEach(Array(hub.messages.enumerated()), id: \.offset) { _, line in
                        Text(line).textSelection(.enabled).padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.defaultScrollAnchor(.bottom)
            if let item = hub.current { Text("받는 곳   \(hub.gate(item)) · \(item.name)").bold() }
            HStack {
                TextField("추가 지시", text: $hub.draft, axis: .vertical)
                    .lineLimit(1...6).textFieldStyle(.roundedBorder).id(hub.selected).disabled(hub.sending)
                Button(hub.sending ? "보내는 중" : "보내기") {
                    _ = hub.send(client)
                }.disabled(!hub.canSend)
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
