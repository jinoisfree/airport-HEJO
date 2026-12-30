import SwiftUI

struct TopicWorkspace<Content: View, Chat: View>: View {
    let title: String
    let selection: TopicSelection
    @Binding var topicWidth: Double
    @Binding var chatWidth: Double
    @ViewBuilder var content: () -> Content
    @ViewBuilder var chat: () -> Chat
    private var showsContent: Bool { Content.self != EmptyView.self }

    var body: some View {
        GeometryReader { proxy in
            let layout = TopicLayout(width: proxy.size.width, topics: topicWidth, chat: chatWidth, showsContent: showsContent)
            HStack(spacing: 0) {
                if showsContent {
                    content().frame(width: layout.content).clipped()
                    grip(layout, chatEdge: false)
                }
                TopicPanel(title: title, selection: selection, width: layout.topics)
                    .frame(width: layout.topics)
                grip(layout, chatEdge: true)
                chat().frame(width: layout.chat).clipped()
            }
            .frame(maxHeight: .infinity)
            .overlayPreferenceValue(TopicAnchor.self) { anchors in
                GeometryReader { proxy in
                    if let row = anchors[.row], let viewport = anchors[.viewport],
                       let y = TopicLayout.linkY(row: proxy[row], viewport: proxy[viewport]) {
                        let gap = TopicLayout.divider + 8
                        Path { path in
                            path.move(to: .init(x: 0, y: 4))
                            path.addLine(to: .init(x: gap, y: 4))
                        }
                        .stroke(style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                        .frame(width: gap, height: 8)
                        .overlay(alignment: .trailing) { Circle().frame(width: 8).padding(.trailing, 2) }
                        .foregroundStyle(Color(hex: 0xf4b434))
                        .position(x: proxy.size.width - layout.chat - gap / 2, y: y)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .frame(minWidth: showsContent ? TopicLayout.minimumWidth : TopicLayout.twoColumnMinimum)
    }

    private func grip(_ layout: TopicLayout, chatEdge: Bool) -> some View {
        TopicGrip(layout: layout, chatEdge: chatEdge) { widths in
            topicWidth = widths?.topics ?? 0
            if showsContent { chatWidth = widths?.chat ?? 0 }
        }
    }
}

extension TopicSelection {
    /// 지금 보이는 탭. 고른 탭이 이 화면의 탭 줄에 없으면 전체 탭이다.
    var current: TopicListFilter {
        let chosen = filter.wrappedValue
        return filters.contains(chosen) ? chosen : .all
    }

    /// 탭 줄에 쓰는 글자.
    func label(_ filter: TopicListFilter) -> String { filter.label(short: shortLabels) }
}

private struct TopicGrip: View {
    let layout: TopicLayout
    let chatEdge: Bool
    let update: (TopicLayout?) -> Void
    @Local private var start: TopicLayout? = nil
    @Local private var hover = false

    var body: some View {
        Rectangle().fill(Color(hex: 0x8caad2, opacity: hover ? 0.8 : 0.23))
            .frame(width: hover ? 2 : 1)
            .frame(width: TopicLayout.divider)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .gesture(DragGesture(coordinateSpace: .global)
                .onChanged { event in
                    let initial = start ?? layout
                    start = initial
                    update(initial.dragging(chatEdge: chatEdge, by: event.translation.width))
                }
                .onEnded { _ in start = nil })
            .onTapGesture(count: 2) { update(nil) }
            .accessibilityLabel(chatEdge ? "채팅 경계" : "주제 경계")
            .accessibilityAdjustableAction { direction in
                update(layout.dragging(chatEdge: chatEdge, by: direction == .increment ? 16 : -16))
            }
    }
}

private enum TopicAnchor: PreferenceKey {
    case row, viewport
    static var defaultValue: [Self: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [Self: Anchor<CGRect>], nextValue: () -> [Self: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct TopicPanel: View {
    let title: String
    let selection: TopicSelection
    let width: Double
    @Local private var searching = false
    @Local private var rowOrder = TopicRowOrder()
    @Local private var pendingDeletion: TopicDeleteConfirmation? = nil
    @FocusState private var focused: Bool

    private var compact: Bool { width <= 270 }
    private var narrow: Bool { width <= 205 }
    /// 고른 탭이 이 화면의 탭 줄에 없으면 전체 탭처럼 다룬다.
    private var current: TopicListFilter { selection.current }

    var body: some View {
        let results = TopicResults(selection.rows, search: selection.search.wrappedValue)
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.system(size: narrow ? 15 : 18, weight: .semibold)).lineLimit(1)
                Spacer()
                Button {
                    searching.toggle()
                    if searching { focused = true } else { selection.search.wrappedValue = "" }
                } label: {
                    Image(systemName: searching ? "xmark" : "magnifyingglass").frame(width: 26, height: 26)
                }
                .accessibilityLabel(searching ? "검색 닫기" : "주제 검색")
            }
            .frame(height: 54)
            if searching || !selection.search.wrappedValue.isEmpty {
                TextField("주제명 또는 내용 검색", text: selection.search)
                    .textFieldStyle(.plain).focused($focused)
                    .padding(9).background(Color(hex: 0x131b27), in: RoundedRectangle(cornerRadius: 9))
                    .padding(.bottom, 10)
            }
            VStack(spacing: 0) {
                filters(results)
                Divider()
                let visible = rowOrder.arranged(results.rows(current))
                ScrollView {
                    LazyVStack(spacing: 3) {
                        if visible.isEmpty {
                            Text(selection.search.wrappedValue.isEmpty ? "해당하는 주제가 없어요." : "검색 결과가 없어요.")
                                .foregroundStyle(Color(hex: 0x92a0b3)).padding(.vertical)
                        }
                        ForEach(visible) { row in
                            let selected = selection.selectedID == row.id
                            let target = selection.deletionTarget?(row.id)
                            Button { selection.select(row.id) } label: {
                                TopicCard(row: row, selected: selected, compact: compact, narrow: narrow)
                            }
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .contextMenu {
                                if let model = selection.pinModel, let topic = model.displayedTopics.first(where: { $0.id == row.id }) {
                                    TopicPinMenuItem(model: model, topic: topic)
                                }
                                TopicDeleteMenuItem(target: target, pending: $pendingDeletion)
                            }
                            .anchorPreference(key: TopicAnchor.self, value: .bounds) {
                                selected ? [.row: $0] : [:]
                            }
                        }
                    }
                    .padding(compact ? 4 : 7)
                }
                .id(current)
                .protectTopicOrder(rowOrder, rows: visible)
                .onDisappear { rowOrder = TopicRowOrder() }
                .transformAnchorPreference(key: TopicAnchor.self, value: .bounds) { anchors, viewport in
                    anchors[.viewport] = viewport
                }
            }
            .background(Color(hex: 0x0a0f16))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Button {
                selection.filter.wrappedValue = .all
                selection.search.wrappedValue = ""
                selection.create()
            } label: {
                Text(selection.createTitle).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(hex: 0xa6b7ce)).frame(maxWidth: .infinity).frame(height: 41)
                    .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color(hex: 0x405570), style: .init(lineWidth: 1.5, dash: [5, 3])) }
                    .contentShape(Rectangle())
            }
            .padding(.vertical, compact ? 9 : 13)
        }
        .buttonStyle(.plain)
        .topicDeleteAlert($pendingDeletion)
        .foregroundStyle(Color(hex: 0xebeff7))
        .padding(.horizontal, compact ? 7 : 14)
        .background {
            GridBackground()
                .environment(\.palette, .make(isDark: true))
                .overlay(Color(hex: 0x142338, opacity: 0.67))
        }
        .clipShape(RoundedRectangle(cornerRadius: 17))
        .overlay { RoundedRectangle(cornerRadius: 17).stroke(Color(hex: 0x41536b)) }
        .padding(.horizontal, 4).padding(.vertical, 10)
    }

    private func filters(_ results: TopicResults) -> some View {
        HStack(spacing: compact ? 1 : 4) {
            ForEach(selection.filters, id: \.self) { filter in
                let active = filter == current
                Button { selection.filter.wrappedValue = filter } label: {
                    HStack(spacing: compact ? 1 : 3) {
                        Text(selection.label(filter))
                        if !narrow { Text("\(results.rows(filter).count)").monospacedDigit() }
                    }
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity).padding(.vertical, 5)
                    .foregroundStyle(Color(hex: active ? 0xffc558 : 0x99a6ba))
                    .background(Color(hex: 0xf7b739, opacity: active ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, compact ? 3 : 9).padding(.vertical, compact ? 7 : 10)
    }
}
