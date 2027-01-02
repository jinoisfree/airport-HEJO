// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 가운데: 프로젝트 이름·설명, 직원 카드(＋ 고용), 출발 안내판(필터·글자판·스크롤), 새 주제.
struct CenterView: View {
    let model: TerminalModel
    var openDevelopment: (() -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let project = model.selectedProject {
                header(project)
                let tower = model.isHeadSelected && !model.isHeadSpaceReadOnly
                if !tower { crewRow(project) }
                DeparturesBoard(model: model, alwaysShowsSearch: tower)
                // GATES의 `+ New Project`와 같은 단추(높이·모서리·글자)이고 아래 가장자리가 같은 높이에 온다.
                DashedButton(title: DashedButton.newTopicTitle) { model.submit(.showOverlay(.newTopic)) }
                    .disabled(model.isHeadSpaceReadOnly)  // 헤드를 해제해 남은 관제실은 읽기 전용
                    .padding(.top, 12)
            } else {
                Spacer()
                Text(model.projects.hasLoadedInitialPage ? "왼쪽에서 프로젝트를 고르세요" : "프로젝트를 불러오는 중…")
                    .font(.system(size: 13)).foregroundStyle(palette.dim).frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(EdgeInsets(top: 20, leading: CenterMetrics.cardPadding, bottom: CenterMetrics.cardBottomPadding, trailing: CenterMetrics.cardPadding))
        .roomBox(radius: 16)
        .environment(\.agentPhotoClient, model.pluginClient)
    }

    private func header(_ project: Project) -> some View {
        let line = Self.headerLine(project)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(model.gateLabel(of: project.id))
                    .font(.mono(13, .bold)).foregroundStyle(TerminalPalette.amberInk)
                    .fixedSize()
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 5))
                Text(project.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if let openDevelopment {
                    Button(action: openDevelopment) { Image(systemName: "rectangle.grid.3x2") }
                        .buttonStyle(.hejo)
                        .help("다른 개발 목록")
                        .accessibilityLabel("다른 개발 목록")
                }
                if project.kind != .head { CustomerChannelChip(project: project, model: model).fixedSize() }
            }
            if !line.isEmpty {
                Text(line).font(.system(size: 12)).foregroundStyle(palette.dim).lineLimit(1).padding(.leading, 46)
            }
        }
        .padding(.bottom, 12)
    }

    /// 직원 줄: 카드가 3칸 폭으로 이어지고 ＋(직원 입장·퇴장)가 그 흐름의 마지막 칸이다(`CrewFlowLayout`).
    private func crewRow(_ project: Project) -> some View {
        let fixedCrew = Self.hasFixedCrew(project)
        return CrewFlow {
            ForEach(project.members) { member in
                let isLead = member.profile == project.leadProfile
                CrewCard(member: member, isLead: isLead)
                    .contentShape(RoundedRectangle(cornerRadius: 12))
                    .onTapGesture { model.submit(.showAgentInfo(profile: member.profile)) }
                    .popover(isPresented: Binding(
                        get: { model.agentInfoPanel?.profile == member.profile },
                        set: { if !$0 { model.submit(.dismissAgentInfo) } }), arrowEdge: .bottom
                    ) { AgentInfoPopover(model: model) }
                    .accessibilityAddTraits(.isButton)
                    .contextMenu {
                        if !fixedCrew {
                            if isLead {
                                Button("담당 해제") { model.submit(.clearLead) }
                            } else {
                                Button("담당으로 지정") { model.submit(.assignLead(profile: member.profile)) }
                            }
                            Divider()
                            Button("프로젝트에서 빼기…", role: .destructive) {
                                model.submit(.showOverlay(.confirmRemoveMember(member.profile)))
                            }
                        }
                    }
            }
            if fixedCrew {
                Color.clear.accessibilityHidden(true)  // CrewFlow는 마지막 자식을 ＋ 칸에 놓는다. 내장 공간은 비워 둔다
            } else {
                crewManagerButton
            }
        }
        .padding(.bottom, 14)
    }

    /// 머리줄 둘째 줄: 관제실이면 헤드 안내, 아니면 설명과 담당.
    static func headerLine(_ project: Project) -> String {
        let lead = project.members.first { $0.profile == project.leadProfile }
        if project.kind == .head {
            return lead.map { "헤드 " + $0.displayNameOrProfile + " · 모든 게이트의 대화를 기억해요" }
                ?? "헤드가 지정되지 않았어요 · 지난 대화만 볼 수 있어요"
        }
        var line = project.description
        if let lead { line += (line.isEmpty ? "" : " · ") + "담당 " + lead.displayNameOrProfile }
        return line
    }

    /// 내장 공간(금융·관제실)의 구성원은 서버가 지정 역할을 따라 맞추므로 화면에서 고치지 않는다(계약 6절).
    static func hasFixedCrew(_ project: Project) -> Bool { project.kind.isBuiltIn }

    private var crewManagerButton: some View {
            Button { model.submit(.showCrewManager) } label: {
                Text("＋").font(.system(size: 16)).foregroundStyle(palette.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                    .contentShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.hejo(.row))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .help(CrewManagerText.title)
            .accessibilityLabel(CrewManagerText.plusAccessibilityName)
            .accessibilityIdentifier("crew.manage")
            .popover(isPresented: Binding(
                get: { model.crewManager != nil },
                set: { if !$0 { model.submit(.dismissCrewManager) } }), arrowEdge: .bottom
            ) { CrewManagerPopover(model: model) }
    }
}

