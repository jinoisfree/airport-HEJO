// '맨 아래로 가기' 버튼의 규칙: 언제 보이고 눌리는가, 올려 읽는 동안 온 새 답이 몇 개인가, 누를 때 얼마나 밀려 올라오는가.
// 모두 화면 없이 시험하는 값이다. 맨 아래 고정 판정은 `MessageScrollPolicy`가 한다.
import Foundation
import HejoCore

/// 올려 읽는 동안 목록 끝에 새로 붙은 직원 답. 메모리에만 둔다.
struct UnseenReplies: Equatable {
    struct Row: Equatable {
        let id: String
        /// 직원 글이고 화면에 보이는 답이 있다(`BubbleEntrance.content(of:)`가 `.blank`가 아니다).
        let isReply: Bool
    }

    struct Snapshot: Equatable {
        var rows: [Row] = []
        var hasMoreBelow = false
    }

    private(set) var ids: Set<String> = []
    var count: Int { ids.count }
    /// 마지막으로 본 목록. 다음 목록에서 무엇이 새로 붙었는지 견주는 기준이다.
    private var baseline = Snapshot()

    static func snapshot(of state: ListState<Message>) -> Snapshot {
        Snapshot(
            rows: state.items.map {
                Row(id: $0.id, isReply: $0.authorKind == .agent && BubbleEntrance.content(of: $0) != .blank)
            },
            hasMoreBelow: state.hasMoreBelow)
    }

    /// 목록이 바뀔 때마다 부른다. `counting`이 거짓이면(정착 전이거나 맨 아래) 비우고 기준만 새로 잡는다.
    mutating func observe(_ snapshot: Snapshot, counting: Bool) {
        let previous = baseline
        baseline = snapshot
        guard counting else {
            ids = []
            return
        }
        // 최신 글을 메모리에서 내린 동안에는 끝에 무엇이 붙었는지 알 수 없어 세지도 빼지도 않는다.
        guard !snapshot.hasMoreBelow else { return }
        if !previous.hasMoreBelow { ids.formUnion(Self.newReplies(from: previous.rows, to: snapshot.rows)) }
        ids.formIntersection(snapshot.rows.filter(\.isReply).map(\.id))
    }

    /// 맨 아래에 닿았다. 기준은 그대로 두고 개수만 비운다.
    mutating func clear() { ids = [] }

    private static func newReplies(from previous: [Row], to current: [Row]) -> [String] {
        let known = Dictionary(previous.map { ($0.id, $0.isReply) }, uniquingKeysWith: { first, _ in first })
        // 알던 글이 하나도 남지 않았으면 다른 목록이 된 것이라 세지 않는다.
        guard let last = current.lastIndex(where: { known[$0.id] != nil }) else { return [] }
        let appended = current[(last + 1)...].filter(\.isReply)
        let started = current[...last].filter { $0.isReply && known[$0.id] == false }
        return (appended + started).map(\.id)
    }
}

enum LatestMessageRules {
    /// 누를 때 밀려 올라오는 거리의 한도(pt).
    static let maximumGlide: CGFloat = 60

    /// 버튼 자리를 둘까. 읽던 자리로 다시 열 때 지난 글을 못 불러오면 정착하지 못하므로, 그때도 둔다.
    static func isMounted(settled: Bool, focusing: Bool, hasLoadedInitialPage: Bool, failed: Bool) -> Bool {
        !focusing && (settled || (hasLoadedInitialPage && failed))
    }

    static func isVisible(pinnedToBottom: Bool, hasMoreBelow: Bool, following: Bool) -> Bool {
        hasMoreBelow || (!pinnedToBottom && !following)
    }

    /// 최신 글이 메모리에 없으면 다시 불러와야 하는데, 로더는 진행 중 요청이 있으면 그 부탁을 무시하므로 그동안 막는다.
    static func isEnabled(phase: PageLoadPhase, hasMoreBelow: Bool, following: Bool) -> Bool {
        !following && (phase == .idle || (phase == .loadingAbove && !hasMoreBelow))
    }

    static func title(newReplies: Int) -> String {
        newReplies > 0 ? "새 답 \(countText(newReplies))개" : "맨 아래"
    }

    static func accessibilityLabel(newReplies: Int) -> String {
        newReplies > 0 ? "\(title(newReplies: newReplies)), 맨 아래로 가기" : "맨 아래로 가기"
    }

    private static func countText(_ count: Int) -> String { count > 99 ? "99+" : String(count) }
}

/// 버튼을 눌러 맨 아래로 갈 때 밀어 올릴 거리의 판정. 한 번 누르면 많아야 한 번만 거리를 낸다.
struct LatestGlide: Equatable {
    private var deadline: ContinuousClock.Instant?

    mutating func arm(now: ContinuousClock.Instant) { deadline = now + BubbleEntrance.pushWindow }

    /// 목록이 움직일 때마다 부른다. 기한 안에 위쪽 좌표가 처음 커지면 그 이동(한도까지)을 내고 풀린다. 그 밖에는 `nil`.
    /// 위로 간 이동은 사용자가 올린 것이므로 걸어 둔 것도 푼다. 새 말풍선이 같은 이동을 이미 밀었으면(`alreadyPushed`)
    /// 거리를 내지 않고 풀기만 한다: 남겨 두면 다음 이동에서 뒤늦게 또 민다.
    /// `followed`는 나타내는 중인 답을 따라 같은 이동에서 이어 민 거리다. 두 번 밀지 않게 빼고, 1pt가 안 되게 남으면 내지 않는다.
    mutating func take(
        from old: CGFloat?, to new: CGFloat, alreadyPushed: Bool = false, followed: CGFloat = 0, now: ContinuousClock.Instant
    ) -> CGFloat? {
        guard let deadline else { return nil }
        guard now < deadline else {
            self.deadline = nil
            return nil
        }
        guard let old, new != old else { return nil }
        self.deadline = nil
        guard new > old, !alreadyPushed else { return nil }
        let distance = min(new - old, LatestMessageRules.maximumGlide) - followed
        return distance >= 1 ? distance : nil
    }
}
