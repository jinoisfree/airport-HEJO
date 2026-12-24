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
    /// 나타내는 중인 답과, 그 답이 늘린 높이 중 아직 밀지 않은 것(`followsPush`일 때만 모은다).
    private var followedRow: String?
    private var lastRow: String?
    private var followsPush = false
    private var followedGrowth: CGFloat = 0

    /// 목록을 그릴 때마다 부른다. 같은 상태로 여러 번 불러도 결과가 같다.
    /// `canPush`는 목록이 맨 아래에 붙어 있고 글 아래에 다른 카드가 없는가다.
    @discardableResult
    func observe(_ snapshot: BubbleEntrance.Snapshot, settled: Bool, reduceMotion: Bool, canPush: Bool) -> BubbleEntrance.Arrival {
        let arrival = BubbleEntrance.arrival(from: previous, to: snapshot, settled: settled, reduceMotion: reduceMotion)
        previous = snapshot
        // 답 앞에 끼어든 글(또는 고객 카드)이 만든 이동을 앞서 기다리던 밀기로 잘못 보지 않는다.
        // 이어 밀던 답도 바로 제자리로 둔다: 새로 만든 행은 남은 이어 밀기를 물려받지 않아, 내려가 있는 윗글이 끼어든 글을 덮는다.
        if !arrival.pushes, !(arrival.bubbles.isEmpty && arrival.rows.isEmpty) {
            pushDeadline = nil
            push.stopFollowing()
        }
        let now = ContinuousClock.now
        for id in arrival.bubbles { waiting[id] = now + BubbleEntrance.claimWindow }
        guard arrival.pushes, canPush else { return arrival }
        if !isPushArmed(now) {
            pushRows = []
            growth = 0
        }
        pushRows.formUnion(arrival.rows.union(arrival.bubbles))
        pushDeadline = now + BubbleEntrance.pushWindow
        return arrival
    }

    /// 이미 잰 행의 높이가 늘었다(밀지 않는 행도 부른다. 따라갈지는 목록이 정한다).
    var onRowGrowth: (@MainActor (String) -> Void)?

    /// 목록을 그릴 때마다 부른다. `last`는 마지막 글, `revealing`은 그 글이 나타내는 중인 답인가, `canPush`는 `observe`와 같다.
    /// 밀 수 없게 되거나 아래에 새 글이 붙으면 미는 중이던 것도 바로 제자리로 둔다. 답이 끝난 것이면 마지막 줄은 마저 민다.
    func follow(last: String?, revealing: Bool, canPush: Bool) {
        let row = revealing ? last : nil
        if row != followedRow || !canPush { followedGrowth = 0 }
        if last != lastRow || !canPush { push.stopFollowing() }
        followedRow = row
        lastRow = last
        followsPush = canPush
    }

    func isEntering(_ id: String) -> Bool { waiting[id].map { $0 > .now } ?? false }

    /// 움직임을 시작했다. 게으른 목록이 행을 버렸다 다시 만들어도 되풀이하지 않는다.
    func entered(_ id: String) { waiting[id] = nil }

    func measured(_ id: String, height: CGFloat) {
        let known = heights[id]
        heights[id] = height
        let entering = isPushArmed(.now) && pushRows.contains(id)
        if entering { growth += height - (known ?? -BubbleEntrance.rowSpacing) }
        // 처음 잰 높이는 늘어난 것이 아니다. 등장 밀기가 맡은 높이는 이어 밀기로 또 모으지 않는다.
        guard let known, height != known else { return }
        if id == followedRow, followsPush, !entering {
            followedGrowth = min(max(0, followedGrowth + height - known), BubbleEntrance.maximumPush)
        }
        if height > known { onRowGrowth?(id) }
    }

    /// 목록이 움직였다: 새 행이나 길어진 답을 따라 맨 아래로 내려간 것이면 그 거리만큼 되돌려 그린 뒤 제자리로 밀어 올린다.
    /// `following`은 목록이 증가를 따라 내려가는 중인가다. 아니면(사용자 스크롤) 이어 밀지 않는다.
    func scrolled(top newTop: CGFloat, following: Bool = false) {
        let old = top
        top = newTop
        guard let old, newTop != old else { return }
        var jump = newTop - old
        if isPushArmed(.now) {
            pushDeadline = nil
            let distance = BubbleEntrance.pushDistance(jump: jump, growth: growth)
            if distance > 0 { push.start(distance) }
            jump -= distance   // 같은 이동을 두 번 밀지 않게 남은 이동만 이어 민다.
        }
        guard following else {
            followedGrowth = 0
            return
        }
        // 게으른 목록은 어림 높이 때문에 여러 번 나눠 움직이므로 쓴 만큼만 뺀다.
        let distance = BubbleEntrance.followDistance(jump: jump, growth: followedGrowth)
        guard distance > 0 else { return }
        followedGrowth -= distance
        push.follow(distance)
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
    /// 이어 밀기로 지금까지 민 거리의 합. 그리기는 움직임으로 따라간다.
    @Published private(set) var travelled: CGFloat = 0
    /// 이어 밀기로 아직 남길 수 있는 거리(움직임 없이 바로 바뀐다). 0이면 바로 제자리다.
    /// 목록을 그리는 중에 0이 될 수 있어 `@Published`로 두지 않고 `stopFollowing`이 따로 알린다.
    private(set) var remainingLimit: CGFloat = 0

    func start(_ distance: CGFloat) {
        let now = ContinuousClock.now
        pushes.removeAll { BubbleEntrance.remainingPush([$0], at: now) == 0 }
        pushes.append(.init(distance: distance, start: now))
        step = Step(count: step.count + 1, distance: step.distance + distance)
    }

    /// `start`로 민 것 중 지금 다른 행들이 아직 내려가 있는 거리.
    var remaining: CGFloat { BubbleEntrance.remainingPush(pushes, at: .now) }

    /// 한도와 합을 같은 만큼 늘리므로, 미는 중이거나 막 멈춘 뒤여도 그리는 자리가 튀지 않는다.
    fileprivate func follow(_ distance: CGFloat) {
        remainingLimit = min(remainingLimit + distance, BubbleEntrance.maximumPush)
        travelled += distance
    }

    /// 이어 밀기를 바로 끝낸다. 값은 지금 바꾸고, 그리는 중에 발행하지 않도록 알림만 다음 런루프로 미룬다.
    fileprivate func stopFollowing() {
        guard remainingLimit > 0 else { return }
        remainingLimit = 0
        DispatchQueue.main.async { self.objectWillChange.send() }
    }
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

/// 이어 밀기: 움직이는 값이 `travelled`에 모자란 만큼 아래로 그린다. 새 줄이 늘면 목표만 멀어져 지금 자리에서 이어 간다.
private struct FollowShift: GeometryEffect {
    var current: CGFloat
    let travelled: CGFloat
    let limit: CGFloat
    let log: PushShiftLog?

    var animatableData: CGFloat {
        get { current }
        set { current = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let shift = BubbleEntrance.followShift(travelled: travelled, current: current, limit: limit)
        log?.record(shift)
        return ProjectionTransform(CGAffineTransform(translationX: 0, y: shift))
    }
}

private struct ListPushEffect: ViewModifier {
    let id: String
    let tracker: BubbleEntranceTracker
    @ObservedObject var push: ListPush
    /// 미는 도중에 만들어진 행이 이어받는 거리. 없으면 아직 내려가 있는 윗글이 이 행을 덮는다.
    @Local private var late: CGFloat
    @Environment(\.bubbleEntranceProbe) private var probe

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
            .animation(.smooth(duration: BubbleEntrance.followDuration)) {
                $0.modifier(FollowShift(current: push.travelled, travelled: push.travelled, limit: push.remainingLimit, log: probe?.shifts))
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
    /// 떠 있는 목록의 밀어 올리기 값.
    weak var push: ListPush?
    /// 이어 밀기로 실제로 그린 거리.
    let shifts = PushShiftLog()

    func record(_ id: String) { entered.append(id) }
}

/// 그리는 스레드가 정해져 있지 않아 잠그고 적는다.
final class PushShiftLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [CGFloat] = []
    var all: [CGFloat] { lock.withLock { values } }

    func record(_ shift: CGFloat) { lock.withLock { values.append(shift) } }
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
