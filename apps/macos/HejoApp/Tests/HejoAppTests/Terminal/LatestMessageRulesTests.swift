// '맨 아래로 가기' 버튼의 순수 규칙(T-L): 새 답 세기, 보임·눌림, 글자, 누를 때 밀어 올릴 거리.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite struct UnseenRepliesTests {
    /// `답:`으로 시작하는 id만 보이는 직원 답이고, 나머지(내 글, 글이 아직 없는 직원 행)는 답이 아니다.
    private func list(_ ids: [String], below: Bool = false) -> UnseenReplies.Snapshot {
        .init(rows: ids.map { .init(id: $0, isReply: $0.hasPrefix("답:")) }, hasMoreBelow: below)
    }

    private func rows(_ rows: [(String, Bool)]) -> UnseenReplies.Snapshot {
        .init(rows: rows.map { .init(id: $0.0, isReply: $0.1) })
    }

    /// 맨 아래에서 `snapshot`을 본 뒤 위로 올린 상태.
    private func reading(_ snapshot: UnseenReplies.Snapshot) -> UnseenReplies {
        var unseen = UnseenReplies()
        unseen.observe(snapshot, counting: false)
        return unseen
    }

    // MARK: 세는 것(AC-05)

    @Test func repliesAppendedWhileReadingAboveAreCounted() {
        var unseen = reading(list(["나:1", "답:1"]))
        unseen.observe(list(["나:1", "답:1"]), counting: true)
        #expect(unseen.count == 0, "올리기만 했다")
        unseen.observe(list(["나:1", "답:1", "답:2"]), counting: true)
        #expect(unseen.ids == ["답:2"])
        unseen.observe(list(["나:1", "답:1", "답:2", "답:3", "답:4"]), counting: true)
        #expect(unseen.ids == ["답:2", "답:3", "답:4"], "두 답이 한꺼번에 옴")
        #expect(unseen.count == 3)
    }

    @Test func aReplyBehindMyOwnMessageIsCountedOnce() {
        var unseen = reading(list(["답:1"]))
        unseen.observe(list(["답:1", "나:2"]), counting: true)
        #expect(unseen.count == 0)
        unseen.observe(list(["답:1", "나:2", "답:3"]), counting: true)
        #expect(unseen.ids == ["답:3"])

        var together = reading(list(["답:1"]))
        together.observe(list(["답:1", "나:2", "답:3"]), counting: true)
        #expect(together.ids == ["답:3"], "내 글과 답이 한꺼번에 옴")
    }

    @Test func aRunningRowIsCountedWhenItsTextFirstAppears() {
        var unseen = reading(rows([("q", false)]))
        unseen.observe(rows([("q", false), ("r", false)]), counting: true)
        #expect(unseen.count == 0, "글이 아직 없는 진행 중 행")
        unseen.observe(rows([("q", false), ("r", true)]), counting: true)
        #expect(unseen.ids == ["r"])

        // 맨 아래에서 이미 보던 진행 중 행도 글은 올린 뒤에 처음 나타났다. 끝 행이 아니어도 센다.
        var known = reading(rows([("q", false), ("r1", false), ("r2", true)]))
        known.observe(rows([("q", false), ("r1", true), ("r2", true)]), counting: true)
        #expect(known.ids == ["r1"])
    }

    @Test func reachingTheBottomClearsAndCountingStartsAgainFromZero() {
        var unseen = reading(list(["답:1"]))
        unseen.observe(list(["답:1", "답:2"]), counting: true)
        #expect(unseen.count == 1)
        unseen.clear()
        #expect(unseen.count == 0)
        unseen.observe(list(["답:1", "답:2"]), counting: true)
        #expect(unseen.count == 0, "본 답을 다시 올린 뒤에 또 세지 않는다")
        unseen.observe(list(["답:1", "답:2", "답:3"]), counting: true)
        #expect(unseen.ids == ["답:3"], "기준은 남아 있어 그다음 답부터 센다")
    }

    @Test func notCountingClearsAndMovesTheBaseline() {
        var unseen = reading(list(["답:1"]))
        unseen.observe(list(["답:1", "답:2"]), counting: true)
        unseen.observe(list(["답:1", "답:2", "답:3"]), counting: false)
        #expect(unseen.count == 0)
        unseen.observe(list(["답:1", "답:2", "답:3"]), counting: true)
        #expect(unseen.count == 0, "맨 아래에서 본 답")
        unseen.observe(list(["답:1", "답:2", "답:3", "답:4"]), counting: true)
        #expect(unseen.ids == ["답:4"])
    }

    @Test func observingTheSameListAgainChangesNothing() {
        var unseen = reading(list(["답:1"]))
        let current = list(["답:1", "답:2"])
        unseen.observe(current, counting: true)
        let once = unseen
        for _ in 0..<3 { unseen.observe(current, counting: true) }
        #expect(unseen == once)
        #expect(unseen.ids == ["답:2"])
    }

    // 재연결: 최신 페이지로 통째로 바뀌어 앞쪽 글이 빠져도, 알던 글이 남아 있으면 그 뒤의 답을 센다.
    @Test func repliesFoundAfterReconnectingAreCounted() {
        var unseen = reading(list(["답:1", "답:2", "답:3"]))
        unseen.observe(list(["답:2", "답:3", "나:4", "답:5", "답:6"]), counting: true)
        #expect(unseen.ids == ["답:5", "답:6"])
    }

    // MARK: 빼는 것

    @Test func deletedAndHiddenRepliesAreRemoved() {
        var unseen = reading(rows([("a", true)]))
        unseen.observe(rows([("a", true), ("b", true), ("c", true), ("d", true)]), counting: true)
        #expect(unseen.count == 3)
        unseen.observe(rows([("a", true), ("c", true), ("d", true)]), counting: true)
        #expect(unseen.ids == ["c", "d"], "삭제된 답")
        unseen.observe(rows([("a", true), ("c", false), ("d", true)]), counting: true)
        #expect(unseen.ids == ["d"], "조용한 답으로 바뀜")
    }

    @Test func aReplyAppendedAsTheLastKnownRowIsDeletedIsStillCounted() {
        var unseen = reading(list(["답:1", "답:2"]))
        unseen.observe(list(["답:1", "답:3"]), counting: true)
        #expect(unseen.ids == ["답:3"])
    }

    // MARK: 세지 않는 것(AC-06)

    @Test func openingAListIsNotCounted() {
        var unseen = UnseenReplies()
        unseen.observe(list(["답:1", "답:2"]), counting: true)
        #expect(unseen.count == 0, "처음 연 화면의 글")

        var empty = reading(list([]))
        empty.observe(list(["답:1"]), counting: true)
        #expect(empty.count == 0, "빈 목록의 첫 글")

        var replaced = reading(list(["답:1", "답:2"]))
        replaced.observe(list(["답:8", "답:9"]), counting: true)
        #expect(replaced.count == 0, "아는 글이 하나도 없는 교체")
        replaced.observe(list(["답:8", "답:9", "답:10"]), counting: true)
        #expect(replaced.ids == ["답:10"], "바뀐 목록이 새 기준이 된다")
    }

    @Test func olderPagesAreNotCounted() {
        var unseen = reading(list(["답:5", "나:6"]))
        unseen.observe(list(["답:3", "답:4", "답:5", "나:6"]), counting: true)
        #expect(unseen.count == 0, "위쪽 지난 글")
        unseen.observe(list(["답:1", "답:2", "답:3", "답:4", "답:5", "나:6", "답:7"]), counting: true)
        #expect(unseen.ids == ["답:7"], "지난 글과 새 답이 함께 붙음")
    }

    @Test func pagesLoadedBelowOnlyMoveTheBaseline() {
        var unseen = reading(list(["답:1", "답:2"], below: true))
        unseen.observe(list(["답:1", "답:2", "답:3"], below: true), counting: true)
        #expect(unseen.count == 0, "아래쪽 이어 받기(더 남음)")
        unseen.observe(list(["답:1", "답:2", "답:3", "답:4"]), counting: true)
        #expect(unseen.count == 0, "아래쪽 이어 받기(끝에 닿음)")
        unseen.observe(list(["답:1", "답:2", "답:3", "답:4", "답:5"]), counting: true)
        #expect(unseen.ids == ["답:5"], "끝에 닿은 뒤에 온 답")
    }

    // 최신 페이지를 메모리에서 내려도 이미 센 답은 남고, 다시 끝까지 받으면 목록에 있는 것만 남는다.
    @Test func countSurvivesWhileTheLatestPageIsUnloaded() {
        var unseen = reading(list(["답:1"]))
        unseen.observe(list(["답:1", "답:2", "답:3"]), counting: true)
        unseen.observe(list(["답:0", "답:1"], below: true), counting: true)
        #expect(unseen.ids == ["답:2", "답:3"])
        unseen.observe(list(["답:0", "답:1", "답:3", "답:4"]), counting: true)
        #expect(unseen.ids == ["답:3"], "내린 동안 온 답:4는 세지 않고, 지워진 답:2는 뺀다")
    }

    // MARK: 실제 메시지에서 뽑기(AC-05·06)

    private func message(
        _ id: String, user: Bool = false, text: String, state: MessageState = .completed, card: CustomerCard? = nil
    ) -> Message {
        Message(
            id: id, topicID: "t", seq: 1, authorKind: user ? .user : .agent, authorProfile: user ? nil : "atlas",
            text: text, state: state, createdAt: "2026-01-01T00:00:00Z", card: card)
    }

    private func state(_ messages: [Message], below: Bool = false) -> ListState<Message> {
        var state = ListState<Message>()
        state.items = messages
        state.hasMoreBelow = below
        return state
    }

    @Test func snapshotMarksOnlyVisibleStaffReplies() {
        let card = CustomerCard(cards: [.composed(sections: [.init(items: [.text(role: .body, text: "문의", tone: nil)])])])
        let snapshot = UnseenReplies.snapshot(of: state([
            message("mine", user: true, text: "질문"),
            message("answer", text: "답"),
            message("silent", text: " [SILENT]\n"),
            message("waiting", text: "", state: .streaming),
            message("writing", text: "가", state: .streaming),
            message("failed", text: "", state: .failed),
            message("card", text: "", card: card),
        ]))
        #expect(snapshot == rows([
            ("mine", false), ("answer", true), ("silent", false), ("waiting", false), ("writing", true), ("failed", true), ("card", true),
        ]))
        #expect(UnseenReplies.snapshot(of: state([], below: true)) == .init(rows: [], hasMoreBelow: true))
    }

    @Test func aStreamingReplyIsCountedOnceHoweverLongItGrows() {
        let question = message("q", user: true, text: "질문")
        var unseen = reading(UnseenReplies.snapshot(of: state([question])))
        var counts: [Int] = []
        let steps: [(String, MessageState)] = [("", .streaming), ("가", .streaming), ("가나다", .streaming), ("가나다라", .completed)]
        for (text, phase) in steps {
            unseen.observe(UnseenReplies.snapshot(of: state([question, message("r", text: text, state: phase)])), counting: true)
            counts.append(unseen.count)
        }
        #expect(counts == [0, 1, 1, 1])

        // 맨 아래에서 이미 글이 보이던 답은 올린 뒤 길어져도 새 답이 아니다.
        var seen = reading(UnseenReplies.snapshot(of: state([question, message("r", text: "가", state: .streaming)])))
        seen.observe(UnseenReplies.snapshot(of: state([question, message("r", text: "가나다")])), counting: true)
        #expect(seen.count == 0)
    }
}

