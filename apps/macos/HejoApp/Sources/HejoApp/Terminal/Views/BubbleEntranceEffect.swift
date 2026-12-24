// 말풍선 등장 움직임의 그리기. 투명도·이동·크기만 바꾸므로 행의 배치 높이와 스크롤 위치는 그대로다.
// 모두 `MessageRow` 안쪽에 건다. 행의 측정 배경·`onGeometryChange`나 그 조상(목록 스택, 스크롤 뷰)에 걸면 좌표 측정이 흔들린다.
import SwiftUI

/// 새로 붙은 말풍선과 밀어 올리기를 기억하는 상자. 목록이 관찰하지 않으므로 값을 바꿔도 목록을 다시 그리지 않는다.
@MainActor final class BubbleEntranceTracker {
    let push = ListPush()
    private var previous: BubbleEntrance.Snapshot?
    /// 아직 움직이지 않은 새 말풍선과 그 기한.
    private var waiting: [String: ContinuousClock.Instant] = [:]
    /// 밀어 올리기를 기다리는 새 행과 기한.
    private var pushRows: Set<String> = []
    private var pushDeadline: ContinuousClock.Instant?
    private var growth: CGFloat = 0
    private var heights: [String: CGFloat] = [:]
    private var top: CGFloat?

    /// 목록을 그릴 때마다 부른다. 같은 상태로 여러 번 불러도 결과가 같다.
    /// `canPush`는 목록이 맨 아래에 붙어 있고 글 아래에 다른 카드가 없는가다.
    func observe(_ snapshot: BubbleEntrance.Snapshot, settled: Bool, reduceMotion: Bool, canPush: Bool) {
        let arrival = BubbleEntrance.arrival(from: previous, to: snapshot, settled: settled, reduceMotion: reduceMotion)
        previous = snapshot
        // 답 앞에 끼어든 글(또는 고객 카드)이 만든 이동을 앞서 기다리던 밀기로 잘못 보지 않는다.
        if !arrival.pushes, !(arrival.bubbles.isEmpty && arrival.rows.isEmpty) { pushDeadline = nil }
        let now = ContinuousClock.now
        for id in arrival.bubbles { waiting[id] = now + BubbleEntrance.claimWindow }
        guard arrival.pushes, canPush else { return }
        if !isPushArmed(now) {
            pushRows = []
            growth = 0
        }
        pushRows.formUnion(arrival.rows.union(arrival.bubbles))
        pushDeadline = now + BubbleEntrance.pushWindow
    }

    func isEntering(_ id: String) -> Bool { waiting[id].map { $0 > .now } ?? false }

    /// 움직임을 시작했다. 게으른 목록이 행을 버렸다 다시 만들어도 되풀이하지 않는다.
    func entered(_ id: String) { waiting[id] = nil }

    func measured(_ id: String, height: CGFloat) {
        if isPushArmed(.now), pushRows.contains(id) {
            growth += height - (heights[id] ?? -BubbleEntrance.rowSpacing)
        }
        heights[id] = height    }

    /// 목록이 움직였다: 새 행을 따라 맨 아래로 내려간 것이면 그 거리만큼 되돌려 그린 뒤 제자리로 밀어 올린다.
    func scrolled(top newTop: CGFloat) {
        let old = top
        top = newTop
        guard let old, newTop != old, isPushArmed(.now) else { return }
        pushDeadline = nil
        let distance = BubbleEntrance.pushDistance(jump: newTop - old, growth: growth)
        if distance > 0 { push.start(distance) }
    }

    private func isPushArmed(_ now: ContinuousClock.Instant) -> Bool { pushDeadline.map { $0 > now } ?? false }
}

/// 보이는 모든 행이 함께 쓰는 밀어 올리기 값.
@MainActor final class ListPush: ObservableObject {
    struct Step: Equatable {
        /// 민 횟수.
        var count: Double = 0
        /// 지금까지 민 거리의 합. 미는 도중 또 밀면 남은 거리 위에 쌓인다.
        var distance: CGFloat = 0
    }

    @Published private(set) var step = Step()
    private var pushes: [BubbleEntrance.Push] = []

