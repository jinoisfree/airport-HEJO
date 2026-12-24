// 방금 보낸 내 글을 화면에 보이게 하는 판정(chat-order-instant AC-05·10).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite struct OwnMessageScrollTests {
    private func row(_ id: String, user: Bool = false, local: Bool = false) -> ChatRow {
        ChatRow(
            id: id,
            message: Message(
                id: "server-\(id)", topicID: "t", seq: 1, authorKind: user ? .user : .agent, authorProfile: user ? nil : "atlas",
                text: "글", state: .completed, recipients: nil, createdAt: "2026-01-01T00:00:00Z", completedAt: nil),
            isLocal: local)
    }

    // AC-05: 화면용 id를 돌려주고, 끼어든 글은 마지막 행이 아니어도 찾는다.
    @Test func newestOwnRowIsNotAlwaysTheLastRow() {
        #expect(OwnMessageScroll.newestOwnRowID([]) == nil)
        #expect(OwnMessageScroll.newestOwnRowID([row("r")]) == nil)
        #expect(OwnMessageScroll.newestOwnRowID([row("q", user: true), row("n", user: true, local: true), row("r")]) == "n")
        #expect(OwnMessageScroll.newestOwnRowID([row("q", user: true), row("n", user: true), row("r")]) == "n", "서버 글로 바뀐 뒤")
        #expect(
            OwnMessageScroll.newestOwnRowID([row("q", user: true), row("n", user: true, local: true), row("r"), row("w", user: true)]) == "n",
            "답 뒤에 먼저 보낸 대기 글이 있음")
        #expect(
            OwnMessageScroll.newestOwnRowID([row("q", user: true), row("n", user: true, local: true), row("n2", user: true, local: true)])
                == "n2", "연달아 보냄")
    }

    // 다른 페이지를 받는 중에 부탁한 최신 다시 읽기는 무시된다. 끝난 뒤에 시작하고, 자기가 시작한 다시 읽기는 끊지 않는다.
    @Test func reloadWaitsForTheRunningPage() {
        for phase in [PageLoadPhase.loadingAbove, .loadingBelow] {
            #expect(!MessageScrollPolicy.canStart(.reloadLatest, phase: phase))
            #expect(MessageScrollPolicy.canStart(.latest, phase: phase))
        }
        for phase in [PageLoadPhase.idle, .reloading] { #expect(MessageScrollPolicy.canStart(.reloadLatest, phase: phase)) }
    }

    // AC-10
    @Test func followsHeightChangeOnlyWhilePinned() {
        func follows(_ previous: CGFloat?, _ current: CGFloat, pinned: Bool = true) -> Bool {
            OwnMessageScroll.followsHeightChange(previous: previous, current: current, pinnedToBottom: pinned)
        }
        #expect(follows(500, 480), "전달 줄이 생겨 줄었다")
        #expect(follows(480, 500), "입력칸이 낮아져 늘었다")
        #expect(!follows(500, 480, pinned: false), "위로 올려 읽는 중")
        #expect(!follows(nil, 500), "처음 잰 값")
        #expect(!follows(500, 500))
        #expect(!follows(500, 499.5), "반올림 차이")
    }
}
