import Testing

@testable import HejoApp

/// 행이 게으른 목록과 끝쪽 사이를 옮겨 가면 새로 만들어져 움직임과 읽던 자리를 잃는다. 언제 옮기지 않는지를 본다.
@MainActor @Suite struct MessageTailTests {
    private let ids = (1...40).map { "m\($0)" }
    private let tail = MessageTail()

    private func start(_ ids: [String], hasMoreBelow: Bool = false, lastGrows: Bool = false) -> Int {
        tail.start(in: ids, hasMoreBelow: hasMoreBelow, lastGrows: lastGrows)
    }

    // 여는 비용이 늘지 않으려면 받아 둔 글은 모두 게으른 목록에 있어야 한다.
    @Test func openedRowsAreLazyAndNewRowsAreNot() {
        #expect(start([]) == 0)
        #expect(start(ids) == 40)
        #expect(start(ids + ["n1"], lastGrows: true) == 40)
        #expect(start(ids + ["n1", "n2"]) == 40)
        #expect(start(ids + ["n1", "n2"]) == 40, "같은 목록에 다시 물었다")
        #expect(start(["p1", "p2"] + ids + ["n1", "n2"]) == 42, "위로 이어 받았다")
    }

    @Test func replyBeingWrittenWhenOpenedIsNotLazy() {
        #expect(start(ids, lastGrows: true) == 39)
        #expect(start(ids) == 39, "다 쓴 뒤에도 옮기지 않는다")
        #expect(start(ids + ["n1"]) == 39)
    }

    // 열 때부터 쓰는 중이던 답에 끼어든 글도 연 뒤에 붙은 글이다. 게으른 목록에 넣으면 지난 글을 다시 그려 보던 자리가 밀린다.
    @Test func interjectionBeforeTheOpenedReplyIsNotLazy() {
        let older = Array(ids.dropLast())
        #expect(start(ids, lastGrows: true) == 39)
        #expect(start(older + ["n1", "m40"], lastGrows: true) == 39)
        #expect(start(older + ["n1", "n2", "m40"], lastGrows: true) == 39, "두 번째 끼어들기")
        #expect(start(["p1"] + older + ["n1", "n2", "m40"]) == 40, "위로 이어 받았다")
    }

    // 연결이 끊겼다 이어지면 최신 글을 다시 받는다. 오래된 글이 빠졌거나 첫 글이 숨겨져도 남은 글은 그대로 둔다.
    @Test func rowsStayAfterReloadOrRemoval() {
        _ = start(ids)
        _ = start(ids + ["n1", "n2", "n3"])
        #expect(start(["n1", "n2", "n3", "n4"]) == 0)
        #expect(start(["x", "n2", "n3", "n4"]) == 1)
        #expect(start(ids) == 40, "남은 글이 없으면 처음부터")
        #expect(start(Array(ids.dropLast()) + ["n5"]) == 39, "마지막 지난 글이 지워진 자리에 새 글이 붙었다")
    }

    @Test func unknownEndKeepsEverythingLazy() {
        _ = start(ids)
        _ = start(ids + ["n1"])
        #expect(start(ids, hasMoreBelow: true) == 40)
        #expect(start(ids + ["n1", "n2"]) == 42, "이어 받은 페이지는 새 글이 아니다")
    }

    // 지난 글 자리가 비면 받아 둔 글을 모두 목록 밖으로 옮기고, 옮긴 자리도 그대로 둔다.
    @Test func blankScreenTakesEveryOlderRow() {
        #expect(!tail.takeOlder(), "아직 받은 글이 없다")
        #expect(start(ids) == 40)
        #expect(tail.takeOlder())
        #expect(start(ids) == 0)
        #expect(start(ids) == 0, "같은 목록에 다시 물었다")
        #expect(start(ids + ["n1"], lastGrows: true) == 0, "새 글이 붙었다")
        #expect(!tail.takeOlder(), "더 옮길 글이 없다")
        #expect(start(["p1", "p2"] + ids + ["n1"]) == 2, "위로 이어 받은 글은 게으른 목록에 둔다")
    }

    // 이미 끝쪽에 있는 답과 함께 둔다.
    @Test func blankScreenAboveTheOpenedReplyTakesRowsBeforeIt() {
        #expect(start(ids, lastGrows: true) == 39)
        #expect(tail.takeOlder())
        #expect(start(ids, lastGrows: true) == 0)
    }

    // 아래에 더 받을 글이 있으면 끝쪽이 없으므로 옮기지 않는다.
    @Test func nothingIsTakenWhileMoreRowsAreBelow() {
        #expect(start(ids) == 40)
        #expect(start(ids, hasMoreBelow: true) == 40)
        #expect(!tail.takeOlder())
        #expect(start(ids, hasMoreBelow: true) == 40)
    }
}
