import AppKit
import SwiftUI

/// 묶은 기록도 원래 대화 줄을 기준으로 자른다. 한 줄이 한도를 넘어도 그 줄은 통째로 보여 준다.
enum StudioHistoryPage {
    static func start<Entry>(in rows: [Entry], before end: Int, row: KeyPath<Entry, StudioChatRow>,
                             limit: Int = 16) -> Int {
        var start = end
        var remaining = 32_000
        while start > 0, end - start < limit {
            let size = characters(rows[start - 1][keyPath: row])
            if start < end && size > remaining { break }
            remaining -= size
            start -= 1
        }
        return start
    }

    private static func characters(_ row: StudioChatRow) -> Int {
        switch row {
        case .lead(_, _, let text), .message(_, _, let text), .paseo(_, _, let text),
             .event(_, _, let text), .fromPaseoApp(_, let text), .fromLead(_, let text),
             .instruction(_, let text), .reasoning(_, let text): text.count
        case .relay(let item): item.summary.count
        case .tools(_, let lines): lines.reduce(0) { $0 + $1.name.count }
        case .photos, .card: 0
        }
    }
}

/// 목록 밖의 단추는 목적지만 전달한다. 위치를 기억하고 이동하는 곳은 HistoryViewport 하나다.
@MainActor @Observable final class StudioHistoryNavigation {
    enum Target: Equatable { case latest, row(Int) }
    var target: Target?
    fileprivate(set) var away = false
}

/// 팀장 대화는 최근 한 묶음을 실제 높이로 배치한다. 세션 탭의 도구 행은 계속 지연 배치한다.
/// 주제·탭이 바뀌면 이 뷰의 id도 바꿔 이전 화면의 스크롤 위치를 버린다.
/// 창을 닫거나 읽기 권한이 바뀌면 버린다. 본문이나 뷰는 보관하지 않는다.
@MainActor final class StudioReadingPositions {
    final class Position {
        var row: (id: Int, top: CGFloat)?
        var firstID: Int?
        var offset: CGFloat?
    }

    private struct Key: Hashable {
        let job: String
        let tab: String?
    }
    private var generation: UUID?
    private var positions: [Key: Position] = [:]

    func position(generation: UUID, job: String?, tab: String?) -> Position? {
        if generation != self.generation {
            positions.removeAll()
            self.generation = generation
        }
        guard let job else { return nil }
        let key = Key(job: job, tab: tab)
        if let existing = positions[key] { return existing }
        let value = Position()
        positions[key] = value
        return value
    }
}

struct StudioHistoryScroll<Entry: Identifiable, Content: View>: View where Entry.ID == Int {
    let rows: [Entry]
    let row: KeyPath<Entry, StudioChatRow>
    let paged: Bool
    let growth: String
    var pageLimit = 16
    var spacing: CGFloat = 10
    var navigation: StudioHistoryNavigation? = nil
    var position: StudioReadingPositions.Position? = nil
    @ViewBuilder let content: (ArraySlice<Entry>) -> Content

    @Local private var viewport = HistoryViewport()
    @Local private var firstID: Int? = nil
    @Local private var more: Int? = nil
    @Local private var sessionFollow = ListFollow()
    @Local private var restored = false

