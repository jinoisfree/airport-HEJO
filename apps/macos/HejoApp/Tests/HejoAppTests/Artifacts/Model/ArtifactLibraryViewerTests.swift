import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("아티팩트 상태 모델: 열어 보기와 고치기")
@MainActor
struct ArtifactLibraryViewerTests {
    // MARK: 열기

    @Test func 열면_열어_봄을_알리고_배지와_벨트에서_빠지고_대화를_맞춘다() async {
        let bench = LibraryBench([LibraryBench.artifact("new", unread: true, version: 2), LibraryBench.artifact("old")])
        await bench.appear()
        await bench.library.open("new")
        let library = bench.library
        #expect(library.opened?.artifact.id == "new")
        #expect(library.shownVersion?.content == "내용 new 2")
        #expect(library.openingID == nil)
        #expect(bench.server.calls == ["detail new", "batch open new"])
        #expect(library.counts.unread == 0)
        #expect(library.belt.unread.isEmpty)
        #expect(library.items.map(\.id) == ["new", "old"])
        #expect(bench.host.calls == ["show top_new"])
        library.close()
        #expect(library.opened == nil)
        #expect(library.shownVersion == nil)
    }

    @Test func 이미_본_것은_다시_알리지_않고_지워진_대화는_맞추지_않는다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", version: 3)])
        bench.server.change("a") { $0.topicID = nil }
        bench.server.blocks = ["a": .topicDeleted]
        await bench.appear()
        await bench.library.open("a", version: 1)
        #expect(bench.library.shownVersion?.version == 1)
        #expect(!bench.library.showsLatest)
        #expect(bench.server.calls == ["detail a", "content a 1"])
        #expect(bench.host.calls.isEmpty)
    }

    @Test func 늦게_온_상세와_판은_지금_보는_것을_덮지_않는다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", version: 3), LibraryBench.artifact("b")])
        await bench.appear()
        let library = bench.library
        bench.server.hold = { ["detail a", "content a 1"].contains($0) }
        let slow = Task { await library.open("a") }
        #expect(await waitUntil { bench.server.isHolding("detail a") })
        #expect(library.openingID == "a")
        await library.open("b")
        bench.server.release("detail a")
        await slow.value
        #expect(library.opened?.artifact.id == "b")
        #expect(library.openingID == nil)
        #expect(bench.host.calls == ["show top_b"])

        bench.server.hold = { $0 == "content a 1" }
        await library.open("a")
        let first = Task { await library.show(version: 1) }
        #expect(await waitUntil { bench.server.isHolding("content a 1") })
        await library.show(version: 2)
        bench.server.release("content a 1")
        await first.value
        #expect(library.shownVersion?.version == 2)
    }

    @Test func 없는_것은_알리고_목록을_다시_읽는다() async {
        let bench = LibraryBench([LibraryBench.artifact("a"), LibraryBench.artifact("gone")])
        await bench.appear()
        bench.server.stored.removeLast()
        await bench.library.open("gone")
        #expect(bench.library.openError == "없거나 완전히 지워진 결과물이에요")
        #expect(bench.library.opened == nil)
        #expect(bench.library.openingID == nil)
        #expect(bench.library.items.map(\.id) == ["a"])
    }

    @Test func 판_내용은_서른_개까지만_기억한다() async throws {
        let bench = LibraryBench([LibraryBench.artifact("a", version: 40)])
        await bench.appear()
        for version in 1...31 { _ = try await bench.library.content("a", version: version) }
        bench.server.forgetCalls()
        _ = try await bench.library.content("a", version: 31)
        _ = try await bench.library.content("a", version: 2)
        #expect(bench.server.calls.isEmpty)
        _ = try await bench.library.content("a", version: 1)
        #expect(bench.server.calls == ["content a 1"])
    }

    // MARK: 이전·다음

    @Test func 이전_다음은_연_순간의_화면_순서로_움직인다() async {
        // 서버 순서는 a, 새것 n1, b, 새것 n2. 화면은 벨트(n1, n2) 다음에 목록(a, b)이다.
        let bench = LibraryBench([
            LibraryBench.artifact("a"), LibraryBench.artifact("n1", unread: true),
            LibraryBench.artifact("b"), LibraryBench.artifact("n2", unread: true),
        ])
        await bench.appear()
        let library = bench.library
        #expect(!library.canStep(1))
        await library.open("n1")
        #expect(!library.canStep(-1))
        var seen: [String] = []
        while library.canStep(1), seen.count < 9 {
            await library.step(1)
            seen.append(library.opened?.artifact.id ?? "-")
        }
        #expect(seen == ["n2", "a", "b"])
        await library.step(-1)
        #expect(library.opened?.artifact.id == "a")
        await library.refresh()
        #expect(library.canStep(-1))
        await library.step(-1)
        #expect(library.opened?.artifact.id == "n2")
    }

    @Test func 끝에서_더_있으면_읽고_넘어간다() async {
        let bench = LibraryBench(LibraryBench.many(41))
        await bench.appear()
        await bench.library.open("a40")
        #expect(bench.library.canStep(1))
        await bench.library.step(1)
        #expect(bench.library.opened?.artifact.id == "a41")
        #expect(!bench.library.canStep(1))
        await bench.library.step(1)
        #expect(bench.library.opened?.artifact.id == "a41")
    }

    // MARK: 직접 고치기

    private func editing(_ bench: LibraryBench) async -> ArtifactLibrary {
        await bench.appear()
        await bench.library.open("a")
        bench.library.beginEditing()
        bench.library.editing?.text = "고친 글"
        return bench.library
    }

    @Test func 쓰던_글이_있으면_떠나는_동작을_미루고_답에_따라_움직인다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", version: 2), LibraryBench.artifact("b")])
        let library = await editing(bench)
        await library.open("b")
        #expect(library.leavePending)
        #expect(library.opened?.artifact.id == "a")
        await library.resolveLeave(discard: false)
        #expect(!library.leavePending)
        #expect(library.editing?.text == "고친 글")

        await library.show(version: 1)
        #expect(library.leavePending)
        #expect(library.shownVersion?.version == 2)
        await library.step(1)
        #expect(library.leavePending)
        await library.resolveLeave(discard: true)
        #expect(library.opened?.artifact.id == "b")
        #expect(library.editing == nil)

        library.beginEditing()
        library.editing?.text = "또 고친 글"
        library.close()
        #expect(library.leavePending)
        #expect(library.opened != nil)
        await library.resolveLeave(discard: true)
        #expect(library.opened == nil)

        await library.open("b")
        library.beginEditing()
        library.cancelEditing()
        #expect(library.editing == nil)
        #expect(!library.leavePending)
    }

    @Test func 최신_문서와_표만_고칠_수_있다() async {
        let bench = LibraryBench([
            LibraryBench.artifact("doc", version: 2), LibraryBench.artifact("tab", kind: .table),
            LibraryBench.artifact("web", kind: .web), LibraryBench.artifact("pdf", kind: .file),
        ])
        await bench.appear()
        for (id, version, allowed) in [("doc", nil, true), ("doc", 1, false), ("tab", nil, true), ("web", nil, false), ("pdf", nil, false)] as [(String, Int?, Bool)] {
            await bench.library.open(id, version: version)
            bench.library.beginEditing()
            #expect((bench.library.editing != nil) == allowed, "\(id)")
        }
    }

    @Test func 저장하면_다음_판을_보이고_고치기를_마친다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", version: 2)])
        let library = await editing(bench)
        #expect(await library.saveEdit() == .saved)
        #expect(bench.server.calls.contains("write a base=2 content=고친 글"))
        #expect(library.editing == nil)
        #expect(library.shownVersion?.version == 3)
        #expect(library.shownVersion?.content == "고친 글")
        #expect(library.notice?.text == "3판으로 저장했어요")
    }

    @Test func 저장이_막혀도_쓰던_글이_남는다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", version: 2)])
        let library = await editing(bench)
        bench.server.failures = ["write": LibraryServerDouble.conflict("artifact_version_conflict", ["version": .number(5)])]
        #expect(await library.saveEdit() == .conflict(latest: 5))
        bench.server.failures = ["write": LibraryServerDouble.conflict("artifact_busy")]
        #expect(await library.saveEdit() == .busy)
        bench.server.failures = ["write": LibraryServerDouble.offline]
        guard case .failed = await library.saveEdit() else {
            Issue.record("연결 실패는 failed여야 한다")
            return
        }
        #expect(library.editing?.text == "고친 글")
        library.editing?.text = String(repeating: "가", count: 100_001)
        bench.server.failures = [:]
        bench.server.forgetCalls()
        #expect(await library.saveEdit() == .failed("1자를 줄여야 저장할 수 있어요"))
        #expect(bench.server.count("write") == 0)
    }

    @Test func 다시_읽기와_새_판이_쓰던_글을_지우지_않는다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", version: 2)])
        let library = await editing(bench)
        bench.server.change("a") { $0.version = 3 }
        library.handle(LibraryBench.completed(topic: "top_a", artifacts: [LibraryBench.made("a", version: 3)]))
        #expect(await waitUntil { library.opened?.artifact.version == 3 })
        await library.refresh()
        #expect(library.editing?.text == "고친 글")
        #expect(library.editing?.baseVersion == 2)
        #expect(library.shownVersion?.version == 2)
    }

    @Test func 되돌리면_그_내용의_새_판이_보인다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", version: 3)])
        await bench.appear()
        await bench.library.open("a", version: 1)
        await bench.library.revert(to: 1)
        #expect(bench.server.calls.contains("write a base=3 revert=1"))
        #expect(bench.library.shownVersion?.version == 4)
        #expect(bench.library.shownVersion?.content == "내용 a 1")
        #expect(bench.library.notice?.text == "1판 내용으로 4판을 만들었어요")
    }

    // MARK: 직원에게 고치기

    @Test(arguments: [
        (ArtifactReviseBlock.trashed, "지운 결과물이에요. 되살리면 고칠 수 있어요"),
        (.topicDeleted, "이 결과물이 나온 대화가 지워져 고쳐 달라고 할 수 없어요"),
        (.topicArchived, "보관한 대화예요. 보관을 풀면 고칠 수 있어요"),
        (.notMember, "이 직원이 프로젝트에서 빠져 고칠 수 없어요"),
        (.unknown, "지금은 고칠 수 없어요"),
    ])
    func 막힌_까닭을_보이고_맥락을_붙이지_않는다(block: ArtifactReviseBlock, text: String) async {
        let bench = LibraryBench([LibraryBench.artifact("a")])
        bench.server.blocks = ["a": block]
        await bench.appear()
        await bench.library.open("a")
        #expect(bench.library.reviseLock == text)
        #expect(bench.library.outgoing(topicID: "top_a") == nil)
    }

    @Test func 보내는_글에는_최신_판과_고른_부분이_붙고_보낸_뒤_고치는_중이_된다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", version: 3, profile: "nova")])
        await bench.appear()
        let library = bench.library
        #expect(library.outgoing(topicID: "top_a") == nil)
        await library.open("a", version: 2)
        library.quote = String(repeating: "나", count: 4_100)
        let outgoing = library.outgoing(topicID: "top_a")
        #expect(outgoing?.context == .revise(artifactID: "a", version: 3, quote: String(repeating: "나", count: 4_000)))
        #expect(outgoing?.profile == "nova")
        #expect(library.outgoing(topicID: "top_other") == nil)
        library.isVisible = false
        #expect(library.outgoing(topicID: "top_a") == nil)
        library.isVisible = true

        bench.server.requests = [ArtifactFixtureModel.request("m1", "가", .working, mode: .revise, artifactID: "a")]
        let taken = library.takeQuote()
        #expect(library.quote == nil)
        #expect(!library.returnQuote(taken, of: .revise(artifactID: "a", version: 2, quote: nil)))
        #expect(library.quote == nil, "다른 판을 고치던 글이다")
        #expect(library.returnQuote(taken, of: outgoing?.context))
        #expect(library.quote == taken && taken != nil)
        library.quote = "새로 고른 글"
        #expect(!library.returnQuote(taken, of: outgoing?.context))
        #expect(library.quote == "새로 고른 글")
        #expect(library.takeQuote() == "새로 고른 글")
        library.sent()
        #expect(await waitUntil { library.working?.messageID == "m1" })
        #expect(library.reviseLock == "지금 고치고 있어요. 끝나면 보낼 수 있어요")
        #expect(library.outgoing(topicID: "top_a") == nil)

        bench.server.requests = []
        await library.stopRevising()
        #expect(bench.host.calls.last == "stop top_HJ042 nova")
        #expect(library.working == nil)
    }

    @Test func 새_판은_최신을_보던_때만_바로_보인다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", version: 2)])
        await bench.appear()
        let library = bench.library
        await library.open("a")
        bench.server.change("a") { $0.version = 3 }
        library.handle(LibraryBench.completed(topic: "top_a", artifacts: [LibraryBench.made("a", version: 3)]))
        #expect(await waitUntil { library.shownVersion?.version == 3 })
        #expect(await waitUntil { bench.server.calls.contains("batch open a") && library.counts.unread == 0 })

        await library.show(version: 1)
        bench.server.change("a") { $0.version = 4 }
        library.handle(LibraryBench.completed(topic: "top_a", artifacts: [LibraryBench.made("a", version: 4)]))
        #expect(await waitUntil { library.opened?.artifact.version == 4 })
        await bench.settle()
        #expect(library.shownVersion?.version == 1)
        #expect(library.counts.unread == 1)
        await library.show(version: 4)
        #expect(library.shownVersion?.version == 4)
        #expect(library.counts.unread == 0)
    }
}