/// `CrewFlowLayout`대로 카드와 마지막 ＋ 칸을 놓는 배치(마지막 자식이 ＋).
struct CrewFlow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? CenterMetrics.crewRowMinimum
        return CrewFlowLayout.frames(cardCount: max(0, subviews.count - 1), width: width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = CrewFlowLayout.frames(cardCount: max(0, subviews.count - 1), width: bounds.width)
        for (index, subview) in subviews.enumerated() {
            let frame = index < result.cards.count ? result.cards[index] : result.plus
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

/// 직원 카드: 작업 중이면 멈춘 초록 테두리, 허락·질문 대기면 호박 테두리, 오류면 빨강 테두리.
struct CrewCard: View {
    let member: Member
    let isLead: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        let emphasis = CrewEmphasis(member.status)
        HStack(spacing: 10) {
            AvatarView(profile: member.profile, name: member.displayNameOrProfile, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(member.displayNameOrProfile).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(RoleLabel.text(for: member.role) + (isLead ? " · 담당" : ""))
                    .font(.system(size: 11)).foregroundStyle(palette.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .background(palette.ink.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12).strokeBorder(border(emphasis), lineWidth: 1.5))
        .help(helpText(emphasis))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(member.displayNameOrProfile), \(RoleLabel.text(for: member.role)), \(member.status.rawValue)")
    }

    private func border(_ emphasis: CrewEmphasis) -> Color {
        switch emphasis {
        case .working: return palette.ok
        case .waiting: return palette.accent
        case .normal: return member.status == .delayed ? TerminalPalette.error : palette.line2
        }
    }

    private func helpText(_ emphasis: CrewEmphasis) -> String {
        switch member.status {
        case .boarding: return "작업 중"
        case .holding: return "허락 대기"
        case .paging: return "질문 대기"
        case .delayed: return "오류"
        case .standby: return "쉬는 중"
        }
    }
}

// MARK: 출발 안내판

/// 머리와 주제 행이 열 너비와 정렬을 공유한다. 칸은 FLIGHT·주제·STATUS 셋이다(ALERT 칸은 STATUS와 겹쳐 없앴다).
private struct BoardColumns<Flight: View, Subject: View, Status: View>: View {
    /// 편명과 상태는 고정하고 좁은 폭은 제목에서 흡수한다.
    var minimumSubject: CGFloat = CenterMetrics.topicColumnMinimum
    @ViewBuilder let flight: Flight
    @ViewBuilder let subject: Subject
    @ViewBuilder let status: Status

    var body: some View {
        HStack(spacing: CenterMetrics.columnSpacing) {
            flight.frame(width: CenterMetrics.flightColumn, alignment: .leading)
            subject.frame(minWidth: minimumSubject, maxWidth: .infinity, alignment: .leading)
            status.frame(width: CenterMetrics.statusColumn, alignment: .trailing)
        }
        .padding(.horizontal, CenterMetrics.boardRowPadding)
    }
}

/// 검은 출발 안내판: DEPARTURES, ALL·ACTIVE·DONE 필터, 편명(일반 글자)·상태 8칸 글자판, 일하는 줄의 비행기, 스크롤.
struct DeparturesBoard: View {
    #if DEBUG
    // 합성 스크롤 시험에서 화면 캡처 없이 제목의 실제 위치를 읽는다.
    var measureRow: ((String, CGFloat) -> Void)? = nil
    #endif
    let model: TerminalModel
    var alwaysShowsSearch = false
    @Environment(\.dynamicTypeSize) private var textSize
    private var taskLine: CGFloat { SubtaskBoard.lineHeight(textSize) }
    @Local private var front = false
    @Local private var folds: [String: SubtaskFold] = [:]
    @Local private var loadedFoldPage: GroupSource?
    @Local private var animatedFolds: Set<String> = []
    @Local private var scroll = TopicBoardScroll()
    @Local private var rowOrder = TopicRowOrder()
    @Environment(\.isEnabled) private var isEnabled
    @Local private var pendingDeletion: TopicDeleteConfirmation? = nil
    @Local private var windowVisible = false
    /// 옮길 묶음을 고르는 창의 대상.
    @Local private var moving: Moving?
    @Local private var listSize = CGSize.zero

    private struct Moving: Equatable {
        let ids: [String]
        var isBulk = false
    }

    private var flights: WaitingFlightStore { model.waitingFlights }

    /// 줄이 보일 수 있는 화면인가. 설정 같은 다른 화면이 덮으면 안내판은 내려가지 않고 막히기만 한다(`TerminalRootView`).
    private var screenVisible: Bool { windowVisible && isEnabled }

    var body: some View {
        let topics = model.boardTopics
        let arrangedTopics = rowOrder.arranged(topics)
        let ranks = arrangedTopics.map { rowOrder.rank(of: $0.id, now: rank($0)) }
        let first = ranks.min().flatMap { ranks.firstIndex(of: $0) }.map { arrangedTopics[$0].id }
        VStack(spacing: 0) {
            header
            TopicGroupShelf(model: model, alwaysShowsSearch: alwaysShowsSearch, firstTopicID: first)
            // 목록의 스크롤 영역이 위로 조금 겹치므로, 머리줄이 앞에 있어야 '모두 고르기' 단추가 온전히 눌린다.
            columns(isEmpty: topics.isEmpty).zIndex(1)
            list(topics: arrangedTopics, ranks: ranks)
            if let bulk = model.topicBulk { bulkBar(bulk, rows: topics) }
        }
        .padding(EdgeInsets(top: 12, leading: CenterMetrics.boardPadding, bottom: 4, trailing: CenterMetrics.boardPadding))
        .frame(maxHeight: .infinity)
        .background(TerminalPalette.boardBackground, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
        .foregroundStyle(TerminalPalette.boardText)
        .background(WindowVisibilityReader { windowVisible = $0 })
        .background(WindowVisibilityReader(requiresKey: true) { front = $0 })
        .onChange(of: FlightFeed(entries: topics.map(model.waitingEntry), screenVisible: screenVisible), initial: true) { _, feed in
            flights.follow(feed.entries, screenVisible: feed.screenVisible)
        }
        .onChange(of: model.canUseSubtaskBoard) { _, allowed in
            if !allowed {
                loadedFoldPage = nil
                setFolds([:], animate: false, topics: arrangedTopics)
            }
        }
        // 포인터를 움직이거나 누르는 동안에는 TopicRowOrder와 함께 자동 높이 변경을 보류한다.
        .onChange(of: rowOrder.held || !model.canUseSubtaskBoard ? nil :
                    TaskFeed(source: GroupSource(project: model.selectedProjectID, connection: model.pluginClient?.connectionID),
                             initialPageLoaded: model.topics.hasLoadedInitialPage,
                             active: screenVisible && model.eventStream == .live
                                && !model.subtaskBoard.isRecovering(model.selectedProjectID), topics: topics),
                  initial: true) { _, feed in
            if let feed { follow(feed, topics: arrangedTopics) }
            else { model.subtaskBoard.pause() }
        }
        .topicDeleteAlert($pendingDeletion)
        .task(id: GroupSource(project: model.selectedProjectID, connection: model.pluginClient?.connectionID)) { model.openTopicGroups() }
    }

    private struct GroupSource: Equatable {
        let project: String?
        let connection: UUID?
    }

    private func follow(_ feed: TaskFeed, topics: [Topic]) {
        guard model.canUseSubtaskBoard else { return }
        if !feed.active { model.subtaskBoard.pause() }
        let next = model.subtaskBoard.receive(feed.tasks, animate: feed.active, now: Date.timeIntervalSinceReferenceDate)
        let animate = loadedFoldPage == feed.source && feed.initialPageLoaded
        if feed.initialPageLoaded { loadedFoldPage = feed.source }
        setFolds(next, animate: animate, topics: topics)
    }

    private func setFolds(_ next: [String: SubtaskFold], animate: Bool, topics: [Topic]) {
        guard next != folds else { return }
        let anchor = scroll.firstTitle
        var above = anchor != nil
        var preserve = false
        var animated = Set<String>()
        for topic in topics {
            if topic.id == anchor { above = false }
            let oldHeight = folds[topic.id]?.height(line: taskLine) ?? 0
            let newHeight = next[topic.id]?.height(line: taskLine) ?? 0
            if oldHeight != newHeight {
                if above {
                    // 위쪽의 보이지 않는 부분은 즉시 배치하고 같은 차례에 스크롤을 보정한다.
                    preserve = true
                } else if animate, folds[topic.id] != nil {
                    animated.insert(topic.id)
                }
            }
        }
        if preserve, let anchor { scroll.preserve(anchor) }
        var transaction = Transaction()
        if #available(macOS 15.0, *), preserve { transaction.scrollContentOffsetAdjustmentBehavior = .disabled }
        withTransaction(transaction) {
            animatedFolds = animated
            folds = next
        }
    }

    private struct TaskFeed: Equatable {
        let source: GroupSource
        let initialPageLoaded: Bool
        let active: Bool
        let tasks: [String: TopicSubtasks?]

        init(source: GroupSource, initialPageLoaded: Bool, active: Bool, topics: [Topic]) {
            self.source = source
            self.initialPageLoaded = initialPageLoaded
            self.active = active
            tasks = Dictionary(uniqueKeysWithValues: topics.map { topic in
                (topic.id, SubtaskBoardMemory.eligible(topic) ? topic.subtasks : nil)
            })
        }
    }

    /// 비행 기억에 한 번에 넣을 값. 화면이 다시 보이면서 목록도 바뀌었을 때 둘이 따로 들어가지 않게 묶는다.
    private struct FlightFeed: Equatable {
        let entries: [WaitingFlightStore.Entry]
        let screenVisible: Bool
    }

    var header: some View {
        let counts = model.boardCounts
        return HStack(spacing: 8) {
            Text("DEPARTURES").font(.mono(12, .bold)).tracking(2.9).foregroundStyle(TerminalPalette.boardAmber)
                .lineLimit(1).fixedSize()
            Spacer()
            HStack(spacing: 4) {
                filterChip("ALL", counts?.all, .all)
                filterChip("ACTIVE", counts?.active, .active)
                filterChip("DONE", counts?.done, .done)
            }
        }
        .padding(.horizontal, 4).padding(.bottom, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
    }

    private func filterChip(_ title: String, _ count: Int?, _ filter: TopicFilter) -> some View {
        let selected = model.topicFilter == filter
        return Button { model.submit(.setFilter(filter)) } label: {
            Text(count.map { "\(title) \($0)" } ?? title)
                .font(.mono(10, .medium)).tracking(0.8)
                .lineLimit(1).fixedSize()
                .foregroundStyle(selected ? TerminalPalette.boardText : Color(hex: 0x8A8F98))
                .padding(.horizontal, 8).frame(height: 22)
                .background(selected ? Color(hex: 0x1B2028) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.hejo)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// 선택 모드를 켜는 단추(C7). FLIGHT 열 이름 앞의 작은 체크 동그라미라 머리줄 폭을 늘리지 않는다.
    /// 선택 모드에서는 줄 앞 체크 칸과 같은 자리라 '모두 고르기'와 짝이 맞는다.
    private func selectButton(isEmpty: Bool) -> some View {
        Button { model.submit(model.topicBulk == nil ? .startTopicBulk(checking: nil) : .endTopicBulk) } label: {
            Image(systemName: model.topicBulk == nil ? "checklist" : "xmark.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(model.topicBulk == nil ? TerminalPalette.boardAmber : TerminalPalette.boardDim)
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.hejo)
        .disabled(isEmpty && model.topicBulk == nil)
        .help(model.topicBulk == nil ? TopicBulkText.startMenuTitle : TopicBulkText.cancelTitle)
        .accessibilityLabel(model.topicBulk == nil ? TopicBulkText.startMenuTitle : TopicBulkText.cancelTitle)
    }

    /// 선택 모드의 아래 막대(C7): 고른 개수 · 전체 선택 · 취소, 그 아래 고정 · 옮기기 · 보관 · 삭제. 삭제는 확인 카드를 거친다.
    private func bulkBar(_ bulk: TopicBulk, rows: [Topic]) -> some View {
        let visible = rows.map(\.id)
        let allChecked = !visible.isEmpty && Set(visible).isSubset(of: bulk.checked)
        let chosen = rows.filter { bulk.isChecked($0.id) }
        let idle = bulk.busy || bulk.checked.isEmpty
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text(TopicBulkText.count(bulk.checked.count))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(TerminalPalette.boardAmber)
                    .lineLimit(1).fixedSize()
                Spacer(minLength: 4)
                if bulk.busy { ProgressView().controlSize(.small) }
                bulkButton(TopicBulkText.allTitle(allChecked: allChecked), disabled: bulk.busy || visible.isEmpty) {
                    model.submit(.toggleAllTopicsChecked)
                }
                bulkButton(TopicBulkText.cancelTitle, disabled: bulk.busy) { model.submit(.endTopicBulk) }
            }
            HStack(spacing: 8) {
                bulkButton(chosen.isEmpty || chosen.contains { $0.pinOrder == nil } ? TopicBulkText.pinTitle : TopicBulkText.unpinTitle, disabled: idle) {
                    Task { await model.pinCheckedTopics() }
                }
                if model.topicGroups.isSupported == true {
                    // 묶지 않는 주제(시크릿·고객)가 섞이면 서버가 모두 거절하므로 미리 막는다.
                    bulkButton(TopicBulkText.moveTitle, disabled: idle || chosen.contains { $0.membership == nil }) {
                        moving = Moving(ids: bulk.checked, isBulk: true)
                    }
                    .popover(isPresented: isMoving { $0.isBulk }, arrowEdge: .top) { movePopover }
                }
                Spacer(minLength: 4)
                bulkButton(TopicBulkText.archiveTitle, disabled: idle, filled: true) { model.submit(.archiveCheckedTopics) }
                bulkButton(TopicBulkText.deleteTitle, disabled: idle, danger: true) {
                    model.submit(.showOverlay(.confirmDeleteTopics(bulk.checked.count)))
                }
            }
        }
        .padding(.horizontal, 4).padding(.vertical, 8)
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
    }

    private func isMoving(_ match: @escaping (Moving) -> Bool) -> Binding<Bool> {
        Binding(get: { moving.map(match) ?? false }, set: { if !$0 { moving = nil } })
    }

    @ViewBuilder private var movePopover: some View {
        if let moving { TopicMovePopover(model: model, topicIDs: moving.ids) { self.moving = nil } }
    }

    private func bulkButton(
        _ title: String, disabled: Bool, filled: Bool = false, danger: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: filled ? .semibold : .regular))
                .lineLimit(1).fixedSize()
                .foregroundStyle(filled ? Color.black : danger ? TerminalPalette.error : TerminalPalette.boardText)
                .padding(.horizontal, 10).frame(height: 24)
                .background(filled ? TerminalPalette.boardAmber : Color(hex: 0x1B2028), in: RoundedRectangle(cornerRadius: 6))
                .opacity(disabled ? 0.4 : 1)
        }
        .buttonStyle(.hejo)
        .disabled(disabled)
    }

    /// 열 이름 한 칸의 글자(한 줄로 다 보인다. 칸보다 넓어도 잘리지 않고 옆 간격으로 넘친다).
    static func columnLabel(_ title: String) -> some View {
        Text(title).font(.mono(9, .medium)).tracking(1.4).lineLimit(1).fixedSize()
    }

    private func columns(isEmpty: Bool) -> some View {
        BoardColumns {
            HStack(spacing: 3) {
                selectButton(isEmpty: isEmpty)
                Self.columnLabel("FLIGHT")
            }
        } subject: {
            Self.columnLabel("주제")
        } status: {
            Self.columnLabel("STATUS")
        }
        .foregroundStyle(TerminalPalette.boardDim)
        .frame(height: 26)
    }

    private func rank(_ topic: Topic) -> Int { TopicOrder.rank(topic, unread: model.isTopicUnread(topic.id)) }

    /// 지금 볼 것, 고정, 나머지의 세 칸. 찾거나 고른 묶음 안에서도 같은 순서다. 고정한 줄은 내려도 위에 남는다.
    private func list(topics: [Topic], ranks: [Int]) -> some View {
        let state = model.topics
        let rows = Array(topics.enumerated())
        let parts = (0...2).map { part in rows.filter { ranks[$0.offset] == part } }
        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 0, pinnedViews: keepsPins(parts[1].map(\.element)) ? .sectionHeaders : []) {
                    if !parts[0].isEmpty {
                        nowTitle
                        ForEach(parts[0], id: \.element.id) { index, topic in
                            row(topic, at: index, rank: 0, count: topics.count)
                                .background(Self.nowFill, in: UnevenRoundedRectangle(
                                    bottomLeadingRadius: topic.id == parts[0].last?.element.id ? 8 : 0,
                                    bottomTrailingRadius: topic.id == parts[0].last?.element.id ? 8 : 0))
                        }
                    }
                    Section {
                        ForEach(parts[2], id: \.element.id) { index, topic in row(topic, at: index, rank: 2, count: topics.count) }
                        footer(state, isEmpty: topics.isEmpty)
                    } header: {
                        if !parts[1].isEmpty {
                            VStack(spacing: 0) {
                                ForEach(parts[1], id: \.element.id) { index, topic in row(topic, at: index, rank: 1, count: topics.count) }
                            }
                            .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.19)).frame(height: 1) }
                            .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.19)).frame(height: 1) }
                            // 위로 붙었을 때 스크롤 영역의 여백으로 지나가는 줄이 비치지 않게 바탕을 그만큼 넓힌다.
                            .background { TerminalPalette.boardBackground.padding([.top, .horizontal], -FlightPaths.overhang) }
                        }
                    }
                }
                .coordinateSpace(name: scroll.space)
                .overlay(alignment: .top) { TopicBoardScroll.Marker(position: scroll).frame(height: 0).allowsHitTesting(false) }
                .padding(.bottom, 16)
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { listSize = $0 }
            .protectTopicOrder(rowOrder, rows: topics, rank: rank)
            .onDisappear { rowOrder = TopicRowOrder() }
            .onChange(of: model.selectedProjectID) { _, _ in rowOrder = TopicRowOrder() }
            .onChange(of: model.topicFilter) { _, _ in rowOrder = TopicRowOrder() }
            .onChange(of: model.topicGroups.tab) { _, _ in rowOrder = TopicRowOrder() }
            .onChange(of: model.topicGroups.search) { _, _ in rowOrder = TopicRowOrder() }
            .onChange(of: model.instagramArrivalRevision) { _, _ in
                if !rowOrder.held, let first = topics.first { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
        // 줄 가장자리를 나는 비행기의 바깥 날개가 목록 끝에서 잘리지 않게 스크롤 영역만 넓힌다. 줄의 자리는 그대로다.
        .contentMargins([.top, .horizontal], FlightPaths.overhang, for: .scrollContent)
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        .padding([.top, .horizontal], -FlightPaths.overhang)
    }

    private static let nowFill = Color(hex: 0x9BB8DA, opacity: 0.055)

    /// 고정한 줄이 목록을 다 가릴 만큼 낮으면 함께 지나가게 둔다.
    private func keepsPins(_ pins: [Topic]) -> Bool {
        let height = pins.reduce(CGFloat.zero) { total, topic in
            total + FlightPaths.rowHeight + (folds[topic.id]?.height(line: taskLine) ?? 0)
        }
        return listSize.height == 0 || listSize.height >= height + TopicGroupMetrics.listRemainder
    }

    private var nowTitle: some View {
        Text(TopicGroupText.nowTitle).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(hex: 0xB2BFD0))
            .padding(.horizontal, CenterMetrics.boardRowPadding)
            .frame(maxWidth: .infinity, minHeight: TopicGroupMetrics.nowTitleHeight, maxHeight: TopicGroupMetrics.nowTitleHeight, alignment: .leading)
            .background(Self.nowFill, in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ topic: Topic, at index: Int, rank: Int, count: Int) -> some View {
        let space = scroll.space
        #if DEBUG
        let measuring = measureRow != nil
        #endif
        let target = model.deletionTarget(for: topic)
        let bulk = model.topicBulk
        let label = model.topicGroups.label(of: topic)
        let connection = model.pluginClient?.connectionID
        let source = GroupSource(project: topic.projectID, connection: connection)
        let showsSubtasks = model.canUseSubtaskBoard && loadedFoldPage == source
            && model.subtaskBoard.allows(topic.id) && SubtaskBoardMemory.eligible(topic)
        let showsInstructions = showsSubtasks && !model.subtaskBoard.isRecovering(topic.projectID)
        let inbox = showsInstructions ? model.subtaskBoard.inboxes[topic.id] : nil
        let canRead = showsInstructions && front && screenVisible && !rowOrder.held && model.eventStream == .live
            && bulk == nil && topic.id == model.selectedTopicID
        // F2: `Button`이라 접근성 `AXPress`로 눌린다(좌표 클릭 불필요). 라벨·선택 표시는 DepartureRow가 단다.
        // 선택 모드에서는 줄을 눌러도 대화를 열지 않고 고르기만 한다.
        return FlyingDepartureRow(
            model: model, topic: topic, entry: model.waitingEntry(topic),
            isSelected: bulk == nil ? topic.id == model.selectedTopicID : bulk!.isChecked(topic.id),
            flights: flights, screenVisible: screenVisible, group: label,
            isBright: rank < 2, taken: bulk == nil ? 0 : TopicGroupMetrics.checkWidth,
            fold: showsSubtasks ? folds[topic.id] : nil, animateFold: animatedFolds.contains(topic.id),
            instructions: InstructionDisplay(
                unread: inbox?.unread ?? [:], canRead: canRead,
                read: { id, notice in
                    guard canRead, model.canUseSubtaskBoard, model.pluginClient?.connectionID == connection,
                          model.selectedTopicID == topic.id, model.eventStream == .live,
                          !rowOrder.held, screenVisible, front else { return }
                    model.subtaskBoard.read(topic: topic.id, item: id, notice: notice,
                                            nextStart: Date.timeIntervalSinceReferenceDate)
                }, unreadCount: inbox?.unreadCount),
            toggle: {
                var next = folds
                next[topic.id] = model.subtaskBoard.toggle(topic.id)
                setFolds(next, animate: true, topics: rowOrder.arranged(model.boardTopics))
            }
        ) { departure in
            Button {
                model.submit(bulk == nil ? .selectTopic(topic.id) : .toggleTopicChecked(topic.id))
            } label: {
                HStack(spacing: 6) {
                    if let bulk {
                        Image(systemName: bulk.isChecked(topic.id) ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 15))
                            .foregroundStyle(bulk.isChecked(topic.id) ? TerminalPalette.boardAmber : TerminalPalette.boardDim)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                    }
                    departure.header
                        .onGeometryChange(for: TopicBoardScroll.Title.self) { geometry in
                            let viewport = geometry.bounds(of: .scrollView)
                            return .init(y: geometry.frame(in: .named(space)).minY,
                                         visible: viewport?.contains(CGPoint(x: 1, y: 1)) == true)
                        } action: { scroll.record(topic.id, title: $0) }
                        .onDisappear { scroll.remove(topic.id) }
                        #if DEBUG
                        .onGeometryChange(for: CGFloat?.self) { measuring ? $0.frame(in: .global).minY : nil } action: {
                            if let y = $0 { measureRow?(topic.id, y) }
                        }
                        #endif
                }
            }
            .buttonStyle(.hejo(.row))
            .modifier(TopicRowTools(
                isEnabled: bulk == nil, topic: topic, canMove: label != nil,
                pin: { Task { await model.setTopicPinned(topic, pinned: topic.pinOrder == nil) } },
                move: { moving = Moving(ids: [topic.id]) }))
            .popover(isPresented: isMoving { !$0.isBulk && $0.ids == [topic.id] }, arrowEdge: .trailing) { movePopover }
            .contextMenu {
                if bulk == nil {
                    TopicPinMenuItem(model: model, topic: topic)
                    TopicMoveMenu(model: model, topic: topic)
                }
                TopicDeleteMenuItem(target: target, pending: $pendingDeletion)
                if bulk == nil {
                    Button(TopicBulkText.startMenuTitle) { model.submit(.startTopicBulk(checking: topic.id)) }
                }
            }
        }
        .onAppear {
            // 골라 보이는 줄의 번호는 편명 페이지의 번호가 아니다. 그때는 묶음이 따로 끝까지 읽는다.
            if !model.topicGroups.isNarrowed, let anchor = TopicOrder.anchor(at: index, count: count, page: model.topics.items) {
                model.submit(.topicRowAppeared(anchor))
            }
        }
    }

    @ViewBuilder private func footer(_ state: ListState<Topic>, isEmpty: Bool) -> some View {
        if model.topicGroups.isNarrowed { narrowedFooter(isEmpty: isEmpty) } else if let failure = state.failure {
            RetryRow(message: "주제를 불러오지 못했어요 · \(failure.error.description)") { model.submit(.retryTopics) }.padding(.top, 8)
        } else if state.phase == .loadingInitial || state.phase == .loadingBelow {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(10)
        } else if isEmpty && state.hasLoadedInitialPage {
            Text(model.topicFilter == .all ? "아직 주제가 없어요 · OPEN" : "이 필터에 맞는 주제가 없어요")
                .font(.system(size: 12)).foregroundStyle(TerminalPalette.boardDim).frame(maxWidth: .infinity).padding(16)
        }
    }
}