@Suite struct LatestMessageRulesTests {
    // AC-02·03·07의 판정
    @Test func visibility() {
        #expect(LatestMessageRules.isVisible(pinnedToBottom: false, hasMoreBelow: false, following: false))
        #expect(!LatestMessageRules.isVisible(pinnedToBottom: true, hasMoreBelow: false, following: false))
        #expect(!LatestMessageRules.isVisible(pinnedToBottom: false, hasMoreBelow: false, following: true), "누른 뒤 내려가는 동안")
        #expect(!LatestMessageRules.isVisible(pinnedToBottom: true, hasMoreBelow: false, following: true))
        for pinned in [false, true] {
            for following in [false, true] {
                #expect(LatestMessageRules.isVisible(pinnedToBottom: pinned, hasMoreBelow: true, following: following))
            }
        }
    }

    // AC-07: 최신 글이 메모리에 있으면 지난 글을 불러오는 중에도 눌린다.
    @Test func enabledWhileOlderPagesLoadOnlyWhenTheLatestIsInMemory() {
        #expect(LatestMessageRules.isEnabled(phase: .idle, hasMoreBelow: false, following: false))
        #expect(LatestMessageRules.isEnabled(phase: .idle, hasMoreBelow: true, following: false))
        #expect(LatestMessageRules.isEnabled(phase: .loadingAbove, hasMoreBelow: false, following: false))
        #expect(!LatestMessageRules.isEnabled(phase: .loadingAbove, hasMoreBelow: true, following: false))
        for phase in [PageLoadPhase.loadingInitial, .reloading, .loadingBelow] {
            for below in [false, true] {
                #expect(!LatestMessageRules.isEnabled(phase: phase, hasMoreBelow: below, following: false), "\(phase)")
            }
        }
        for phase in [PageLoadPhase.idle, .loadingAbove] {
            #expect(!LatestMessageRules.isEnabled(phase: phase, hasMoreBelow: false, following: true), "이미 내려가는 중")
        }
    }

