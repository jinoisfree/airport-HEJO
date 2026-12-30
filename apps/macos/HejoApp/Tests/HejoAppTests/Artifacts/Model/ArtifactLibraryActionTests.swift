import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("아티팩트 상태 모델: 처리와 다시 쓰기")
@MainActor
struct ArtifactLibraryActionTests {
    private let target = ArtifactUseTarget.newTopic(projectID: "prj_2")

    // MARK: 여러 개 처리

    @Test func 지우면_응답_뒤에_목록이_바뀌고_되돌릴_수_있다() async {
        let bench = LibraryBench(LibraryBench.many(3))
        await bench.appear()
        let library = bench.library
        library.selection = ["a1", "a2"]
        bench.server.hold = { $0.hasPrefix("batch trash") }
        let trash = Task { await library.perform(.trash, ids: ["a1", "a2"]) }
        #expect(await waitUntil { bench.server.isHolding("batch trash a1,a2") })
        #expect(library.items.count == 3)
        #expect(library.selection == ["a1", "a2"])
        bench.server.release("batch trash a1,a2")
        await trash.value
        #expect(library.items.map(\.id) == ["a3"])
        #expect(library.selection == nil)
        #expect(library.notice?.text == "2개를 지웠어요")

        await library.notice?.undo?()
        #expect(bench.server.calls.contains("batch restore a1,a2"))
        #expect(library.items.count == 3)
        #expect(library.notice?.text == "되살렸어요")
    }

    @Test func 백_개씩_나눠_보낸다() async {
        let bench = LibraryBench(LibraryBench.many(250))
        await bench.appear()
        await bench.library.perform(.pin, ids: (1...250).map { "a\($0)" })
        #expect(bench.server.calls.filter { $0.hasPrefix("batch") } == ["batch pin 100개", "batch pin 100개", "batch pin 50개"])
        #expect(bench.library.notice?.text == "고정했어요")
        #expect(bench.library.notice?.undo == nil)
    }

    @Test func 실패하면_고른_것을_남기고_알린다() async {
        let bench = LibraryBench(LibraryBench.many(2))
        await bench.appear()
        bench.library.selection = ["a1"]
        bench.server.failures = ["batch": LibraryServerDouble.broken]
        await bench.library.perform(.collect, ids: ["a1"], collectionID: "acol_1")
        #expect(bench.server.calls == ["batch collect a1 acol_1"])
        #expect(bench.library.selection == ["a1"])
        #expect(bench.library.notice?.text == "묶음에 넣지 못했어요")
    }

    @Test func 둘째_묶음만_실패하면_된_것만_빠지고_나머지는_고른_채_남는다() async {
        let bench = LibraryBench(LibraryBench.many(105))
        await bench.appear()
        let library = bench.library
        let ids = (1...105).map { "a\($0)" }
        let left = ["a101", "a102", "a103", "a104", "a105"]
        library.selection = Set(ids)
        bench.server.failures = ["batch trash 5개": LibraryServerDouble.broken]
        await library.perform(.trash, ids: ids)
        #expect(bench.server.calls.filter { $0.hasPrefix("batch") } == ["batch trash 100개", "batch trash 5개"])
        #expect(library.selection == Set(left))
        #expect(library.items.map(\.id) == left)
        #expect(library.notice?.text == "지우지 못했어요")
        bench.server.failures = [:]
        await library.perform(.trash, ids: left)
        #expect(library.selection == nil)
        #expect(library.items.isEmpty)
    }

    @Test func 새_묶음에_일부만_들어가면_나머지가_고른_채_남는다() async {
        let bench = LibraryBench(LibraryBench.many(105))
        await bench.appear()
        let ids = (1...105).map { "a\($0)" }
        bench.library.selection = Set(ids)
        bench.server.failures = ["batch collect 5개": LibraryServerDouble.broken]
        #expect(await bench.library.makeCollection("제주", adding: ids))
        #expect(bench.library.selection == ["a101", "a102", "a103", "a104", "a105"])
        #expect(bench.library.notice?.text == "묶음은 만들었지만 넣지 못했어요. 다시 넣어 주세요")
    }

    @Test func 열린_것을_지우면_닫고_쓰던_글이_있으면_먼저_묻는다() async {
        let bench = LibraryBench(LibraryBench.many(2))
        await bench.appear()
        let library = bench.library
        await library.open("a1")
        library.beginEditing()
        library.editing?.text = "쓰던 글"
        await library.perform(.trash, ids: ["a1"])
        #expect(library.leavePending)
        #expect(bench.server.count("batch") == 0)
        await library.resolveLeave(discard: true)
        #expect(library.opened == nil)
        #expect(library.items.map(\.id) == ["a2"])
    }

    // MARK: 이름과 묶음

    @Test func 이름을_바꾸면_열린_것에도_보인다() async {
        let bench = LibraryBench(LibraryBench.many(1))
        await bench.appear()
        await bench.library.open("a1")
        #expect(await bench.library.rename("a1", to: "  새 이름 "))
        #expect(bench.server.calls.contains("update a1 title=새 이름"))
        #expect(bench.library.opened?.artifact.title == "새 이름")
        #expect(await waitUntil { bench.library.items.first?.title == "새 이름" })
        bench.server.forgetCalls()
        #expect(await !bench.library.rename("a1", to: "   "))
        #expect(await !bench.library.rename("a1", to: String(repeating: "가", count: 121)))
        #expect(bench.server.count("update") == 0)
        #expect(bench.library.notice?.text == "이름이 1자 길어요. 120자까지 쓸 수 있어요")
    }