extension DeparturesBoard {
    @ViewBuilder fileprivate func narrowedFooter(isEmpty: Bool) -> some View {
        let desk = model.topicGroups
        if let failure = desk.readFailure {
            RetryRow(message: "주제를 모두 읽지 못했어요 · \(failure)") { desk.retry() }.padding(.top, 8)
        } else if desk.isReading, !desk.isComplete {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("더 찾는 중").font(.system(size: 12)).foregroundStyle(TerminalPalette.boardDim)
            }
            .frame(maxWidth: .infinity).padding(10)
        } else if isEmpty {
            if desk.hasSearch, model.boardCounts?.all == 0 {
                emptyNote("일치하는 주제가 없어요", "검색 지우기") { desk.find("") }
            } else if model.topicFilter != .all {
                emptyNote("이 필터에 맞는 주제가 없어요", "필터 해제") { model.submit(.setFilter(.all)) }
            } else {
                emptyNote("이 묶음에 주제가 없어요", nil) {}
            }
        }
    }

    private func emptyNote(_ text: String, _ title: String?, action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Text(text).font(.system(size: 12)).foregroundStyle(TerminalPalette.boardDim)
            if let title { Button(title, action: action).buttonStyle(.hejo).font(.system(size: 12)).foregroundStyle(TerminalPalette.boardAmber) }
        }
        .frame(maxWidth: .infinity).padding(16)
    }
}

