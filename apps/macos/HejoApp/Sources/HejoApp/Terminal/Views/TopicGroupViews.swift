// 주제 묶음의 화면: 안내판의 탭 줄·찾기 칸, 줄 도구, 옮기기와 편집 창. 시안은 토픽 묶음 가-4 '한 목록에 묶음 표시'다.
import HejoCore
import SwiftUI

/// 묶음 색. 상태의 초록·파랑·노랑과 섞이지 않는 차분한 색이고, 모르는 값은 미분류의 색이다.
enum TopicTint {
    static func color(_ key: String?, dark: Bool = true) -> Color {
        let pair: (UInt32, UInt32) = switch key {
        case "clay": (0xD29A89, 0x8F4A36)
        case "violet": (0xB3A0D7, 0x654B99)
        case "sand": (0xCCB7A0, 0x74562C)
        case "mauve": (0xC793B0, 0x873D69)
        case "mist": (0xABB9BD, 0x4A6166)
        case "rose": (0xBEA8AB, 0x7F4B55)
        default: (0x999BA3, 0x5D6068)
        }
        return Color(hex: dark ? pair.0 : pair.1)
    }
}

enum TopicGroupMetrics {
    static let shelfHeight: CGFloat = 32
    static let tabSpacing: CGFloat = 16
    /// 여러 개 고르기의 표시(18)와 간격(6).
    static let checkWidth: CGFloat = 24
    static let nowTitleHeight: CGFloat = 20
    /// 고정한 줄이 차지하고도 목록에 남아야 하는 높이.
    static let listRemainder: CGFloat = 52
}

/// 필터 아래의 한 줄: 전체와 묶음 탭, 찾기, 넘친 탭과 묶음 편집.
struct TopicGroupShelf: View {
    let model: TerminalModel
    var alwaysShowsSearch = false
    var firstTopicID: String?
    @Local private var room: CGFloat = 0
    @Local private var isEditing = false

    struct Tab: Identifiable, Equatable {
        let id: TopicTab
        let name: String
        let colorKey: String?
        let count: Int?

        /// 글꼴로 잰 폭. 화면에 놓기 전에 넘칠 탭을 안다.
        @MainActor func width(selected: Bool) -> Double {
            func measure(_ text: String, _ font: NSFont) -> Double { Double(NSAttributedString(string: text, attributes: [.font: font]).size().width) }
            let title = measure(name, .systemFont(ofSize: 12, weight: selected ? .semibold : .regular))
            guard let count else { return title.rounded(.up) }
            return (title + measure("\(count)", .monospacedSystemFont(ofSize: 10, weight: .medium)) + 6 + 5 * 2).rounded(.up)
        }
    }

    static func tabs(_ desk: TopicGroupDesk) -> [Tab] {
        let all = Tab(id: .all, name: TopicGroupText.all, colorKey: nil, count: nil)
        guard desk.isSupported == true, let overview = desk.overview else { return [all] }
        return [all] + overview.groups.map { Tab(id: .group($0.id), name: $0.name, colorKey: $0.colorKey, count: $0.count) }
            + [Tab(id: .ungrouped, name: TopicGroupText.ungrouped, colorKey: nil, count: overview.ungroupedCount)]
    }

