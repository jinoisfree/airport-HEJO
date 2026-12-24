// 말풍선 등장 움직임의 판정: 어떤 글이 '목록 끝에 새로 붙은 말풍선'인가. 순수 함수라 시험한다.
// 입력은 글 목록 상태뿐이다. 화면 종류(전체·라이트·금융)는 받지 않고, 허락·질문 대기 카드는 글이 아니므로 들어오지 않는다.
import HejoCore
import SwiftUI

enum BubbleEntrance {
    /// 말풍선이 올라오며 선명해지는 시간. 위쪽 글이 밀려 올라가는 시간도 같다.
    static let duration: Double = 0.3
    /// 붙은 뒤 이 시간이 지나 처음 그려진 행(화면 밖에 있던 글)은 움직이지 않는다.
    static let claimWindow: Duration = .seconds(1)
    /// 붙은 뒤 이 시간 안에 일어난 맨 아래 이동만 밀어 올리기로 본다.
    static let pushWindow: Duration = .milliseconds(500)
    /// 메시지 목록의 행 사이 간격(새 행 하나가 늘리는 높이에 든다).
    static let rowSpacing: CGFloat = 8
    /// 새 행의 높이를 아직 모를 때, 그리고 아주 긴 글일 때 밀어 올리는 거리의 한도(pt).
    static let unknownHeightPush: CGFloat = 60
    static let maximumPush: CGFloat = 160

    enum Content: Equatable {
        /// 답 글이 오기 전의 직원 행(말풍선 없음)이나 숨긴 조용한 답.
        case blank
        case bubble
        /// 고객 카드(움직임 대상이 아니다).
        case card
    }

    struct Row: Equatable {
        let id: String
        let content: Content
        /// 아직 쓰는 중인 직원 답.
        var isStreaming = false
    }

    /// 판정에 쓰는 글 목록의 모습.
    struct Snapshot: Equatable {
        var rows: [Row] = []
        /// 목록이 통째로 다시 불려 온 횟수.
        var generation = 0
        var hasMoreBelow = false
    }

    struct Arrival: Equatable {
        /// 처음 나타나는 말풍선(움직임 대상).
        var bubbles: Set<String> = []
        /// 목록 끝에 새로 붙은 행. 아직 말풍선이 없는 직원 행도 든다.
        var rows: Set<String> = []
        /// 위쪽 글을 밀어 올릴까. 고객 카드가 함께 붙었거나 쓰는 중인 답 앞에 글이 들어갔으면 밀지 않는다.
        var pushes = false
    }

    static func content(of message: Message) -> Content {
        if SilentReply.isSilent(message) { return .blank }
        if message.authorKind == .user { return .bubble }
        if CustomerCardRules.layout(for: message) != nil { return .card }
        return AgentRowRules.showsTextBubble(for: message) ? .bubble : .blank
    }

    static func snapshot(rows: [ChatRow], generation: Int, hasMoreBelow: Bool) -> Snapshot {
        Snapshot(
            rows: rows.map { Row(id: $0.id, content: content(of: $0.message), isStreaming: $0.message.state == .streaming) },
            generation: generation, hasMoreBelow: hasMoreBelow)
    }