    var body: some View {
        if paged {
            history
        } else {
            // 세션 탭은 보이는 행만 만들어지므로 원래 목록의 따라가기를 쓴다.
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        content(rows[...])
                        end
                    }
                    .padding(14)
                    .background(ListFollowAnchor(follow: sessionFollow))
                }
                .onChange(of: growth, initial: true) { previous, signature in
                    if !restored, position?.offset != nil { return }
                    if !signature.isEmpty, previous == signature || !sessionFollow.isAway {
                        proxy.scrollTo("studio-end", anchor: .bottom)
                    }
                }
                .task(id: growth.isEmpty) {
                    await Task.yield()
                    guard !Task.isCancelled, !growth.isEmpty, !restored else { return }
                    restored = true
                    if let offset = position?.offset,
                       let scroll = sessionFollow.anchor?.enclosingScrollView {
                        scroll.layoutSubtreeIfNeeded()
                        let clip = scroll.contentView
                        let end = max(0, (clip.documentView?.frame.height ?? 0) - clip.bounds.height)
                        clip.scroll(to: NSPoint(x: 0, y: min(end, max(0, offset))))
                        scroll.reflectScrolledClipView(clip)
                        sessionFollow.isAway = true
                    } else {
                        sessionFollow.isAway = false
                    }
                    sessionFollow.start()
                    sessionFollow.scrollToBottom()
                }
                .onDisappear {
                    if restored, let clip = sessionFollow.anchor?.enclosingScrollView?.contentView {
                        position?.offset = sessionFollow.isAway ? clip.bounds.minY : nil
                    }
                    NotificationCenter.default.removeObserver(sessionFollow)
                    restored = false
                }
            }
        }
    }

    private var history: some View {
        let recent = StudioHistoryPage.start(in: rows, before: rows.count, row: row, limit: pageLimit)
        let saved = restored ? nil : position?.row
        let index = saved.flatMap { mark in rows.firstIndex { $0.id == mark.id } }
        let savedFirst = index == nil ? nil : position?.firstID
        let start = (firstID ?? savedFirst).flatMap { id in rows.firstIndex { $0.id == id } }
        let first = min(start ?? recent, index ?? rows.count)
        return ScrollView {
            VStack(alignment: .leading, spacing: spacing) {
                if first > 0 {
                    Button("이전 글 더 보기 · 남은 글 \(first)개") { prepend(before: first) }
                }
                content(rows[first...])
                end
            }
            .padding(14)
            .environment(\.historyViewport, viewport)
            .background(HistoryAnchor(viewport: viewport, first: first, more: $more))
        }
        .onAppear { viewport.navigation = navigation }
        .onDisappear {
            if restored {
                position?.row = viewport.reading
                position?.firstID = rows.indices.contains(first) ? rows[first].id : nil
            }
            restored = false
        }
        .onChange(of: navigation?.target) { _, target in
            guard let target else { return }
            navigation?.target = nil
            switch target {
            case .latest:
                viewport.reset()
            case .row(let id):
                guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
                if index < first { firstID = id }
                viewport.reveal(id)
            }
        }
        .onChange(of: more) { _, requested in
            guard let requested else { return }
            more = nil
            if requested == first { prepend(before: first) }
        }
        .onChange(of: growth, initial: true) { _, signature in
            guard !signature.isEmpty else { firstID = nil; viewport.reset(); return }
            if !restored {
                restored = true
                if let saved, index != nil {
                    firstID = rows[first].id
                    viewport.reading = saved
                    viewport.schedule()
                    return
                }
            }
            if viewport.following { firstID = rows.indices.contains(recent) ? rows[recent].id : nil }
        }
    }

    private var end: some View { Color.clear.frame(height: 1).id("studio-end") }

    private func prepend(before first: Int) {
        guard first > 0 else { return }
        firstID = rows[StudioHistoryPage.start(in: rows, before: first, row: row, limit: pageLimit)].id
    }
}

private enum HistoryViewportKey: EnvironmentKey {
    static let defaultValue: HistoryViewport? = nil
}

extension View {
    /// 바깥 행에 이미 표식이 있으면 내부 대화 조각은 같은 번호를 다시 등록하지 않는다.
    func nestedHistoryContent() -> some View { environment(\.historyViewport, nil) }
}

private extension EnvironmentValues {
    var historyViewport: HistoryViewport? {
        get { self[HistoryViewportKey.self] }
        set { self[HistoryViewportKey.self] = newValue }
    }
}

/// 실제로 배치된 행을 찾는다. 좌표 사본을 두지 않고 매번 현재 화면에서 다시 잰다.
struct StudioHistoryMarker: NSViewRepresentable {
    let id: Int
    @Environment(\.historyViewport) private var viewport

    final class Row: NSView {
        var number = 0
    }

    func makeNSView(context: Context) -> Row {
        let view = Row()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: Row, context: Context) {
        view.number = id
        viewport?.rows.add(view)
        viewport?.schedule()
    }
}

