// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 왼쪽 GATES: (맨 위 관제실 칸,) 프로젝트 박스(직원 사진과 글 3줄), 스크롤, 새 프로젝트. 목록은 `PageLoader`로 스크롤에 맞춰 이어 불러온다.
/// 고정한 프로젝트(최대 3개)가 맨 위에 고정한 순서대로 오고, 고정한 것끼리만 끌어다 놓아 순서를 바꾼다.
struct GatesView: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var windowVisible = false

    var body: some View {
        VStack(spacing: 0) {
            // 관제실 칸은 스크롤 밖 맨 위에 고정한다(작업 head-control-room). 숨기면 GATES가 원래 자리로 올라간다.
            if model.controlRoomVisible {
                ControlRoomBox(model: model).padding(.bottom, 12)
            }
            header
            if model.projectSearch.isActive {
                TextField("불러온 프로젝트에서 찾기", text: Binding(
                    get: { model.projectSearch.query },
                    set: { model.setProjectSearch(active: true, query: $0) }))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .padding(.bottom, 6)
            }
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 8) {
                    ForEach(model.visibleProjects) { project in
                        // 게이트 번호는 고정·순서와 무관하게 서버 목록 순번이다.
                        let position = model.gatePosition(of: project.id)
                        let pinned = model.isProjectPinned(project.id)
                        // F2: `Button`이라 접근성 `AXPress`로 눌린다(좌표 클릭 불필요). 라벨·선택 표시는 GateBox가 단다.
                        Button { model.submit(.selectProject(project.id)) } label: {
                            GateBox(
                                project: project, position: position, isCurrent: project.id == model.selectedProjectID, isPinned: pinned,
                                hasUnread: model.hasUnread(projectID: project.id), unreadAuthors: model.unreadAuthors(projectID: project.id),
                                isOnScreen: windowVisible)
                        }
                        .buttonStyle(.hejo(.row))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .modifier(PinnedReorder(model: model, projectID: project.id, isPinned: pinned))
                        .onAppear { model.submit(.projectRowAppeared(project.id)) }
                        .contextMenu {
                            pinMenu(project.id, pinned: pinned)
                            Divider()
                            Button("Finder에서 보기") { model.submit(.revealWorkspace(projectID: project.id)) }
                                .disabled(!model.isServerLocal || project.workspacePath.isEmpty)
                                .help(model.isServerLocal ? "작업 폴더를 Finder에서 보여 줘요" : WorkspaceText.revealDisabledHelp)
                            Button("경로 복사") { model.submit(.copyWorkspacePath(projectID: project.id)) }
                                .disabled(project.workspacePath.isEmpty)
                            Button("작업 폴더 바꾸기…") { model.submit(.showOverlay(.changeWorkspace(project.id))) }
                            Button("고객 채널…") { model.submit(.showOverlay(.customerChannel(project.id))) }
                            Divider()
                            Button("이름 바꾸기…") { model.submit(.showOverlay(.renameProject(project.id))) }
                            Button("삭제…", role: .destructive) { model.submit(.showOverlay(.confirmDeleteProject(project.id))) }
                        }
                    }
                    listFooter
                }
                .padding(.vertical, 4)
                .padding(.trailing, 4)
                .padding(.bottom, 16)
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            // 가운데의 `+ New Topic`과 같은 높이·모서리·글자이고, 아래 여백을 가운데 카드 아래 여백과 맞춰 위·아래 가장자리가 같은 높이에 온다.
            DashedButton(title: DashedButton.newProjectTitle) { model.submit(.showOverlay(.newProject)) }
                .padding(.top, 8)
                .padding(.bottom, CenterMetrics.cardBottomPadding)
        }
        .padding(.top, 0)
        .background(WindowVisibilityReader { windowVisible = $0 })
        .environment(\.agentPhotoClient, model.pluginClient)
    }

    private var header: some View {
        HStack {
            Text("GATES").font(.mono(11, .medium)).tracking(1.3).foregroundStyle(palette.dim)
            Spacer()
            Button { model.submit(.setProjectSearch(active: !model.projectSearch.isActive, query: "")) } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.dim)
            }
            .buttonStyle(.hejo)
            .help("불러온 프로젝트에서 이름으로 찾기")
        }
        .frame(height: 28)
        .padding(.horizontal, 4)
    }

    /// 고정·고정 해제·위로/아래로 이동(문맥 메뉴). 3개가 차 있으면 `고정`은 비활성이고 이유를 한 줄 더 보인다.
    @ViewBuilder private func pinMenu(_ id: String, pinned: Bool) -> some View {
        if pinned {
            Button(ProjectPins.unpinTitle) { model.submit(.unpinProject(id)) }
            Button(ProjectPins.moveUpTitle) { model.submit(.movePinnedProject(id: id, offset: -1)) }
                .disabled(!model.canMovePinnedProject(id, by: -1))
            Button(ProjectPins.moveDownTitle) { model.submit(.movePinnedProject(id: id, offset: 1)) }
                .disabled(!model.canMovePinnedProject(id, by: 1))
        } else if model.canPinProject(id) {
            Button(ProjectPins.pinTitle) { model.submit(.pinProject(id)) }
        } else {
            Button(ProjectPins.pinTitle) {}.disabled(true).help(ProjectPins.limitNotice)
            Text(ProjectPins.limitNotice)
        }
    }

    /// 목록 끝: 불러오는 중이거나, 실패했으면 이미 보인 내용을 두고 그 자리에 재시도.
    @ViewBuilder private var listFooter: some View {
        let state = model.projects
        if let failure = state.failure {
            RetryRow(message: "프로젝트를 불러오지 못했어요 · \(failure.error.description)") { model.submit(.retryProjects) }
        } else if state.phase == .loadingInitial || state.phase == .loadingBelow {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8)
        } else if state.items.isEmpty && state.hasLoadedInitialPage {
            Text("프로젝트가 없어요. 새 프로젝트를 만들어 보세요.")
                .font(.system(size: 12)).foregroundStyle(palette.dim).padding(8)
        }
    }
}