    /// 정착한 뒤 목록 끝에 새로 붙은 글과, 이미 있던 직원 행에 처음 생긴 말풍선만 움직인다.
    /// 쓰는 중인 답 바로 앞에 끼어든 말풍선은 등장만 하고 목록을 밀지 않는다(맨 아래에 붙은 답은 제자리라 밀면 흔들린다).
    /// 첫 화면(정착 전), 다시 불러오기(`generation`), 위쪽·아래쪽 페이지 이어 받기, 이어 써지는 답, 자리만 바뀐 글은 움직이지 않는다.
    static func arrival(from previous: Snapshot?, to current: Snapshot, settled: Bool, reduceMotion: Bool) -> Arrival {
        guard let previous, settled, !reduceMotion, previous != current,
              previous.generation == current.generation, !previous.hasMoreBelow, !current.hasMoreBelow else { return Arrival() }
        let known = Dictionary(previous.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // 이미 알던 마지막 글보다 뒤에 있는 것만 '끝에 붙은' 글이다. 알던 글이 하나도 남지 않았으면 목록이 바뀐 것이다.
        let tail: ArraySlice<Row>
        if let last = current.rows.lastIndex(where: { known[$0.id] != nil }) {
            tail = current.rows[(last + 1)...]
        } else {
            tail = previous.rows.isEmpty ? current.rows[...] : []
        }
        let started = current.rows.filter { known[$0.id]?.content == .blank && $0.content == .bubble }
        let inserted = insertedBeforeStreaming(current.rows, known: known)
        return Arrival(
            bubbles: Set((tail.filter { $0.content == .bubble } + started + inserted).map(\.id)),
            rows: Set(tail.map(\.id)),
            pushes: !(tail.isEmpty && started.isEmpty) && inserted.isEmpty && !tail.contains { $0.content == .card })
    }

    /// 알던 '쓰는 중인 답' 바로 앞에 새로 들어간 말풍선(끼어든 글). 답이 같은 갱신에서 끝났어도 끼어든 글로 본다.
    /// 앞에 알던 글이 하나도 없으면 위쪽 페이지를 이어 받은 것과 구별할 수 없어 뺀다.
    private static func insertedBeforeStreaming(_ rows: [Row], known: [String: Row]) -> [Row] {
        var inserted: [Row] = []
        var fresh: [Row] = []
        var followsKnown = false
        for row in rows {
            guard let old = known[row.id] else {
                fresh.append(row)
                continue
            }
            if followsKnown, old.isStreaming || row.isStreaming { inserted += fresh.filter { $0.content == .bubble } }
            fresh = []
            followsKnown = true
        }
        return inserted
    }

    /// 밀어 올리기 한 번.
    struct Push: Equatable {
        let distance: CGFloat
        let start: ContinuousClock.Instant
    }

    /// 지금까지 민 거리의 합(`total`)에 그리는 값(`drawn`)이 모자란 만큼 아래로 내려 그린다. 미는 도중 합이 늘어도 `drawn`은 그 순간
    /// 그대로이므로, 자리는 남은 거리에 새로 늘어난 거리를 더한 곳이다(그만큼 스크롤이 내려가 화면에서는 튀지 않는다).
    static func pushShift(total: CGFloat, drawn: CGFloat) -> CGFloat { max(0, total - drawn) }

    /// 겹친 밀어 올리기가 이 순간 남긴 거리의 합. SwiftUI는 움직이는 도중 목표가 바뀌면 앞 움직임을 끊지 않고 새 움직임을 더해 그린다.
    static func remainingPush(_ pushes: [Push], at now: ContinuousClock.Instant) -> CGFloat {
        pushes.reduce(0) { sum, push in
            let progress: Double = (now - push.start) / Duration.seconds(duration)
            guard progress < 1 else { return sum }
            return sum + push.distance * CGFloat(1 - UnitCurve.easeOut.value(at: max(0, progress)))
        }
    }

    /// 맨 아래로 내려간 거리(`jump`) 중 움직임으로 보일 거리. `growth`는 새로 붙은 행이 늘린 높이(모르면 0)다.
    /// 게으른 목록이 위쪽 높이를 다시 어림하면 `jump`가 실제로 보이는 이동보다 커질 수 있어 새 행의 높이를 넘지 않게 한다.
    static func pushDistance(jump: CGFloat, growth: CGFloat) -> CGFloat {
        max(0, min(jump, growth > 0 ? growth : unknownHeightPush, maximumPush))
    }

    /// 나타내는 중인 답의 줄이 늘 때 이어 미는 시간. 되튐 없는 스프링이라 미는 중에 또 늘어도 빠르기까지 이어진다.
    /// 0.5초면 뒤처지는 정도가 시안(시정수 0.16초의 지수 감쇠)과 같다.
    static let followDuration: Double = 0.5

    /// 이어 밀 거리. 위로 간 이동은 밀지 않고, `growth`(답이 늘린 높이 중 아직 밀지 않은 것)를 넘지 않는다.
    static func followDistance(jump: CGFloat, growth: CGFloat) -> CGFloat { max(0, min(jump, growth)) }

    /// 이어 밀기로 아래로 내려 그릴 거리. `current`는 `travelled`를 따라가며 움직이는 값이다.
    static func followShift(travelled: CGFloat, current: CGFloat, limit: CGFloat) -> CGFloat {
        max(0, min(travelled - current, limit))
    }
}