/// 안내판의 주제 줄: 스크롤 영역 안에 보이는지를 비행 기억에 알리고, 그 주제의 비행기·사진·상태 단어를 줄에 넘긴다.
private struct FlyingDepartureRow<Header: View>: View {
    let model: TerminalModel
    let topic: Topic
    let entry: WaitingFlightStore.Entry
    let isSelected: Bool
    let flights: WaitingFlightStore
    let screenVisible: Bool
    var group: TopicGroupLabel?
    var isBright = false
    var taken: CGFloat = 0
    let fold: SubtaskFold?
    let animateFold: Bool
    let instructions: InstructionDisplay
    let toggle: () -> Void
    @ViewBuilder let header: (DepartureRow) -> Header
    @Local private var inViewport = false

    var body: some View {
        let flight = flights.flights[topic.id]
        let departure = DepartureRow(
            topic: topic, isSelected: isSelected,
            hasUnreadReply: model.hasUnreadReply(topic.id),
            isInstagramUnread: model.isInstagramUnread(topic.id),
            status: flight?.status ?? entry.status,
            crew: (flight?.profiles ?? entry.profiles).map { .init(profile: $0, name: model.artifactPersonName($0)) },
            playing: flight?.playing, visible: screenVisible && inViewport,
            group: group, isBright: isBright, taken: taken, fold: fold, animateFold: animateFold, instructions: instructions
        )
        departure.panel(toggle: toggle) { header(departure) }
        .onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return false }
            return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { shown in
            inViewport = shown
            flights.setInViewport(topic.id, shown)
        }
        // 멀리 건너뛰어 스크롤하면 위치가 바뀌었다는 알림 없이 줄이 없어진다.
        .onAppear { flights.setInViewport(topic.id, inViewport) }
        .onDisappear { flights.setInViewport(topic.id, false) }
    }
}