    var body: some View {
        let desk = model.topicGroups
        let tabs = Self.tabs(desk)
        let selected = tabs.firstIndex { $0.id == desk.tab } ?? 0
        let kept = TopicTabFit.kept(
            tabs.enumerated().map { $1.width(selected: $0 == selected) }, spacing: TopicGroupMetrics.tabSpacing, room: room, selected: selected)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: TopicGroupMetrics.tabSpacing) {
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        if kept.contains(index) { tabButton(tab, selected: index == selected) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
                if alwaysShowsSearch {
                    iconButton("magnifyingglass", TopicGroupText.searchTitle) { desk.requestSearchFocus() }
                        .keyboardShortcut("f", modifiers: .command)
                } else {
                    iconButton("magnifyingglass", TopicGroupText.searchTitle) {
                        if desk.isSearching { desk.endSearch() } else { desk.requestSearchFocus() }
                    }
                }
                if desk.isSupported == true { more(tabs.enumerated().filter { !kept.contains($0.offset) }.map(\.element)) }
            }
            .frame(height: TopicGroupMetrics.shelfHeight)
            if alwaysShowsSearch || desk.isSearching {
                TopicGroupSearchField(model: model, firstTopicID: firstTopicID)
            }
        }
        .padding(.horizontal, 4)
    }

    private func tabButton(_ tab: Tab, selected: Bool) -> some View {
        Button { model.selectTopicTab(tab.id) } label: {
            HStack(spacing: 5) {
                if tab.id != .all { Circle().fill(TopicTint.color(tab.colorKey)).frame(width: 6, height: 6) }
                Text(tab.name).font(.system(size: 12, weight: selected ? .semibold : .regular))
                if let count = tab.count { Text("\(count)").font(.mono(10, .medium)) }
            }
            .lineLimit(1).fixedSize()
            .foregroundStyle(selected ? TerminalPalette.boardAmber : Color(hex: 0x9AA3B0))
            .frame(height: TopicGroupMetrics.shelfHeight)
            .overlay(alignment: .bottom) { if selected { Rectangle().fill(TerminalPalette.boardAmber).frame(height: 2) } }
        }
        .buttonStyle(.hejo)
        .accessibilityLabel(tab.count.map { "\(tab.name), \($0)개" } ?? tab.name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func iconButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(hex: 0x9AA3B0))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.hejo).help(title).accessibilityLabel(title)
    }

    private func more(_ hidden: [Tab]) -> some View {
        let title = hidden.isEmpty ? TopicGroupText.editTitle : "다른 묶음 \(hidden.count)개와 묶음 편집"
        return Menu {
            ForEach(hidden) { tab in
                Button("\(tab.name)  \(tab.count ?? 0)") { model.selectTopicTab(tab.id) }
            }
            if !hidden.isEmpty { Divider() }
            Button(TopicGroupText.editTitle + "…") { isEditing = true }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).foregroundStyle(Color(hex: 0x9AA3B0))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(title).accessibilityLabel(title)
        .popover(isPresented: $isEditing, arrowEdge: .bottom) { TopicGroupEditor(model: model) { isEditing = false } }
    }
}

private struct TopicGroupSearchField: View {
    let model: TerminalModel
    let firstTopicID: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        let desk = model.topicGroups
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(TerminalPalette.boardDim).accessibilityHidden(true)
            TextField(desk.tab == .all ? "주제 검색" : "묶음 안에서 검색", text: Binding(get: { desk.search }, set: { desk.find($0) }))
                .textFieldStyle(.plain).font(.system(size: 12))
                .focused($isFocused)
                .onKeyPress(.escape) {
                    let window = NSApp.keyWindow
                    guard (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
                          (window as? TerminalPanel)?.composingEscape != true else { return .ignored }
                    desk.endSearch()
                    isFocused = false
                    return .handled
                }
                .onSubmit { if let firstTopicID, desk.hasSearch { model.submit(.selectTopic(firstTopicID)) } }
                .accessibilityLabel(TopicGroupText.searchTitle)
            Button { desk.endSearch() } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(TerminalPalette.boardDim)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.hejo).help("찾기 닫기").accessibilityLabel("찾기 닫기")
        }
        .padding(.horizontal, 8).frame(height: 28)
        .background(Color(hex: 0x151A21), in: RoundedRectangle(cornerRadius: 7))
        .padding(.vertical, 5)
        .onAppear { if desk.isSearching { isFocused = true } }
        .onChange(of: desk.searchFocusRequest) { _, _ in isFocused = true }
    }
}

/// 가리킨 줄의 도구(고정, 묶음 옮기기). 잠깐 머물러야 나타나 지나가며 누른 줄의 누름을 가로채지 않는다. 숨어 있을 때는 화면에 없다.
struct TopicRowTools: ViewModifier {
    static let delay: Duration = .milliseconds(350)
    let isEnabled: Bool
    let topic: Topic
    let canMove: Bool
    let pin: () -> Void
    let move: () -> Void
    // 도구가 포인터 아래에 나타나도, 그 자리에서 누르면 원래 줄이 받는다.
    static func moved(from start: CGPoint, to end: CGPoint) -> Bool {
        hypot(end.x - start.x, end.y - start.y) >= 4
    }

