import HejoCore
import SwiftUI

struct LightTopicList: View {
    let model: TerminalModel
    let kind: LightTopicSummary.ListKind
    @Binding var query: String
    let close: () -> Void

    @Environment(\.palette) private var palette
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @Local private var highlighted: String?

    var body: some View {
        let summary = model.lightTopicSummary
        let rows = summary.rows(kind, query: query)
        let current = highlighted.flatMap { key in rows.firstIndex { $0.id == key } } ?? rows.startIndex
        VStack(alignment: .leading, spacing: 8) {
            Text(kind.rawValue).font(.headline)
            if kind == .topics {
                TextField("주제 제목 또는 편명 검색", text: $query)
                    .focused($searchFocused)
                    .onChange(of: query) { _, _ in highlighted = nil }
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
                    .onChange(of: rows[current].id) { _, id in proxy.scrollTo(id) }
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
        .onKeyPress(keys: [.upArrow, .downArrow, .return]) { press in
            guard !rows.isEmpty, searchFocused || listFocused else { return .ignored }
            switch press.key {
            case .upArrow: highlighted = rows[max(0, current - 1)].id
            case .downArrow: highlighted = rows[min(current + 1, rows.count - 1)].id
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
                    Text(topic.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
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
        .onHover { if $0 { highlighted = topic.id } }
        .accessibilityLabel(
            CustomerOriginText.accessibilityLabel("\(topic.title), \(topic.flightCode), \(status.rawValue)", topic: topic)
                + (unread ? ", 읽지 않은 답" : ""))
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