struct DepartureRow: View {
    let topic: Topic
    let isSelected: Bool
    var hasUnreadReply = false
    var isInstagramUnread = false
    /// 글자판에 보일 상태. 없으면 주제의 값을 그대로 쓴다.
    var status: TopicStatus?
    /// 맡기고 기다리는 직원. 직접 하는 일은 비어 있다.
    var crew: [WaitingCrew.Person] = []
    var playing: WaitingFlightPlaying?
    var visible = true
    /// 화면 읽기와 도움말에 쓸 묶음. 묶지 않는 주제이거나 옛 서버이면 없다.
    var group: TopicGroupLabel?
    /// 지금 볼 것과 고정은 끝난 일이어도 제목을 흐리지 않는다.
    var isBright = false
    /// 줄 앞의 고르기 표시가 차지한 너비.
    var taken: CGFloat = 0
    var fold: SubtaskFold?
    var animateFold = true
    var instructions = InstructionDisplay()
    @Environment(\.dynamicTypeSize) private var textSize
    private var taskLine: CGFloat { SubtaskBoard.lineHeight(textSize) }
    @EffectiveReduceMotion private var reduceMotion

    private var shownStatus: TopicStatus { status ?? topic.boardStatus }

    private var presentation: BoardPresentation {
        BoardPresentation(status: shownStatus, hasUnreadReply: hasUnreadReply, isInstagramUnread: isInstagramUnread)
    }