    func start(_ distance: CGFloat) {
        let now = ContinuousClock.now
        pushes.removeAll { BubbleEntrance.remainingPush([$0], at: now) == 0 }
        pushes.append(.init(distance: distance, start: now))
        step = Step(count: step.count + 1, distance: step.distance + distance)
    }

    /// 지금 다른 행들이 아직 내려가 있는 거리.
    var remaining: CGFloat { BubbleEntrance.remainingPush(pushes, at: .now) }
}

/// `drawn`이 `total`보다 모자란 만큼 아래로 그린다. 값 하나만 바꿔도 첫 장면이 옛 자리에서 시작하고 끝은 늘 제자리다.
private struct PushShift: GeometryEffect {
    var drawn: CGFloat
    let total: CGFloat

    var animatableData: CGFloat {
        get { drawn }
        set { drawn = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: BubbleEntrance.pushShift(total: total, drawn: drawn)))
    }
}

private struct ListPushEffect: ViewModifier {
    let id: String
    let tracker: BubbleEntranceTracker
    @ObservedObject var push: ListPush
    /// 미는 도중에 만들어진 행이 이어받는 거리. 없으면 아직 내려가 있는 윗글이 이 행을 덮는다.
    @Local private var late: CGFloat

    init(id: String, tracker: BubbleEntranceTracker, push: ListPush) {
        self.id = id
        self.tracker = tracker
        self.push = push
        _late = Local(wrappedValue: push.remaining)
    }

    func body(content: Content) -> some View {
        let total = push.step.distance
        let drawn = total - late
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tracker.measured(id, height: $0) }
            .animation(.easeOut(duration: BubbleEntrance.duration)) {
                $0.modifier(PushShift(drawn: drawn, total: total))
            }
            .onAppear { if late != 0 { late = 0 } }
    }
}

/// 말풍선이 아래에서 올라오며 선명해진다. 내 말풍선은 가로로 조금 넓은 모양에서 제 크기로 준다.
private struct BubbleEntranceEffect: ViewModifier {
    let id: String
    let mine: Bool
    let tracker: BubbleEntranceTracker?
    @Local private var shown: Bool
    @Environment(\.bubbleEntranceProbe) private var probe

    init(id: String, mine: Bool, tracker: BubbleEntranceTracker?) {
        self.id = id
        self.mine = mine
        self.tracker = tracker
        _shown = Local(wrappedValue: !(tracker?.isEntering(id) ?? false))
    }

    func body(content: Content) -> some View {
        let shown = shown
        content
            .animation(.easeOut(duration: BubbleEntrance.duration)) {
                $0.scaleEffect(x: shown || !mine ? 1 : 1.12, anchor: .bottomTrailing)
                    .offset(y: shown ? 0 : (mine ? 16 : 10))
                    .opacity(shown ? 1 : 0)
            }
            .onAppear {
                guard !self.shown else { return }
                tracker?.entered(id)
                probe?.record(id)
                self.shown = true
            }
    }
}

extension View {
    func bubbleEntrance(id: String, mine: Bool, tracker: BubbleEntranceTracker?) -> some View {
        modifier(BubbleEntranceEffect(id: id, mine: mine, tracker: tracker))
    }

    /// 목록 안의 행이면 위쪽 글과 함께 밀려 올라가게 한다(목록 밖에서 그린 행은 그대로).
    @ViewBuilder func pushedByNewBubble(id: String, tracker: BubbleEntranceTracker?) -> some View {
        if let tracker { modifier(ListPushEffect(id: id, tracker: tracker, push: tracker.push)) } else { self }
    }
}

/// 실제로 움직인 말풍선을 적는 상자(시험용, 기본은 없음). 화면 동작에는 영향이 없다.
@MainActor final class BubbleEntranceProbe {
    private(set) var entered: [String] = []

    func record(_ id: String) { entered.append(id) }
}

private struct BubbleEntranceProbeKey: EnvironmentKey {
    static let defaultValue: BubbleEntranceProbe? = nil
}

extension EnvironmentValues {
    var bubbleEntranceProbe: BubbleEntranceProbe? {
        get { self[BubbleEntranceProbeKey.self] }
        set { self[BubbleEntranceProbeKey.self] = newValue }
    }
}