    // AC-08: 정착하지 못했어도 첫 페이지가 있고 불러오기가 실패했으면 자리를 둔다.
    @Test func mountedWhenSettledOrWhenLoadingFailed() {
        func mounted(_ settled: Bool, _ loaded: Bool, _ failed: Bool, focusing: Bool = false) -> Bool {
            LatestMessageRules.isMounted(settled: settled, focusing: focusing, hasLoadedInitialPage: loaded, failed: failed)
        }
        #expect(mounted(true, true, false))
        #expect(mounted(true, true, true))
        #expect(mounted(false, true, true))
        #expect(!mounted(false, true, false), "정착하기 전")
        #expect(!mounted(false, false, true), "첫 페이지부터 실패해 보일 글이 없음")
        #expect(!mounted(true, true, false, focusing: true))
        #expect(!mounted(false, true, true, focusing: true))
    }

    // AC-05·09
    @Test(arguments: [
        (0, "맨 아래", "맨 아래로 가기"),
        (1, "새 답 1개", "새 답 1개, 맨 아래로 가기"),
        (99, "새 답 99개", "새 답 99개, 맨 아래로 가기"),
        (100, "새 답 99+개", "새 답 99+개, 맨 아래로 가기"),
        (1234, "새 답 99+개", "새 답 99+개, 맨 아래로 가기"),
    ])
    func words(count: Int, title: String, label: String) {
        #expect(LatestMessageRules.title(newReplies: count) == title)
        #expect(LatestMessageRules.accessibilityLabel(newReplies: count) == label)
    }
}