    /// 접근성 라벨. 화면에서 ALERT 칸은 없앴지만 상태 설명(`display.alert`)은 읽어 준다.
    var blockKind: BoardDisplayKind? { topic.devLink == nil ? nil : presentation.kind }

    var rowLabel: String {
        let display = presentation
        let label = CustomerOriginText.accessibilityLabel("\(topic.flightCode) \(topic.title) \(display.kind.rawValue)", topic: topic)
        // 결과가 온 뒤 잠깐 남은 사진은 기다리는 것이 아니다.
        let waiting = topic.isDelegating && !crew.isEmpty
            ? ", " + crew.map(\.name).joined(separator: ", ") + "에게 맡기고 기다리는 중" : ""
        return label + ", " + display.alert + waiting + (hasUnreadReply || isInstagramUnread ? ", 읽지 않음" : "")
            + (topic.pinOrder == nil ? "" : ", " + TopicPinMark.label)
            + (topic.devLink == nil ? "" : ", 개발 토픽")
            + (group.map { ", 묶음 " + $0.name } ?? "")
    }

    var body: some View { panel(toggle: {}) { header } }

    var header: some View {
        let display = presentation
        let past = display.kind == .departed
        return BoardColumns(minimumSubject: fold == nil ? CenterMetrics.topicColumnMinimum - taken : 0) {
            // FLIGHT는 글자판이 아닌 일반 글자다.
            Text(BoardText.flightText(flightNo: topic.flightNo))
                .font(.mono(12, .medium))
                .lineLimit(1)
                .foregroundStyle(past ? TerminalPalette.boardDim : TerminalPalette.boardFlightInk)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) {
                    if topic.pinOrder != nil { TopicPinMark().padding(.trailing, fold == nil ? 0 : 17) }
                }
        } subject: {
            HStack(spacing: 6) {
                Color.clear.frame(width: 18, height: 18)
                    .overlay {
                        if let kind = blockKind {
                            DevelopmentBlocks(id: topic.id, kind: kind, visible: visible, reduce: reduceMotion)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(topic.title).font(.system(size: 13)).lineLimit(1)
                    if let fold, !fold.open {
                        Text(fold.summary)
                            .foregroundStyle(Color(hex: 0xA0A9AD))
                            .opacity(instructions.unread.isEmpty ? 1 : 0)
                            .overlay(alignment: .leading) {
                                if !instructions.unread.isEmpty {
                                    Text(instructions.summary).foregroundStyle(InstructionLight.ice)
                                }
                            }
                            .font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                .foregroundStyle(past && !isBright ? Color(hex: 0x6B7280) : TerminalPalette.boardText)
                if !crew.isEmpty {
                    let badge = WaitingCrew.Badge(status: shownStatus, scene: playing?.scene)
                    WaitingCrew(people: crew, badge: badge)
                        .anchorPreference(key: WaitingCrewAnchor.self, value: .bounds) { $0 }
                        // 답을 기다리는 비행기는 사진 바로 둘레를 돌므로 제목과 사이를 더 둔다.
                        .padding(.leading, badge == .asking ? 7 : 0)
                        .transition(.opacity)
                }
                if let origin = CustomerOriginText.badge(for: topic) { OriginBadge(text: origin, onBoard: true) }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: crew)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } status: {
            BoardStatusTiles(presentation: display)
        }
        .frame(height: 40)
        .contentShape(Rectangle())
        .help(group.map { "\(topic.title) · \($0.name)" } ?? topic.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(rowLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    func panel(toggle: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            content()
                .overlay(alignment: .leading) {
                    if let fold {
                        Button(action: toggle) {
                            Image(systemName: fold.open ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(TerminalPalette.boardGreen)
                                .frame(width: 18, height: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, taken + (topic.pinOrder == nil ? 49 : 53))
                        .accessibilityLabel("하위 작업 " + (fold.open ? "접기" : "펼치기"))
                        .accessibilityValue(fold.summary + (instructions.unread.isEmpty ? "" : ", " + instructions.summary))
                    }
                }
            SubtaskReveal(tasks: fold?.tasks, visible: visible, instructions: instructions,
                          line: taskLine, height: fold?.height(line: taskLine) ?? 0)
        }
        .background(isSelected ? TerminalPalette.boardAmber.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .leading) {
            if isSelected {
                UnevenRoundedRectangle(bottomTrailingRadius: 2, topTrailingRadius: 2)
                    .fill(TerminalPalette.boardAmber).frame(width: 3).padding(.vertical, 10).offset(x: -12)
            }
        }
        .overlayPreferenceValue(WaitingCrewAnchor.self) { crewBounds in
            if let playing {
                GeometryReader { proxy in
                    WaitingFlightLayer(playing: playing, anchorX: crewBounds.map { proxy[$0].midX }, visible: visible)
                }
                .allowsHitTesting(false)
            }
        }
        .animation(animateFold && !reduceMotion && visible ? .easeInOut(duration: 0.32) : nil, value: fold?.height(line: taskLine))
    }
}


/// 직원 정보 팝오버(C8): 이름·역할·상태, 이 주제의 모델·추론·허용, 켜진 도구·스킬, 연결이 필요한 도구.
struct AgentInfoPopover: View {
    let model: TerminalModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let summary = model.agentInfoSummary, let panel = model.agentInfoPanel {
                Text(summary.name).font(.system(size: 14, weight: .bold))
                Text(summary.role + " · " + summary.status).font(.system(size: 11)).foregroundStyle(.secondary)
                Divider()
                row("모델", summary.model)
                row("추론", summary.reasoning)
                row("허용", summary.permission)
                if !summary.workspacePath.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("작업 폴더").font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(summary.workspacePath).font(.mono(11)).textSelection(.enabled).lineLimit(2).truncationMode(.head)
                    }
                }
                switch panel.phase {
                case .loading:
                    ProgressView().controlSize(.small)
                case .failed(let message):
                    Text(message).font(.system(size: 11)).foregroundStyle(TerminalPalette.error)
                case .loaded:
                    Divider()
                    list("켜진 도구", summary.enabledToolsets)
                    list("켜진 스킬", summary.enabledSkills)
                    if !summary.needsConnection.isEmpty {
                        Text("연결 필요: " + summary.needsConnection.joined(separator: ", "))
                            .font(.system(size: 11)).foregroundStyle(TerminalPalette.error)
                    }
                }
            }
        }
        .padding(12).frame(width: 260, alignment: .leading)
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack { Text(key).foregroundStyle(.secondary); Spacer(); Text(value).fontWeight(.medium) }.font(.system(size: 12))
    }

    @ViewBuilder private func list(_ title: String, _ values: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(values.isEmpty ? "없음" : values.joined(separator: ", ")).font(.system(size: 12))
        }
    }
}
