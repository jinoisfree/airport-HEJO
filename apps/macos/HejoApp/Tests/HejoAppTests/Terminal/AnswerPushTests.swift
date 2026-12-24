// 나타내는 중인 답의 줄이 늘 때 위쪽 글을 이어 미는 규칙(AC-04·AC-08). 상자와 그리기 계산만 본다(실제 창은 `AnswerRevealWindowTests`).
import CoreGraphics
import Testing

@testable import HejoApp

@Suite @MainActor struct AnswerPushTests {
    /// 답 "r"을 따라가는 상자(행 높이 100, 맨 아래 좌표 500).
    private func following(canPush: Bool = true) -> BubbleEntranceTracker {
        let tracker = BubbleEntranceTracker()
        tracker.scrolled(top: 500)
        tracker.follow(last: "r", revealing: true, canPush: canPush)
        tracker.measured("r", height: 100)
        return tracker
    }

    /// 한 줄(20pt)이 늘어 이어 미는 중인 상자(높이 120, 좌표 520).
    private func pushing() -> BubbleEntranceTracker {
        let tracker = following()
        tracker.measured("r", height: 120)
        tracker.scrolled(top: 520, following: true)
        return tracker
    }

    /// 정착한 목록에 빈 직원 행 "r"의 첫 말풍선이 생겨 등장 밀기를 기다리는 상자(행 높이 30, 좌표 500).
    private func entering() -> BubbleEntranceTracker {
        let tracker = BubbleEntranceTracker()
        tracker.scrolled(top: 500)
        tracker.measured("r", height: 30)
        tracker.observe(.init(rows: [.init(id: "r", content: .blank)]), settled: true, reduceMotion: false, canPush: true)
        tracker.observe(.init(rows: [.init(id: "r", content: .bubble)]), settled: true, reduceMotion: false, canPush: true)
        tracker.follow(last: "r", revealing: true, canPush: true)
        return tracker
    }

    // AC-04
    @Test func eachNewLinePushesByItsHeight() {
        let tracker = pushing()
        #expect(tracker.push.travelled == 20)
        #expect(tracker.push.remainingLimit == 20)
        tracker.follow(last: "r", revealing: true, canPush: true)   // 목록을 다시 그려도 그대로다.
        tracker.measured("r", height: 160)
        #expect(tracker.push.travelled == 20, "목록이 움직이기 전에는 밀지 않는다")
        tracker.scrolled(top: 560, following: true)
        #expect(tracker.push.travelled == 60)
        #expect(tracker.push.remainingLimit == 60)
        #expect(tracker.push.step == .init(), "새 말풍선 등장 값은 건드리지 않는다")
    }

    // 게으른 목록은 어림 높이로 여러 번 나눠, 또는 실제보다 멀리 움직인다.
    @Test func splitAndOverestimatedScrollsPushOnlyTheGrowth() {
        let tracker = following()
        tracker.measured("r", height: 150)
        tracker.scrolled(top: 530, following: true)
        #expect(tracker.push.travelled == 30)
        tracker.scrolled(top: 525, following: true)
        #expect(tracker.push.travelled == 30, "위로 간 이동은 밀지 않는다")
        tracker.scrolled(top: 900, following: true)
        #expect(tracker.push.travelled == 50, "남은 20만 민다")
        tracker.scrolled(top: 950, following: true)
        #expect(tracker.push.travelled == 50, "늘어난 높이 없이 움직인 것은 밀지 않는다")
    }

    @Test func oneLongBlockIsLimited() {
        let tracker = following()
        tracker.measured("r", height: 700)
        tracker.scrolled(top: 1100, following: true)
        #expect(tracker.push.travelled == BubbleEntrance.maximumPush)
        tracker.measured("r", height: 720)
        tracker.scrolled(top: 1120, following: true)
        #expect(tracker.push.travelled == BubbleEntrance.maximumPush + 20)
        #expect(tracker.push.remainingLimit == BubbleEntrance.maximumPush)
    }

    @Test func shrinkingHeightCancelsUnusedGrowth() {
        let tracker = following()
        tracker.measured("r", height: 120)
        tracker.measured("r", height: 100)
        tracker.scrolled(top: 520, following: true)
        #expect(tracker.push.travelled == 0)
    }

