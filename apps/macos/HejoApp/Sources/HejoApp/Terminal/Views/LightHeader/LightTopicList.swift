import HejoCore
import SwiftUI

struct LightTopicFocus {
    var id: String?
    private var hovered: String?

    /// 줄이 포인터 밑으로 옮겨 온 것은 고른 것이 아니다. 포인터가 움직이는 동안(`moving`)에만 강조를 옮긴다.
    /// 목록에 처음 들어올 때는 줄의 알림이 움직임보다 먼저 올 수 있어 가리킨 줄을 기억해 둔다.
    mutating func hover(_ id: String, inside: Bool, moving: Bool) {
        if inside { hovered = id } else if hovered == id { hovered = nil }
        if moving { pointerMoved() }
    }

    mutating func pointerMoved() {
        if let hovered { id = hovered }
    }

    func index(in rows: [Topic]) -> Int {
        id.flatMap { key in rows.firstIndex { $0.id == key } } ?? rows.startIndex
    }

    mutating func update(_ ids: [String]) {
        if let id, ids.contains(id) { return }
        id = ids.first
    }
}

struct LightTopicList: View {
    let model: TerminalModel
    let kind: LightTopicSummary.ListKind
    @Binding var query: String
    let close: () -> Void

    @Environment(\.palette) private var palette
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @Local private var highlight = LightTopicFocus()
    @Local private var rowOrder = TopicRowOrder()

    var body: some View {
        let summary = model.lightTopicSummary
        let rows = rowOrder.arranged(summary.rows(kind, query: query))
        let current = highlight.index(in: rows)
        VStack(alignment: .leading, spacing: 8) {
            Text(kind.rawValue).font(.headline)
            if kind == .topics {
                TextField("주제 제목 또는 편명 검색", text: $query)
                    .focused($searchFocused)
                    .onChange(of: query) { _, _ in highlight.id = rows.first?.id }
                    .onSubmit { if !rows.isEmpty { select(rows[current]) } }
            }
            if !rows.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { topic in
                                row(topic, focused: rows[current].id == topic.id)
                            }
                        }
                    }
                    .frame(height: min(264, CGFloat(rows.count) * 44))
                    .protectTopicOrder(rowOrder, rows: rows)
                    .onDisappear { rowOrder = TopicRowOrder() }
                    .onChange(of: rowOrder.held) { _, held in if held { highlight.pointerMoved() } }
                    .onChange(of: rows[current].id) { _, id in proxy.scrollTo(id) }
                    .onChange(of: current) { _, _ in proxy.scrollTo(rows[current].id) }
                }
            }
            footer(summary: summary, empty: rows.isEmpty)
        }
        .padding(12).frame(width: 306, alignment: .leading)
        .foregroundStyle(palette.ink).background(palette.background)
        .focusable(kind != .topics).focusEffectDisabled().focused($listFocused)
        .onAppear {
            if kind == .topics { searchFocused = true } else { listFocused = true }
        }
        .onExitCommand(perform: close)
        .onChange(of: rows.map(\.id), initial: true) { _, ids in highlight.update(ids) }
        .onKeyPress(keys: [.upArrow, .downArrow, .return]) { press in
            guard !rows.isEmpty, searchFocused || listFocused else { return .ignored }
            switch press.key {
            case .upArrow: highlight.id = rows[max(0, current - 1)].id
            case .downArrow: highlight.id = rows[min(current + 1, rows.count - 1)].id
            default: select(rows[current])
            }
            return .handled
        }
    }

    private func row(_ topic: Topic, focused: Bool) -> some View {
        let unread = model.hasUnreadReply(topic.id)
        let selected = model.selectedTopicID == topic.id
        let status = TopicWaiting.status(for: topic, hasPending: !model.pending.items(forTopic: topic.id).isEmpty)
        return Button { select(topic) } label: {
            HStack(spacing: 7) {
                Circle().fill(unread ? palette.accent : .clear).frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        if topic.pinOrder != nil { TopicPinMark(color: palette.accent) }
                        Text(topic.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    }
                    Text(CustomerOriginText.line("\(topic.flightCode) · \(status.rawValue)", topic: topic))
                        .font(.mono(11)).foregroundStyle(palette.dim)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").foregroundStyle(palette.ok) }
            }
            .padding(.horizontal, 6).frame(height: 44)
            .background(focused ? palette.line2 : .clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.hejo(.row))
        .contextMenu { TopicPinMenuItem(model: model, topic: topic) }
        .onHover { highlight.hover(topic.id, inside: $0, moving: rowOrder.held) }
        .accessibilityLabel(
            CustomerOriginText.accessibilityLabel("\(topic.title), \(topic.flightCode), \(status.rawValue)", topic: topic)
                + (unread ? ", 읽지 않은 답" : "")
                + (topic.pinOrder == nil ? "" : ", " + TopicPinMark.label))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(topic.title)
    }

    @ViewBuilder private func footer(summary: LightTopicSummary, empty: Bool) -> some View {
        let page = model.topics
        if page.failure != nil {
            Text("주제 목록을 읽지 못했어요.")
            Button("다시 읽기") { model.retryTopics() }
        } else if page.phase != .idle || !page.hasLoadedInitialPage {
            ProgressView("주제 확인 중").controlSize(.small)
        } else if kind == .waiting && model.pending.truncated {
            Text("대기 목록의 일부만 받았어요. 전체 터미널에서 확인해 주세요.")
        } else if !summary.complete {
            Text("불러온 주제만 표시해요.").font(.caption)
            HStack {
                if page.hasMoreAbove, let first = page.items.first {
                    Button("이전 주제 보기") { model.topicRowAppeared(first.id) }
                }
                if page.hasMoreBelow, let last = page.items.last {
                    Button("더 보기") { model.topicRowAppeared(last.id) }
                }
            }
        } else if kind == .waiting && summary.waitingCount == nil || kind == .running && summary.runningCount == nil {
            Text("최신 상태를 확인할 수 없어요.")
            Button("다시 읽기") { close(); model.retryLightHead() }
        } else if empty {
            switch kind {
            case .running: Text("진행 중인 주제가 없어요.")
            case .waiting: Text("확인이 필요한 주제가 없어요.")
            case .topics:
                if summary.topics.isEmpty {
                    Text("주제가 없어요.")
                    Button("새 주제") { close(); model.startLightTopic() }
                } else {
                    Text("검색 결과가 없어요.")
                    Button("검색어 지우기") { query = ""; searchFocused = true }
                }
            }
        }
    }

    private func select(_ topic: Topic) {
        if model.selectLightTopic(topic.id, from: kind) { close() }
    }
}
