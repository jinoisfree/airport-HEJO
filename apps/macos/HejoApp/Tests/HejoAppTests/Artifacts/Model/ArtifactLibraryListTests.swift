import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("아티팩트 상태 모델: 목록과 연결")
@MainActor
struct ArtifactLibraryListTests {
    private func ids(_ artifacts: [Artifact]) -> [String] { artifacts.map(\.id) }

    // MARK: 조건

    @Test func 조건과_정렬은_그대로_서버에_간다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", kind: .table)])
        await bench.appear()
        bench.library.query = ArtifactQuery(projectID: "prj_2", kind: .table, scope: .pinned, sort: .title)
        #expect(await waitUntil { bench.server.calls == ["list project=prj_2 kind=table view=pinned sort=title"] })
        #expect(await waitUntil { bench.library.phase == .ready })
        #expect(bench.library.items.isEmpty)
        #expect(bench.library.total == 0)
        #expect(bench.library.counts.all == 1)
    }

    @Test func 검색은_입력이_멎은_뒤_한_번만_보내고_이름이_걸린_직원을_함께_보낸다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", profile: "atlas")], heldPauses: true)
        await bench.appear()
        for text in ["아", "아틀", "아틀라 "] { bench.library.query.search = text }
        #expect(await waitUntil { bench.pauses.asked.contains(.milliseconds(250)) })
        await bench.settle()
        #expect(bench.server.calls.isEmpty)
        bench.pauses.pass()
        // atlas는 지금 어느 게이트에도 없지만 목록에서 본 직원이다.
        #expect(await waitUntil { bench.server.calls == ["list q=아틀라 profiles=atlas"] })
        await bench.settle()
        #expect(bench.server.count("list") == 1)
    }

    @Test func 너무_긴_검색어는_보내지_않고_알린다() async {
        let bench = LibraryBench()
        await bench.appear()
        bench.library.query.search = String(repeating: "가", count: 201)
        #expect(await waitUntil { bench.library.phase == .failed("검색어는 200자까지 쓸 수 있어요") })
        #expect(bench.server.calls.isEmpty)
    }

    @Test func 늦게_온_옛_조건의_목록은_새_목록을_덮지_않는다() async {
        let bench = LibraryBench([LibraryBench.artifact("doc"), LibraryBench.artifact("tab", kind: .table)])
        await bench.appear()
        bench.server.hold = { $0 == "list kind=document" }
        bench.library.query.kind = .document
        #expect(await waitUntil { bench.server.isHolding("list kind=document") })
        bench.library.query.kind = .table
        #expect(await waitUntil { ids(bench.library.items) == ["tab"] })
        bench.server.release("list kind=document")
        await bench.settle()
        #expect(ids(bench.library.items) == ["tab"])
        #expect(bench.library.total == 1)
        #expect(bench.library.phase == .ready)
    }

    @Test func 다시_읽는_동안_목록이_남고_조건이_바뀔_때만_읽는_중이다() async {
        let bench = LibraryBench([LibraryBench.artifact("a")])
        #expect(bench.library.phase == .loading)
        await bench.appear()
        bench.server.hold = { $0 == "list" || $0 == "list kind=table" }
        let again = Task { await bench.library.refresh() }
        #expect(await waitUntil { bench.server.isHolding("list") })
        #expect(bench.library.phase == .ready)
        #expect(ids(bench.library.items) == ["a"])
        bench.server.release("list")
        await again.value
        bench.library.query.kind = .table
        #expect(bench.library.phase == .loading)
        #expect(ids(bench.library.items) == ["a"])
        #expect(await waitUntil { bench.server.isHolding("list kind=table") })
        bench.server.release("list kind=table")
        #expect(await waitUntil { bench.library.phase == .ready })
        #expect(bench.library.items.isEmpty)
    }

    // MARK: 이어 읽기

    @Test func 마흔_개씩_이어_읽는다() async {
        let bench = LibraryBench(LibraryBench.many(95))
        await bench.appear()
        #expect(bench.library.items.count == 40)
        #expect(bench.library.total == 95)
        #expect(bench.library.hasMore)
        // 화면이 두 번 불러도 한 번만 읽는다.
        async let one: Void = bench.library.loadMore()
        async let two: Void = bench.library.loadMore()
        _ = await (one, two)
        #expect(bench.library.items.count == 80)
        #expect(bench.server.calls == ["list after=40"])
        await bench.library.loadMore()
        #expect(ids(bench.library.items) == (1...95).map { "a\($0)" })
        #expect(!bench.library.hasMore)
        await bench.library.loadMore()
        #expect(bench.server.count("list after") == 2)
    }

    @Test func 다시_읽어도_펼쳐_둔_만큼_남는다() async {
        let bench = LibraryBench(LibraryBench.many(95))
        await bench.appear()
        await bench.library.loadMore()
        await bench.library.refresh()
        #expect(bench.library.items.count == 80)
        #expect(bench.library.hasMore)
    }

    @Test func 커서가_만료되면_처음부터_다시_읽는다() async {
        let bench = LibraryBench(LibraryBench.many(60))
        await bench.appear()
        bench.server.failures = ["list after=40": LibraryServerDouble.expired]
        await bench.library.loadMore()
        #expect(bench.server.calls.prefix(2) == ["list after=40", "list"] || bench.server.calls.prefix(2) == ["list after=40", "list view=unread"])
        #expect(bench.library.phase == .ready)
        #expect(bench.library.items.count == 40)
        bench.server.failures = [:]
        await bench.library.loadMore()
        #expect(bench.library.items.count == 60)
    }

    @Test func 첫_쪽이_모두_벨트에_있으면_보일_것이_나올_때까지만_이어_읽는다() async {
        let unread = (1...40).map { LibraryBench.artifact("n\($0)", unread: true) }
        let bench = LibraryBench(unread + LibraryBench.many(50))
        await bench.library.refresh()
        #expect(bench.library.belt.unread.count == 40)
        #expect(ids(bench.library.items) == (1...40).map { "a\($0)" })
        #expect(bench.library.hasMore)
        #expect(bench.server.count("list after") == 1)

        // 다음 쪽이 없으면 멈춘다.
        let only = LibraryBench(unread)
        await only.library.refresh()
        #expect(only.library.items.isEmpty && !only.library.hasMore && only.library.phase == .ready)
        #expect(only.server.count("list after") == 0)

        // 다음 쪽을 읽지 못해도 되풀이하지 않는다.
        let failing = LibraryBench(unread + LibraryBench.many(50))
        failing.server.failures = ["list after": LibraryServerDouble.broken]
        await failing.library.refresh()
        #expect(failing.library.items.isEmpty && failing.library.hasMore && failing.library.phase == .ready)
        #expect(failing.server.count("list after") == 1)
    }

    // MARK: 벨트

    @Test func 벨트에_있는_것은_목록에서_빠지고_거르거나_고르면_다시_보인다() async {
        let bench = LibraryBench([
            LibraryBench.artifact("new", unread: true), LibraryBench.artifact("old"), LibraryBench.artifact("new2", unread: true, version: 2),
        ])
        bench.server.requests = [ArtifactFixtureModel.request("msg_9", "만드는 중", .working)]
        await bench.appear()
        let library = bench.library
        #expect(ids(library.belt.unread) == ["new", "new2"])
        #expect(library.belt.requests.map(\.id) == ["msg_9"])
        #expect(ids(library.items) == ["old"])
        #expect(library.total == 3)
        #expect(library.counts.unread == 2)

        library.selection = []
        #expect(library.belt.isEmpty)
        #expect(ids(library.items) == ["new", "old", "new2"])
        library.selection = nil
        #expect(ids(library.items) == ["old"])

        library.query.kind = .document
        #expect(library.belt.isEmpty)
        #expect(await waitUntil { library.phase == .ready })
        #expect(ids(library.items) == ["new", "old", "new2"])
        #expect(bench.server.calls == ["list kind=document"])

        // 정렬만 바꾼 전체 보기에는 벨트가 있다.
        library.query = ArtifactQuery(sort: .oldest)
        #expect(await waitUntil { library.phase == .ready })
        #expect(ids(library.belt.unread) == ["new", "new2"])
    }

    @Test func 모두_확인함은_안_연_것과_끝난_요청을_비우고_만드는_중은_남긴다() async {
        let bench = LibraryBench((1...45).map { LibraryBench.artifact("n\($0)", unread: true) })
        bench.server.requests = [
            ArtifactFixtureModel.request("m1", "가", .working), ArtifactFixtureModel.request("m2", "나", .failed),
            ArtifactFixtureModel.request("m3", "다", .empty),
        ]
        await bench.appear()
        #expect(bench.library.belt.unread.count == 40)
        await bench.library.acknowledgeAll()
        #expect(bench.server.calls.contains("batch open 45개"))
        #expect(bench.server.calls.contains("batch dismiss m2,m3"))
        #expect(bench.library.belt.unread.isEmpty)
        #expect(bench.library.belt.requests.map(\.id) == ["m1"])
        #expect(bench.library.counts.unread == 0)
    }

    // MARK: 연결

    @Test func 끊김과_모르는_서버와_실패와_빈_목록이_구분된다() async {
        let bench = LibraryBench([LibraryBench.artifact("a")])
        await bench.appear()
        bench.server.failures = ["list": LibraryServerDouble.offline]
        await bench.library.refresh()
        #expect(bench.library.phase == .offline)
        #expect(ids(bench.library.items) == ["a"])
        bench.server.failures = ["list": LibraryServerDouble.unsupported]
        await bench.library.refresh()
        #expect(bench.library.phase == .unsupported)
        bench.server.failures = ["list": LibraryServerDouble.broken]
        await bench.library.refresh()
        #expect(bench.library.phase == .failed("아티팩트를 불러오지 못했어요"))
        bench.server.failures = [:]
        bench.server.stored = []
        await bench.library.refresh()
        #expect(bench.library.phase == .ready)
        #expect(bench.library.items.isEmpty)
    }

    @Test func 새_조건으로_읽지_못하면_앞_조건의_목록을_남기지_않는다() async {
        for failure in [LibraryServerDouble.offline, LibraryServerDouble.broken] {
            let bench = LibraryBench([LibraryBench.artifact("a")])
            await bench.appear()
            bench.server.failures = ["list": failure]
            // 순서만 바꾸면 같은 것들이라 그대로 둔다.
            bench.library.query.sort = .title
            await bench.library.refresh()
            #expect(ids(bench.library.items) == ["a"])
            bench.library.query.scope = .trash
            await bench.library.refresh()
            #expect(bench.library.items.isEmpty && bench.library.total == 0 && !bench.library.hasMore)
        }
    }

    @Test func 다시_연결은_끊겼을_때만_연결을_다시_시도한다() async {
        let bench = LibraryBench([LibraryBench.artifact("a")])
        await bench.appear()
        await bench.library.reconnect()
        #expect(!bench.host.calls.contains("reconnect"))
        bench.host.isArtifactOnline = false
        await bench.library.reconnect()
        #expect(bench.host.calls.contains("reconnect"))
    }

    @Test func 화면에서_빠진_것도_id로_찾는다() async {
        let bench = LibraryBench((0..<45).map { LibraryBench.artifact("a\($0)") })
        await bench.appear()
        #expect(bench.library.loadedArtifacts(["a0", "a44"]).map(\.id) == ["a0"])
        #expect(await bench.library.artifacts(["a44", "a0", "없음"]).map(\.id) == ["a44", "a0"])
    }

    @Test func 연결이_돌아오면_다시_읽는다() async {
        let bench = LibraryBench([LibraryBench.artifact("a")])
        await bench.appear()
        bench.host.isArtifactOnline = false
        await bench.library.connectionChanged()
        #expect(bench.library.phase == .offline)
        #expect(ids(bench.library.items) == ["a"])
        #expect(bench.server.calls.isEmpty)
        bench.server.stored.append(LibraryBench.artifact("b"))
        bench.host.isArtifactOnline = true
        await bench.library.connectionChanged()
        #expect(bench.library.phase == .ready)
        #expect(ids(bench.library.items) == ["a", "b"])
    }

    @Test func 서버가_바뀌면_비우고_앞_서버의_늦은_답을_버린다() async {
        let bench = LibraryBench([LibraryBench.artifact("a")])
        await bench.appear()
        let library = bench.library
        await library.open("a")
        library.beginEditing()
        library.editing?.text = "쓰던 글"
        library.query.kind = .document
        #expect(await waitUntil { library.phase == .ready })
        let old = bench.server
        old.hold = { $0 == "list kind=document" }
        let late = Task { await library.refresh() }
        #expect(await waitUntil { old.isHolding("list kind=document") })

        let new = LibraryServerDouble()
        new.stored = [LibraryBench.artifact("b")]
        bench.host.server = new
        bench.host.artifactServerKey = "서버 2"
        await library.connectionChanged()
        #expect(ids(library.items) == ["b"])
        #expect(library.query == ArtifactQuery())
        #expect(library.opened == nil)
        #expect(library.shownVersion == nil)
        #expect(library.editing == nil)
        old.release("list kind=document")
        await late.value
        #expect(ids(library.items) == ["b"])
        #expect(library.phase == .ready)
    }

    // MARK: 이벤트

    @Test func 여러_완료_이벤트는_하나로_모아_다시_읽는다() async {
        let bench = LibraryBench([LibraryBench.artifact("a")], heldPauses: true)
        await bench.appear()
        bench.server.stored.insert(LibraryBench.artifact("b", unread: true), at: 0)
        for topic in ["top_b", "top_c", "top_d"] {
            bench.library.handle(LibraryBench.completed(topic: topic, artifacts: [LibraryBench.made("b", version: 1)]))
        }
        #expect(await waitUntil { !bench.pauses.asked.isEmpty })
        #expect(bench.server.calls.isEmpty)
        bench.pauses.pass()
        #expect(await waitUntil { ids(bench.library.belt.unread) == ["b"] })
        await bench.settle()
        #expect(bench.server.calls.filter { $0 == "list" }.count == 1)
        #expect(bench.library.counts.unread == 1)
    }

    @Test func 상관없는_답에는_읽지_않고_요청이_걸린_대화의_답에는_읽는다() async {
        let bench = LibraryBench()
        bench.server.requests = [ArtifactFixtureModel.request("m1", "가", .working)]
        await bench.appear()
        bench.library.handle(LibraryBench.completed(topic: "top_other"))
        await bench.settle()
        #expect(bench.server.calls.isEmpty)
        // 결과물 없이 끝난 답도 요청의 상태를 바꾼다.
        bench.server.requests = [ArtifactFixtureModel.request("m1", "가", .empty)]
        bench.library.handle(LibraryBench.completed(topic: "top_HJ042"))
        #expect(await waitUntil { bench.library.belt.requests.first?.state == .empty })
    }

    @Test func 화면이_안_보이면_배지에_필요한_만큼만_읽고_보이면_목록을_읽는다() async {
        let bench = LibraryBench(LibraryBench.many(3))
        await bench.library.connectionChanged()
        #expect(bench.server.calls == ["list limit=1"])
        bench.server.stored.append(LibraryBench.artifact("b", unread: true))
        bench.library.handle(LibraryBench.completed(topic: "top_b", artifacts: [LibraryBench.made("b", version: 1)]))
        #expect(await waitUntil { bench.library.counts.unread == 1 })
        #expect(bench.server.calls == ["list limit=1", "list limit=1"])
        bench.library.isVisible = true
        #expect(await waitUntil { ids(bench.library.items) == ["a1", "a2", "a3"] })
        #expect(ids(bench.library.belt.unread) == ["b"])
    }
}