    @Local private var revealedAt: CGPoint?
    @Local private var armed = false
    @Local private var wait: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .trailing) {
                if revealedAt != nil, isEnabled {
                    HStack(spacing: 1) {
                        tool(topic.pinOrder == nil ? "pin" : "pin.slash", topic.pinOrder == nil ? "고정" : "고정 해제", pin)
                        if canMove { tool("folder", TopicGroupText.moveTitle, move) }
                    }
                    .background(Color(hex: 0x1B2028), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                    .allowsHitTesting(armed)
                    .padding(.trailing, CenterMetrics.statusColumn + CenterMetrics.columnSpacing + CenterMetrics.boardRowPadding)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    if let revealedAt {
                        if !armed && Self.moved(from: revealedAt, to: NSEvent.mouseLocation) { armed = true }
                    } else if wait == nil && isEnabled {
                        wait = Task {
                            try? await Task.sleep(for: Self.delay)
                            if !Task.isCancelled { revealedAt = NSEvent.mouseLocation }
                        }
                    }
                case .ended:
                    wait?.cancel()
                    wait = nil
                    revealedAt = nil
                    armed = false
                }
            }
    }

    private func tool(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(TerminalPalette.boardText)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.hejo).help(title).accessibilityLabel("\(topic.title), \(title)")
    }
}

/// 줄의 오른쪽 클릭 메뉴에 넣는 묶음 목록.
struct TopicMoveMenu: View {
    let model: TerminalModel
    let topic: Topic

    var body: some View {
        let desk = model.topicGroups
        if desk.isSupported == true, let membership = topic.membership {
            Menu(TopicGroupText.moveTitle) {
                ForEach(TopicGroupShelf.tabs(desk).dropFirst()) { tab in
                    Button { Task { await model.moveTopicsNoting([topic.id], to: tab.id.membership?.groupID) } } label: {
                        if tab.id.membership == membership { Label(tab.name, systemImage: "checkmark") } else { Text(tab.name) }
                    }
                }
            }
        }
    }
}

struct TopicMovePopover: View {
    let model: TerminalModel
    let topicIDs: [String]
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Local private var problem: String?

    var body: some View {
        let desk = model.topicGroups
        let chosen = model.boardTopics.filter { topicIDs.contains($0.id) }
        let current = Set(chosen.map(\.membership)).count == 1 ? chosen.first?.membership : nil
        VStack(alignment: .leading, spacing: 8) {
            Text(TopicGroupText.moveTitle).font(.system(size: 13, weight: .bold))
            Text(chosen.count == 1 ? "\(chosen[0].flightCode) · \(chosen[0].title)" : "고른 주제 \(topicIDs.count)개")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            VStack(spacing: 1) {
                ForEach(TopicGroupShelf.tabs(desk).dropFirst()) { tab in
                    Button {
                        Task {
                            problem = await model.moveTopics(topicIDs, to: tab.id.membership?.groupID)
                            if problem == nil { close() }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Circle().fill(TopicTint.color(tab.colorKey, dark: scheme == .dark)).frame(width: 7, height: 7)
                            Text(tab.name).font(.system(size: 12)).lineLimit(1)
                            Spacer(minLength: 8)
                            if tab.id.membership == current { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).accessibilityLabel("지금 묶음") }
                        }
                        .padding(.horizontal, 8).frame(height: 28)
                    }
                    .buttonStyle(.hejo(.row)).clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .disabled(desk.isBusy)
            TopicGroupProblem(text: problem)
            Text(TopicGroupText.moveNote).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12).frame(width: 250)
    }
}

private struct TopicGroupProblem: View {
    let text: String?
    var body: some View {
        if let text { Text(text).font(.system(size: 11)).foregroundStyle(TerminalPalette.error).fixedSize(horizontal: false, vertical: true) }
    }
}

/// 묶음 편집: 이름·순서·새 묶음, 그리고 보내기 전에 대상과 전달되는 것을 알리는 지난 주제 분류.
struct TopicGroupEditor: View {
    enum Page: Equatable { case list, name(String?), classify }
    let model: TerminalModel
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Local var page = Page.list
    @Local private var name = ""
    @Local private var problem: String?