    // AC-08: 글 아래에 다른 줄이 있다.
    @Test func rowsBelowPreventPushing() {
        let tracker = following(canPush: false)
        tracker.measured("r", height: 120)
        tracker.scrolled(top: 520, following: true)
        #expect(tracker.push.travelled == 0)
        #expect(tracker.push.remainingLimit == 0)
        tracker.measured("r", height: 140)
        tracker.follow(last: "r", revealing: true, canPush: true)
        tracker.scrolled(top: 540, following: true)
        #expect(tracker.push.travelled == 0, "밀 수 없을 때 늘어난 높이가 남았다")
    }

    // AC-08: 미는 중에 그런 줄이 생기면 바로 제자리다. 모아 둔 높이도 버린다.
    @Test func rowAppearingBelowStopsThePushAtOnce() {
        let tracker = pushing()
        tracker.measured("r", height: 140)
        tracker.follow(last: "r", revealing: true, canPush: false)
        #expect(tracker.push.remainingLimit == 0)
        tracker.follow(last: "r", revealing: true, canPush: true)
        tracker.scrolled(top: 540, following: true)
        #expect(tracker.push.remainingLimit == 0)
        #expect(tracker.push.travelled == 20)
    }

    // AC-08: 사용자가 직접 움직인 스크롤은 밀지 않고, 그 전에 모은 높이도 나중에 쓰지 않는다.
    @Test func userScrollDoesNotPush() {
        let tracker = following()
        tracker.measured("r", height: 160)
        tracker.scrolled(top: 510)
        #expect(tracker.push.travelled == 0)
        tracker.scrolled(top: 560, following: true)
        #expect(tracker.push.travelled == 0)
    }

    // AC-08: 나타내는 답이 없으면(동작 줄이기 포함) 밀지 않는다.
    @Test func noFollowedRowMeansNoPush() {
        let tracker = BubbleEntranceTracker()
        tracker.scrolled(top: 500)
        tracker.follow(last: "r", revealing: false, canPush: true)
        tracker.measured("r", height: 100)
        tracker.measured("r", height: 120)
        tracker.scrolled(top: 520, following: true)
        #expect(tracker.push.travelled == 0)
    }

    @Test func switchingToAnotherAnswerStopsAtOnce() {
        let tracker = pushing()
        tracker.measured("r", height: 140)
        tracker.follow(last: "s", revealing: true, canPush: true)
        #expect(tracker.push.remainingLimit == 0)
        tracker.scrolled(top: 540, following: true)
        #expect(tracker.push.travelled == 20, "앞 답이 늘린 높이가 남았다")
    }

    // 답이 끝나면 마지막 줄은 마저 밀고, 그 뒤 밀 수 없게 되면 바로 제자리다.
    @Test func finishingLetsTheLastLineSettle() {
        let tracker = pushing()
        tracker.measured("r", height: 140)
        tracker.follow(last: "r", revealing: false, canPush: true)
        #expect(tracker.push.remainingLimit == 20)
        tracker.scrolled(top: 540, following: true)
        #expect(tracker.push.travelled == 20, "끝난 답이 모아 둔 높이가 남았다")
        tracker.follow(last: "r", revealing: false, canPush: false)
        #expect(tracker.push.remainingLimit == 0)
    }

    @Test func entranceAndFollowingNeverPushTheSameMove() {
        let tracker = entering()
        tracker.measured("r", height: 60)
        tracker.scrolled(top: 530, following: true)
        #expect(tracker.push.step == .init(count: 1, distance: 30))
        #expect(tracker.push.travelled == 0, "등장 밀기가 맡은 이동을 또 밀었다")
        tracker.measured("r", height: 80)
        tracker.scrolled(top: 550, following: true)
        #expect(tracker.push.step.count == 1)
        #expect(tracker.push.travelled == 20)
    }

    // 이어 쓰는 답 아래에 새 행이 붙어 한 번에 움직이면 나눠 민다.
    @Test func entrancePushLeavesOnlyTheRestToFollowing() {
        let tracker = BubbleEntranceTracker()
        let reply = BubbleEntrance.Row(id: "r", content: .bubble)
        tracker.scrolled(top: 500)
        tracker.observe(.init(rows: [reply]), settled: true, reduceMotion: false, canPush: true)
        tracker.follow(last: "r", revealing: true, canPush: true)
        tracker.measured("r", height: 100)
        tracker.observe(.init(rows: [reply, .init(id: "n", content: .bubble)]), settled: true, reduceMotion: false, canPush: true)
        tracker.measured("n", height: 48)
        tracker.measured("r", height: 120)
        tracker.scrolled(top: 570, following: true)
        #expect(tracker.push.step == .init(count: 1, distance: 56))
        #expect(tracker.push.travelled == 14, "이동 70 − 등장 56")
    }