    @Test func 매일_갱신을_막는_까닭을_알린다() async {
        let bench = LibraryBench(LibraryBench.many(1))
        await bench.appear()
        await bench.library.setDaily("a1", on: true)
        #expect(bench.server.calls.contains("update a1 daily=true"))
        #expect(bench.library.notice?.text == "매일 새로 만들기를 켰어요. 예약 화면에서 일정을 확인하세요.")
        bench.server.failures = ["update": LibraryServerDouble.conflict("artifact_unavailable", ["reason": .string("topic_deleted")])]
        await bench.library.setDaily("a1", on: true)
        #expect(bench.library.notice?.text == "이 결과물이 나온 대화가 지워졌어요")
    }

    @Test func 새_묶음에_넣고_보던_묶음을_지우면_전체로_돌아간다() async {
        let bench = LibraryBench(LibraryBench.many(2))
        await bench.appear()
        let library = bench.library
        library.selection = ["a1"]
        #expect(await library.makeCollection("제주", adding: ["a1"]))
        #expect(bench.server.calls.contains("batch collect a1 acol_new"))
        #expect(library.selection == nil)
        #expect(await waitUntil { library.collections.map(\.name) == ["제주"] })
        library.query.collectionID = "acol_new"
        #expect(await waitUntil { library.phase == .ready })
        await library.deleteCollection("acol_new")
        #expect(library.query.collectionID == nil)
        #expect(await waitUntil { library.phase == .ready && library.collections.isEmpty })
    }

    // MARK: 만들기

    @Test func 만들면_거르기를_지우고_만드는_중을_읽는다() async {
        let bench = LibraryBench(LibraryBench.many(1))
        await bench.appear()
        let library = bench.library
        library.query = ArtifactQuery(kind: .web, search: "가", sort: .title)
        #expect(await waitUntil { library.phase == .ready && bench.server.count("list") > 0 })
        bench.server.requests = [ArtifactFixtureModel.request("m1", "영화 표", .working)]
        #expect(await library.create(ArtifactCreateDraft(text: "영화 표", profile: "mira", projectID: "prj_2")))
        #expect(bench.host.calls == ["start prj_2 mira 영화 표"])
        #expect(await waitUntil { library.belt.requests.map(\.id) == ["m1"] })
        #expect(library.query == ArtifactQuery(sort: .title))
    }

    @Test func 만들지_못하면_까닭을_알리고_거르기를_남긴다() async {
        let bench = LibraryBench()
        await bench.appear()
        bench.host.startProblem = "직원이 없어요"
        bench.library.query.kind = .web
        #expect(await !bench.library.create(ArtifactCreateDraft(text: "가", profile: "mira", projectID: "prj_2")))
        #expect(bench.library.notice?.text == "직원이 없어요")
        #expect(bench.library.query.kind == .web)
    }

    // MARK: 다른 대화에서 쓰기

    @Test(arguments: [
        (ArtifactKind.document, "제목 a.md", "text/markdown"), (.table, "제목 a.csv", "text/csv"),
        (.web, "제목 a.html", "text/html"), (.image, "제목 a.svg", "image/svg+xml"),
    ])
    func 다른_대화에서_쓰면_파일_하나를_붙이기만_한다(kind: ArtifactKind, name: String, mime: String) async {
        let bench = LibraryBench([LibraryBench.artifact("a", kind: kind)])
        await bench.appear()
        #expect(await bench.library.use("a", in: target))
        #expect(bench.host.attached.count == 1)
        #expect(bench.host.attached.first?.file == PendingFile(name: name, mime: mime, data: Data("내용 a 1".utf8)))
        #expect(bench.host.attached.first?.target == target)
        // 새 대화를 시작하거나 다른 것을 부르지 않았다.
        #expect(bench.host.calls.isEmpty)
        #expect(bench.library.notice?.text == "대화 입력창에 붙였어요")
    }

    @Test func 파일은_원본을_붙인다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", kind: .file)])
        await bench.appear()
        #expect(await bench.library.use("a", in: target))
        #expect(bench.host.attached.first?.file == PendingFile(name: "a.pdf", mime: "application/pdf", data: Data([1, 2, 3])))
    }

    @Test func 보호된_것은_붙이지_않고_까닭을_알린다() async {
        let bench = LibraryBench([LibraryBench.artifact("a", protected: true)])
        await bench.appear()
        #expect(await !bench.library.use("a", in: target))
        #expect(bench.host.attached.isEmpty)
        #expect(bench.library.notice?.text == "개인 기억을 참고한 대화의 결과물이라 다른 대화에서 쓸 수 없어요")
    }

    @Test(arguments: [
        ("3/4분기: 보고", "3-4분기- 보고"), ("..숨김", "--숨김"), ("  두 줄\n제목 ", "두 줄-제목"), ("", "결과물"),
        (String(repeating: "가", count: 120), String(repeating: "가", count: 66)),
    ])
    func 제목은_안전한_파일_이름이_된다(title: String, expected: String) {
        #expect(ArtifactAttachment.baseName(title) == expected)
    }

    @Test func 다시_시도는_그_전달을_부르고_다시_읽는다() async {
        let bench = LibraryBench()
        await bench.appear()
        await bench.library.retry(ArtifactFixtureModel.request("m1", "가", .failed))
        #expect(bench.host.calls == ["retry dlv_m1"])
        #expect(bench.server.count("list") > 0)
        bench.host.succeeds = false
        await bench.library.goToTopic("top_1")
        #expect(bench.library.notice?.text == "대화를 열지 못했어요")
    }
}