/// nil이면 아래 끝을 따라간다. 읽는 중에는 글 번호와 화면 위에서 그 글 윗변까지의 거리만 남긴다.
@MainActor private final class HistoryViewport: NSObject {
    let rows = NSHashTable<StudioHistoryMarker.Row>.weakObjects()
    weak var navigation: StudioHistoryNavigation?
    var reading: (id: Int, top: CGFloat)? {
        didSet {
            if (oldValue == nil) != following, navigation != nil {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.navigation?.away = !self.following
                }
            }
        }
    }
    var following: Bool { reading == nil }
    private weak var scroll: NSScrollView?
    private var placedBounds: CGRect = .zero
    private var placedDocument: CGSize = .zero
    private var adjusting = false
    private var scheduled = false
    private var requested: Int?
    var first = 0 {
        didSet { if oldValue != first { requested = nil } }
    }
    var more: Binding<Int?>?

    func reset() {
        reading = nil
        schedule()
    }

    func reveal(_ id: Int) {
        reading = (id, 0)
        schedule()
    }

    func attach(_ list: NSScrollView?) {
        NotificationCenter.default.removeObserver(self)
        scroll = list
        guard let list, let document = list.documentView else { return }
        let clip = list.contentView
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved),
                                               name: NSView.boundsDidChangeNotification, object: clip)
        // 창 높이만 바뀌면 문서와 보이는 영역의 원점은 그대로일 수 있다.
        for view in [document, clip, list] {
            view.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(resized),
                                                   name: NSView.frameDidChangeNotification, object: view)
        }
        schedule()
    }

    private func top(_ row: NSView, in clip: NSClipView) -> CGFloat {
        clip.convert(clip.bounds, to: nil).maxY - row.convert(row.bounds, to: nil).maxY
    }

    @objc private func moved(_ note: Notification) {
        guard !adjusting, let clip = scroll?.contentView, let document = clip.documentView else { return }
        let changing = clip.bounds.size != placedBounds.size || document.frame.size != placedDocument
        if changing { schedule() }

        // 양쪽 원점을 새 범위에 맞춰 비교하면 문서 축소·창 확대로 끝에 밀린 거리는 빠진다.
        let end = max(0, document.frame.height - clip.bounds.height)
        let y = min(end, max(0, clip.bounds.minY))
        let movement = y - min(end, max(0, placedBounds.minY))
        placedBounds.origin = clip.bounds.origin
        guard movement != 0 else { return }
        if movement > 0, end - y <= 16 {
            reading = nil
            return
        }
        if movement < 0, first > 0, y <= 40 { requestEarlier() }
        // 창이 커져 원래 읽던 자리를 복원할 수 없으면, 보정 가능한 끝에서부터 손으로 옮긴다.
        if changing, let reading, let row = marker(reading.id) {
            let current = top(row, in: clip)
            let origin = min(end, max(0, y + current - reading.top))
            self.reading = (reading.id, current + y - origin - movement)
            return
        }
        rememberVisibleRow(in: clip)
    }

    private func marker(_ id: Int) -> StudioHistoryMarker.Row? {
        rows.allObjects.first { $0.number == id && $0.enclosingScrollView === scroll }
    }

    private func rememberVisibleRow(in clip: NSClipView) {
        let visible = rows.allObjects.compactMap { row -> (id: Int, top: CGFloat)? in
            guard row.enclosingScrollView === scroll else { return nil }
            let y = top(row, in: clip)
            guard y < clip.bounds.height, y + row.bounds.height > 0 else { return nil }
            return (row.number, y)
        }
        // 첫 온전한 윗변을 택하되 화면보다 긴 글 하나가 가득 차면 그 글을 잡는다.
        reading = visible.filter { $0.top >= 0 }.min { $0.top < $1.top }
            ?? visible.max { $0.top < $1.top } ?? reading
    }

    private func requestEarlier() {
        guard first > 0, requested != first else { return }
        let start = first
        requested = start
        Task { @MainActor [weak self] in
            guard let self, self.first == start, start > 0 else { return }
            self.more?.wrappedValue = start
        }
    }

    @objc private func resized(_ note: Notification) { schedule() }

    func schedule() {
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.place()
        }
    }

    private func place() {
        guard !adjusting, let scroll, let document = scroll.documentView else { return }
        adjusting = true
        defer { adjusting = false }
        scroll.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        defer { placedBounds = clip.bounds }
        placedDocument = document.frame.size
        let distance = document.frame.height - clip.bounds.maxY
        let delta: CGFloat
        if let reading, let row = marker(reading.id) {
            delta = top(row, in: clip) - reading.top
        } else {
            self.reading = nil
            delta = distance
        }
        if abs(delta) > 0.5 {
            let next = max(0, min(clip.bounds.minY + delta, document.frame.height - clip.bounds.height))
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: next))
            scroll.reflectScrolledClipView(clip)
        }
        // 이동 전의 글이 화면 밖에 남으면 다음 폭·글 길이 변경이 그 글을 따라간다.
        if !following { rememberVisibleRow(in: clip) }
        if first > 0, document.frame.height <= clip.bounds.height + 1 { requestEarlier() }
    }
}

private struct HistoryAnchor: NSViewRepresentable {
    let viewport: HistoryViewport
    let first: Int
    @Binding var more: Int?

    final class Anchor: NSView {
        weak var viewport: HistoryViewport?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            viewport?.attach(window == nil ? nil : enclosingScrollView)
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.setAccessibilityElement(false)
        view.viewport = viewport
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        viewport.first = first
        viewport.more = $more
        viewport.schedule()
    }
}