    // 답이 아직 나타나는 중에 아래로 내 글이나 빈 직원 행이 붙었다. 새 행은 밀리지 않으므로 답도 바로 제자리여야 겹치지 않는다.
    @Test(arguments: [false, true]) func rowAppendedBelowStopsAtOnce(revealing: Bool) {
        let tracker = pushing()
        tracker.follow(last: "n", revealing: revealing, canPush: true)
        #expect(tracker.push.remainingLimit == 0)
    }

    // 쓰는 중인 답 앞에 내 글이 끼어들었다(마지막 글은 그대로 답이다). 새 행은 밀리지 않으므로 바로 제자리로 두고, 그 글이 만든 이동은 밀지 않는다.
    @Test func interjectionStopsAtOnceAndOnlyTheAnswerIsFollowed() {
        let tracker = pushing()
        let question = BubbleEntrance.Row(id: "q", content: .bubble)
        let reply = BubbleEntrance.Row(id: "r", content: .bubble, isStreaming: true)
        tracker.observe(.init(rows: [question, reply]), settled: true, reduceMotion: false, canPush: true)
        #expect(tracker.push.remainingLimit == 20)
        tracker.observe(.init(rows: [question, .init(id: "n", content: .bubble), reply]), settled: true, reduceMotion: false, canPush: true)
        tracker.follow(last: "r", revealing: true, canPush: true)
        #expect(tracker.push.remainingLimit == 0)
        tracker.measured("n", height: 48)
        tracker.measured("r", height: 140)
        tracker.scrolled(top: 596, following: true)
        #expect(tracker.push.step == .init(), "끼어든 글은 목록을 밀지 않는다")
        #expect(tracker.push.travelled == 40, "이동 76 중 답이 늘린 20만 더 민다")
        #expect(tracker.push.remainingLimit == 20)
    }

    // 따라갈지는 목록이 정하므로, 밀지 않는 행과 마지막이 아닌 행의 증가도 알린다.
    @Test func growthOfEveryRowIsReported() {
        let tracker = BubbleEntranceTracker()
        var grown: [String] = []
        tracker.onRowGrowth = { grown.append($0) }
        tracker.follow(last: "r", revealing: true, canPush: false)
        tracker.measured("r", height: 100)
        #expect(grown.isEmpty, "처음 잰 높이")
        tracker.measured("r", height: 120)
        tracker.measured("r", height: 120)
        tracker.measured("r", height: 110)
        #expect(grown == ["r"], "그대로이거나 줄어든 높이")
        tracker.measured("other", height: 10)
        tracker.measured("other", height: 90)
        #expect(grown == ["r", "other"])

        let arriving = entering()
        arriving.onRowGrowth = { grown.append($0) }
        arriving.measured("r", height: 60)
        #expect(grown.count == 3, "등장 밀기가 맡은 높이도 목록은 따라가야 한다")
    }

    // 그리기 계산: 늘어난 순간에는 옛 자리, 끝은 제자리, 한도 0이면 바로 제자리다.
    @Test func shiftStartsAtTheOldPlaceAndEndsInPlace() {
        #expect(BubbleEntrance.followShift(travelled: 20, current: 0, limit: 20) == 20)
        #expect(BubbleEntrance.followShift(travelled: 20, current: 15, limit: 20) == 5)
        #expect(BubbleEntrance.followShift(travelled: 20, current: 20, limit: 20) == 0)
        #expect(BubbleEntrance.followShift(travelled: 20, current: 21, limit: 20) == 0, "위로 넘어가지 않는다")
        #expect(BubbleEntrance.followShift(travelled: 20, current: 5, limit: 0) == 0)
        // 5가 남았을 때 20이 더 늘면 정확히 20만큼만 더 내려 그린다(목록이 20 움직였으므로 눈에는 그대로다).
        #expect(BubbleEntrance.followShift(travelled: 40, current: 15, limit: 40) == 25)
        // 바로 멈춘 뒤(한도 0) 다시 늘어도 멈춘 거리가 되살아나지 않는다.
        #expect(BubbleEntrance.followShift(travelled: 40, current: 5, limit: 20) == 20)
    }
}