    private var desk: TopicGroupDesk { model.topicGroups }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let overview = desk.overview {
                switch page {
                case .list: list(overview)
                case .name(let id): naming(id)
                case .classify: classify(overview)
                }
            } else {
                Text(desk.failure ?? "묶음을 읽고 있어요…").font(.system(size: 12))
            }
        }
        .padding(14).frame(width: 300)
    }

    private func go(_ next: Page) {
        problem = nil
        page = next
        if case .name(let id) = next { name = desk.groups.first { $0.id == id }?.name ?? "" }
    }

    private func send(_ change: TopicGroupChange) {
        Task {
            problem = await desk.change(change)
            if problem == nil, page != .list { go(.list) }
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(.system(size: 13, weight: .bold)) }
    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func list(_ overview: TopicGroupOverview) -> some View {
        title(TopicGroupText.editTitle)
        note(TopicGroupText.editNote)
        VStack(spacing: 1) {
            ForEach(Array(overview.groups.enumerated()), id: \.element.id) { index, group in
                line(group.name, group.colorKey, group.count) {
                    tool("chevron.up", "\(group.name), 위로 옮기기", disabled: index == 0) { step(overview, index, -1) }
                    tool("chevron.down", "\(group.name), 아래로 옮기기", disabled: index == overview.groups.count - 1) { step(overview, index, 1) }
                    tool("pencil", "\(group.name), 이름 바꾸기") { go(.name(group.id)) }
                }
            }
            line(TopicGroupText.ungrouped, nil, overview.ungroupedCount) {}
        }
        .disabled(desk.isBusy)
        TopicGroupProblem(text: problem)
        if let job = overview.job { note(TopicGroupText.job(job)) }
        HStack {
            Button("＋ 새 묶음") { go(.name(nil)) }
            Button("기존 주제 분류") { go(.classify) }
            Spacer()
            Button("완료", action: close).keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
    }

    private func line<Tools: View>(_ name: String, _ color: String?, _ count: Int, @ViewBuilder tools: () -> Tools) -> some View {
        HStack(spacing: 7) {
            Circle().fill(TopicTint.color(color, dark: scheme == .dark)).frame(width: 7, height: 7)
            Text(name).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 4)
            Text("\(count)개").font(.system(size: 11)).foregroundStyle(.secondary)
            tools()
        }
        .frame(height: 28)
    }

    private func tool(_ symbol: String, _ title: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .medium)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.hejo).disabled(disabled).help(title).accessibilityLabel(title)
    }

    private func step(_ overview: TopicGroupOverview, _ index: Int, _ offset: Int) {
        var ids = overview.groups.map(\.id)
        ids.swapAt(index, index + offset)
        send(.reorder(groupIDs: ids))
    }

    @ViewBuilder private func naming(_ id: String?) -> some View {
        title(id == nil ? "새 묶음" : "묶음 이름 바꾸기")
        note(TopicGroupText.nameNote)
        TextField("예: 다음 호 준비", text: $name).textFieldStyle(.roundedBorder).font(.system(size: 12))
            .accessibilityLabel("묶음 이름").onSubmit { save(id) }
        TopicGroupProblem(text: problem)
        HStack {
            Spacer()
            Button("취소") { go(.list) }.keyboardShortcut(.cancelAction)
            Button(id == nil ? "만들기" : "저장") { save(id) }.keyboardShortcut(.defaultAction).disabled(desk.isBusy)
        }
        .controlSize(.small)
    }

    private func save(_ id: String?) {
        guard !desk.isBusy else { return }
        problem = TopicGroupText.nameProblem(name, groups: desk.groups, own: id)
        guard problem == nil else { return }
        let name = TopicGroupText.trimmed(name)
        send(id.map { .rename(groupID: $0, name: name) } ?? .create(name: name))
    }

    @ViewBuilder private func classify(_ overview: TopicGroupOverview) -> some View {
        let running = overview.job?.isRunning == true
        let eligible = overview.eligibleCount
        title("기존 주제 분류")
        VStack(spacing: 4) {
            fact("프로젝트", model.selectedProject?.name ?? "")
            fact("분류할 주제", "\(eligible)개")
            fact("제외하는 미분류 주제", "\(max(0, overview.ungroupedCount - eligible))개")
            fact("예상 요청", "\((eligible + TopicGroupDesk.batchSize - 1) / TopicGroupDesk.batchSize)번")
        }
        note(TopicGroupText.classifyNote)
        if let job = overview.job { note(TopicGroupText.job(job)) }
        TopicGroupProblem(text: problem)
        HStack {
            Spacer()
            Button("뒤로") { go(.list) }.keyboardShortcut(.cancelAction)
            Button(running ? "분류하는 중" : "분류 시작") { Task { problem = await desk.classify() } }
                .disabled(desk.isBusy || running || eligible == 0)
        }
        .controlSize(.small)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack { Text(name).foregroundStyle(.secondary); Spacer(); Text(value).fontWeight(.medium).lineLimit(1) }.font(.system(size: 12))
    }
}