/// 프로젝트 박스: 왼쪽에 겹친 직원 사진, 오른쪽에 세 줄(게이트 번호와 주제 수, 이름, 상태 글자판).
/// 일하거나 답을 기다리거나 오류인 직원 사진에 고리가 붙고, 새 답이 오면 도착 장면을 한 번 보인 뒤 읽을 때까지 옅은 물결만 낸다.
struct GateBox: View {
    static let height: CGFloat = 72

    let project: Project
    let position: Int
    let isCurrent: Bool
    var isPinned = false
    /// 이 프로젝트의 주제 중 안 읽은 직원 답이나 인스타 메시지가 있는가.
    var hasUnread = false
    /// 안 읽은 답을 쓴 직원의 프로필. 앱이 모르면 비어 있고, 그때는 칸 테두리가 도착을 알린다.
    var unreadAuthors: Set<String> = []
    /// 이 칸이 든 창이 보이는가. 보이지 않으면 멈춘 모습만 그린다.
    var isOnScreen = false
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @EffectiveReduceMotion private var reduceMotion
    @Local private var appeared = false
    @Local private var tracker = GateArrivalTracker()

    private var gate: GatePresentation { GatePresentation(status: project.status, hasUnread: hasUnread) }
    private var crew: [Member] { GateCrew.ordered(project.members) }