// AC-04
@Suite struct LatestGlideTests {
    private let start = ContinuousClock.now

    private func armed() -> LatestGlide {
        var glide = LatestGlide()
        glide.arm(now: start)
        return glide
    }

    @Test func givesTheFirstDownwardMoveOnlyOnce() {
        var glide = armed()
        #expect(glide.take(from: 100, to: 124, now: start) == 24)
        #expect(glide.take(from: 124, to: 150, now: start) == nil)
        glide.arm(now: start)
        #expect(glide.take(from: 150, to: 160, now: start) == 10, "다시 누르면 다시 낸다")
    }

    @Test(arguments: [(59, 59), (60, 60), (61, 60), (5000, 60)] as [(CGFloat, CGFloat)])
    func neverExceedsTheLimit(move: CGFloat, expected: CGFloat) {
        var glide = armed()
        #expect(glide.take(from: 0, to: move, now: start) == expected)
    }

    @Test func nothingWithoutArming() {
        var glide = LatestGlide()
        #expect(glide.take(from: 0, to: 40, now: start) == nil)
    }

    @Test func movingUpCancelsTheGlide() {
        var glide = armed()
        #expect(glide.take(from: 100, to: 80, now: start) == nil)
        #expect(glide.take(from: 80, to: 120, now: start) == nil, "사용자가 올린 뒤의 이동")
    }

    // 누르는 순간 새 답이 함께 와 새 말풍선이 같은 이동을 밀었다. 실제 창에서는 두 이동을 겹치게 만들 수 없어 여기서 본다.
    @Test func aMoveTheNewBubblePushedUsesUpTheGlide() {
        var glide = armed()
        #expect(glide.take(from: 100, to: 140, alreadyPushed: true, now: start) == nil)
        #expect(glide.take(from: 140, to: 180, now: start) == nil, "남은 것이 다음 이동에서 뒤늦게 밀면 안 된다")
    }

    // 나타내는 중인 답이 늘어난 만큼 이어 민 이동이면 남은 거리만 민다. 둘을 더해도 이동 거리와 한도를 넘지 않는다.
    @Test(arguments: [(600, 20, 40), (50, 20, 30), (20, 20, nil), (600, 100, nil)] as [(CGFloat, CGFloat, CGFloat?)])
    func aMoveTheGrowingAnswerFollowedIsNotPushedTwice(move: CGFloat, followed: CGFloat, expected: CGFloat?) {
        var glide = armed()
        #expect(glide.take(from: 100, to: 100 + move, followed: followed, now: start) == expected)
        #expect(glide.take(from: 700, to: 740, now: start) == nil, "남은 것이 다음 이동에서 뒤늦게 밀면 안 된다")
    }

    @Test func onlyMovesBeforeTheDeadlineCount() {
        var inside = armed()
        #expect(inside.take(from: 0, to: 40, now: start + .milliseconds(499)) == 40)
        var late = armed()
        #expect(late.take(from: 0, to: 40, now: start + .milliseconds(500)) == nil)
        #expect(late == LatestGlide(), "기한이 지나면 풀린다")
    }

    // 이동 거리를 알 수 없거나 그대로인 호출은 '처음 커진 이동'이 아니므로 걸어 둔 것을 쓰지 않는다.
    @Test func unknownOrUnchangedPositionsKeepItArmed() {
        var glide = armed()
        #expect(glide.take(from: nil, to: 40, now: start) == nil)
        #expect(glide.take(from: 40, to: 40, now: start) == nil)
        #expect(glide.take(from: 40, to: 70, now: start) == 30)
    }
}
