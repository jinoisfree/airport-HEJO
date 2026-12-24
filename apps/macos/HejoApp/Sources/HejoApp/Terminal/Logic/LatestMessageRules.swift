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

    static func snapshot(of state: ListState<Message>) -> Snapshot { Snapshot() }

    /// 목록이 바뀔 때마다 부른다. `counting`이 거짓이면(정착 전이거나 맨 아래) 비우고 기준만 새로 잡는다.
    mutating func observe(_ snapshot: Snapshot, counting: Bool) {}

    /// 맨 아래에 닿았다. 기준은 그대로 두고 개수만 비운다.
    mutating func clear() {}
}

enum LatestMessageRules {
    /// 누를 때 밀려 올라오는 거리의 한도(pt).
    static let maximumGlide: CGFloat = 60

    static func isMounted(settled: Bool, focusing: Bool, hasLoadedInitialPage: Bool, failed: Bool) -> Bool { false }
    static func isVisible(pinnedToBottom: Bool, hasMoreBelow: Bool, following: Bool) -> Bool { false }
    static func isEnabled(phase: PageLoadPhase, hasMoreBelow: Bool, following: Bool) -> Bool { false }
    static func title(newReplies: Int) -> String { "" }
    static func accessibilityLabel(newReplies: Int) -> String { "" }
}

/// 버튼을 눌러 맨 아래로 갈 때 밀어 올릴 거리의 판정. 한 번 누르면 많아야 한 번만 거리를 낸다.
struct LatestGlide: Equatable {
    mutating func arm(now: ContinuousClock.Instant) {}

    /// 목록이 움직일 때마다 부른다. 기한 안에 위쪽 좌표가 처음 커지면 그 이동(한도까지)을 내고 풀린다. 그 밖에는 `nil`.
    mutating func take(from old: CGFloat?, to new: CGFloat, now: ContinuousClock.Instant) -> CGFloat? { nil }
}