    var body: some View {
        let gate = gate
        let crew = crew
        // 다른 화면이 덮으면 이 칸은 내려가지 않고 `disabled`만 된다.
        let moves = isOnScreen && appeared && isEnabled && !reduceMotion
        // 도착으로 바뀐 첫 그림부터 장면의 처음 모습이 되도록, 상태에 담기 전의 값을 그대로 쓴다.
        let arrival = tracker.updated(gate: gate, moves: moves, now: .now)
        // 지금 보는 칸은 호박 테두리를 지키고, 도착은 사진과 글자판으로만 알린다.
        let mark = isCurrent && gate.isArrived ? nil : GateMark(gate)
        let authorShown = crew.prefix(GateCrew.shownCount).contains { unreadAuthors.contains($0.profile) }
        HStack(spacing: 8) {
            if !crew.isEmpty {
                GateCrewPhotos(crew: crew, gate: gate, unreadAuthors: unreadAuthors, moves: moves, arrivalStart: arrival.start)
            }
            VStack(alignment: .leading, spacing: 0) {
                GateHeadline(code: TerminalFormat.gateCode(position: position), topicCount: project.topicCount,
                             isPinned: isPinned, isCurrent: isCurrent)
                Text(project.name)
                    .font(.system(size: 14.5, weight: GateMark(gate) == nil ? .medium : .semibold))
                    .foregroundStyle(palette.ink.opacity(GateMark(gate) == nil ? 0.72 : 1))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    // 급한 상태는 글자판을 그대로 두고, 새 답이 있음을 글자판 바로 왼쪽 점으로 알린다.
                    if gate.showsUnreadDot {
                        Circle().fill(GatePresentation.unreadInk).frame(width: 7, height: 7)
                    }
                    tiles(gate, arrival: arrival)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 11).padding(.trailing, 8)
        .frame(height: Self.height)
        .background {
            if let mark {
                RadialGradient(colors: [mark.color(isDark: palette.isDark).opacity(0.22), .clear],
                               center: UnitPoint(x: 0.15, y: 0.5), startRadius: 0, endRadius: 110)
            }
        }
        .overlay { if mark == .arrived { sweep(from: arrival.start) } }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .roomBox(highlighted: isCurrent)
        .overlay {
            if !isCurrent, let mark { border(mark, signals: !authorShown, arrivalStart: arrival.start) }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onAppear { appeared = true }
        .onDisappear { appeared = false }
        .onChange(of: arrival, initial: true) { _, arrival in tracker = arrival }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    var accessibilityText: String {
        "\(project.name)" + (isPinned ? ", \(ProjectPins.pinnedHelp)" : "")
            + (crew.first.map { ", 직원 \($0.displayNameOrProfile)" } ?? "")
            + ", 주제 \(project.topicCount), \(project.status.rawValue)" + (gate.hasUnread ? ", 읽지 않은 답" : "")
    }

    /// 상태 글자판. 도착 장면에서는 앞 단어에서 한 칸씩 넘어간다.
    private func tiles(_ gate: GatePresentation, arrival: GateArrivalTracker) -> some View {
        let clock = GateClock.arrival(arrival.previous == nil ? nil : arrival.start, until: GateArrival.sceneEnd)
        return TimelineView(clock) { tick in
            let elapsed = clock.elapsed(at: tick.date)
            HStack(spacing: 1) {
                ForEach(0..<BoardText.statusCellCount, id: \.self) { index in
                    let flipped = elapsed.map { GateArrival.isFlipped(cell: index, at: $0) } ?? true
                    let shown = flipped ? gate : arrival.previous ?? gate
                    FlapTiles(cells: [BoardText.statusCells(shown.word)[index]], ink: shown.ink,
                              size: CGSize(width: 10, height: 16), fontSize: 9)
                }
            }
        }
    }

    /// 도착할 때 칸을 한 번 지나가는 빛.
    private func sweep(from start: Date?) -> some View {
        let clock = GateClock.arrival(start, until: GateArrival.sceneEnd)
        return TimelineView(clock) { tick in
            GeometryReader { proxy in
                if let elapsed = clock.elapsed(at: tick.date), let position = GateArrival.sweep(at: elapsed) {
                    let width = proxy.size.width * 0.45
                    LinearGradient(colors: [.clear, GateMark.arrived.color(isDark: palette.isDark).opacity(0.42), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: width)
                        .offset(x: -width + (proxy.size.width + width) * position)
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// 상태 색 테두리. 답한 직원의 사진이 보이지 않으면(`signals`) 도착의 닫힘과 물결을 사진 고리 대신 여기에 보인다.
    private func border(_ mark: GateMark, signals: Bool, arrivalStart: Date?) -> some View {
        let color = mark.color(isDark: palette.isDark)
        let clock = GateClock.arrival(signals ? arrivalStart : nil, until: GateArrival.sceneEnd, ripples: true)
        return TimelineView(clock) { tick in
            let elapsed = clock.elapsed(at: tick.date)
            ZStack {
                RoundedRectangle(cornerRadius: 12).inset(by: 0.75)
                    .trim(from: 0, to: elapsed.map(GateArrival.closed) ?? 1)
                    .stroke(mark == .arrived ? color : color.opacity(0.55), lineWidth: 1.5)
                if let ripple = elapsed.flatMap(GateArrival.ripple) {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.5 * (1 - ripple)), lineWidth: 1.5 + 6 * ripple)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// 박스의 첫 줄. 자리가 모자라면 `보는 중`이 기호로, 그다음 `주제 N`이 숫자로 줄고, 그래도 모자라면 주제 수를 뺀다. 게이트 번호는 줄지 않는다.
struct GateHeadline: View {
    /// 자리에 맞춰 고르는 모양. 앞의 것이 들어가지 않으면 다음 것을 쓴다.
    enum Fit: Int, CaseIterable { case full, symbol, number, code }

    let code: String
    let topicCount: Int
    let isPinned: Bool
    let isCurrent: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Fit.allCases, id: \.self) { line($0).preference(key: GateHeadlineFit.self, value: $0) }
        }
        .frame(height: 13)
    }

    private func line(_ fit: Fit) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                Text(code).foregroundStyle(isCurrent ? palette.accent : palette.dim)
                if fit != .code {
                    Text(fit == .number ? " · \(topicCount)" : " · 주제 \(topicCount)").foregroundStyle(palette.dim)
                }
            }
            .font(.mono(10, .semibold))
            Spacer(minLength: 0)
            if isPinned {
                Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(palette.accent)
                    .rotationEffect(.degrees(45)).help(ProjectPins.pinnedHelp)
            }
            if isCurrent {
                if fit == .full {
                    Text("보는 중").font(.system(size: 10)).foregroundStyle(palette.accent)
                } else {
                    Image(systemName: "eye.fill").font(.system(size: 9)).foregroundStyle(palette.accent).help("보는 중")
                }
            }
        }
        .lineLimit(1)
    }
}

/// 첫 줄이 고른 모양. 실제 칸 폭에서 무엇이 줄었는지 시험이 읽는다.
struct GateHeadlineFit: PreferenceKey {
    static let defaultValue: GateHeadline.Fit? = nil
    static func reduce(value: inout GateHeadline.Fit?, nextValue: () -> GateHeadline.Fit?) { value = value ?? nextValue() }
}

/// 앞사람일수록 크게 겹쳐 놓은 직원 사진. 넘치는 직원은 폭을 늘리지 않는 `+N`으로 센다.
private struct GateCrewPhotos: View {
    /// 앞에서부터의 지름과 앞 사진에 겹치는 폭.
    private static let photos: [(size: CGFloat, overlap: CGFloat)] = [(42, 0), (32, 11), (25, 9)]

    let crew: [Member]
    let gate: GatePresentation
    let unreadAuthors: Set<String>
    let moves: Bool
    let arrivalStart: Date?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(crew.prefix(GateCrew.shownCount).enumerated()), id: \.element.id) { index, member in
                photo(member, size: Self.photos[index].size)
                    .padding(.leading, -Self.photos[index].overlap)
                    .zIndex(-Double(index))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if crew.count > GateCrew.shownCount { more.offset(x: 5, y: 3) }
        }
    }

    private func photo(_ member: Member, size: CGFloat) -> some View {
        let mark = GateCrew.mark(for: member, gate: gate, unreadAuthors: unreadAuthors)
        let resting = GateMark(gate) == nil
        let clock: GateClock = switch mark {
        case nil: .still
        case .arrived: .arrival(arrivalStart, until: GateArrival.sceneEnd, ripples: true)
        default: moves ? .running : .still
        }
        return TimelineView(clock) { tick in
            let elapsed = clock.elapsed(at: tick.date)
            AvatarView(profile: member.profile, name: member.displayNameOrProfile, size: size)
                .saturation(resting ? 0.5 : 1)
                .colorMultiply(Color(white: resting && palette.isDark ? 0.82 : 1))
                .background { Circle().fill(palette.room).background(palette.background, in: Circle()).padding(-2) }
                .overlay {
                    if let mark {
                        GatePhotoRing(mark: mark, color: mark.color(isDark: palette.isDark), elapsed: elapsed).padding(-3.5)
                    }
                }
                .scaleEffect(mark == .arrived ? elapsed.map(GateArrival.hop) ?? 1 : 1)
        }
    }

    private var more: some View {
        let mark = GateCrew.hiddenMark(crew.dropFirst(GateCrew.shownCount), gate: gate, unreadAuthors: unreadAuthors)
        let neutral = Color(hex: palette.isDark ? 0x2B3A55 : 0xD9DEE6)
        return Text("+\(crew.count - GateCrew.shownCount)")
            .font(.mono(9.5, .bold))
            .foregroundStyle(mark == nil ? palette.ink : palette.isDark ? TerminalPalette.amberInk : .white)
            .padding(.horizontal, 3)
            .frame(minWidth: 17, minHeight: 15, maxHeight: 15)
            .background(mark?.color(isDark: palette.isDark) ?? neutral, in: Capsule())
            .background { Capsule().fill(palette.room).background(palette.background, in: Capsule()).padding(-2) }
            .fixedSize()
    }
}

/// 사진 둘레의 고리. 작업 중이면 돌고, 내 답 필요와 오류는 숨 쉬듯 밝아졌다 어두워지고, 새 답은 한 바퀴 닫힌 뒤 물결을 낸다.
/// `elapsed`가 없으면 멈춘 온전한 고리다.
private struct GatePhotoRing: View {
    private static let width: CGFloat = 2.5

    let mark: GateMark
    let color: Color
    let elapsed: TimeInterval?

    var body: some View {
        if let elapsed {
            switch mark {
            case .working:
                Circle()
                    .strokeBorder(AngularGradient(
                        stops: [.init(color: color.opacity(0), location: 0.15), .init(color: color, location: 1)], center: .center),
                        lineWidth: Self.width)
                    .rotationEffect(.degrees(elapsed.truncatingRemainder(dividingBy: 1.8) / 1.8 * 360 - 90))
            case .waiting: ring.opacity(breath(elapsed, period: 1.5))
            case .error: ring.opacity(breath(elapsed, period: 0.9))
            case .arrived:
                Circle().inset(by: Self.width / 2)
                    .trim(from: 0, to: GateArrival.closed(at: elapsed))
                    .stroke(color, lineWidth: Self.width)
                    .rotationEffect(.degrees(-90))
                    .overlay {
                        if let ripple = GateArrival.ripple(at: elapsed) {
                            Circle().strokeBorder(color, lineWidth: 2).scaleEffect(1 + 0.45 * ripple).opacity(0.7 * (1 - ripple))
                        }
                    }
            }
        } else {
            ring
        }
    }

    private var ring: some View { Circle().strokeBorder(color, lineWidth: Self.width) }

    private func breath(_ elapsed: TimeInterval, period: TimeInterval) -> Double {
        0.675 + 0.325 * cos(elapsed / period * 2 * .pi)
    }
}

/// 박스의 움직임마다 다음 그림의 시각을 내는 시계. 멈춘 모습은 한 번만 그리고, 도착 장면은 물결이 쉬는 동안 그리지 않는다.
enum GateClock: TimelineSchedule, Equatable {
    case still
    /// 일하거나 답을 기다리는 동안 쉬지 않고 움직이는 고리.
    case running
    /// `start`부터 `end`초까지의 장면. `ripples`면 그 뒤로 물결이 퍼지는 동안만 더 그린다.
    case scene(start: Date, end: TimeInterval, ripples: Bool)

    static func arrival(_ start: Date?, until end: TimeInterval, ripples: Bool = false) -> GateClock {
        start.map { .scene(start: $0, end: end, ripples: ripples) } ?? .still
    }

    func entries(from startDate: Date, mode: Mode) -> some Sequence<Date> {
        sequence(first: startDate) { next(after: $0) }
    }

    func next(after date: Date) -> Date? {
        let step = 1.0 / 30
        switch self {
        case .still: return nil
        case .running: return date.addingTimeInterval(step)
        case let .scene(start, end, ripples):
            let elapsed = date.timeIntervalSince(start)
            if elapsed < end { return date.addingTimeInterval(step / 2) }
            guard ripples else { return nil }
            if elapsed < GateArrival.calmStart { return start.addingTimeInterval(GateArrival.calmStart) }
            let phase = (elapsed - GateArrival.calmStart).truncatingRemainder(dividingBy: GateArrival.calmPeriod)
            return date.addingTimeInterval(phase < GateArrival.rippleDuration ? step : max(step, GateArrival.calmPeriod - phase))
        }
    }

    /// 움직임이 시작된 뒤의 초. 멈춘 모습이면 없다.
    func elapsed(at date: Date) -> TimeInterval? {
        switch self {
        case .still: return nil
        case .running: return date.timeIntervalSinceReferenceDate
        case let .scene(start, _, _): return date.timeIntervalSince(start)
        }
    }
}

/// 고리·테두리·`+N`의 색. 밝은 화면에서는 종이 바탕에 묻히지 않게 더 진한 값을 쓴다(글자판 색은 두 화면이 같다).
extension GateMark {
    func color(isDark: Bool) -> Color {
        switch self {
        case .waiting: isDark ? TerminalPalette.boardAmber : Color(hex: 0x9A6400)
        case .error: isDark ? TerminalPalette.error : Color(hex: 0xB3261E)
        case .working: isDark ? TerminalPalette.boardGreen : Color(hex: 0x1A7A50)
        case .arrived: isDark ? TerminalPalette.boardBlue : Color(hex: 0x2F6FB5)
        }
    }
}

/// 프로젝트 박스 글자판·점의 색. ARRIVED와 안 읽음 점은 안내판의 ARRIVED와 같은 파랑이다.
extension GatePresentation {
    var ink: Color { isArrived ? TerminalPalette.boardBlue : TerminalPalette.tileInk(StatusTone(status)) }

    static var unreadInk: Color { TerminalPalette.boardBlue }
}

/// 고정한 프로젝트끼리 끌어다 놓아 순서를 바꾼다. 고정되지 않은 박스는 끌 수도, 놓을 수도 없다(순서가 바뀌지 않는다).
private struct PinnedReorder: ViewModifier {
    let model: TerminalModel
    let projectID: String
    let isPinned: Bool

    func body(content: Content) -> some View {
        if isPinned {
            content
                .draggable(ProjectPins.dragPayload(projectID))
                .dropDestination(for: String.self) { items, _ in
                    guard let dragged = items.first.flatMap(ProjectPins.projectID(fromDragPayload:)), dragged != projectID,
                          model.isProjectPinned(dragged) else { return false }
                    model.submit(.dropPinnedProject(id: dragged, onto: projectID))
                    return true
                }
        } else {
            content
        }
    }
}

/// 이미 보인 내용 옆에 놓는 재시도 줄(자동 재시도는 하지 않는다).
struct RetryRow: View {
    let message: String
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(TerminalPalette.error)
            Text(message).font(.system(size: 11)).foregroundStyle(palette.dim).lineLimit(2)
            Spacer(minLength: 0)
            Button("재시도", action: action).font(.system(size: 11, weight: .semibold))
        }
        .padding(8)
        .roomBox(radius: 10)
    }
}
