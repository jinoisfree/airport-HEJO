import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite("아티팩트 창", .serialized, .oneWindow)
@MainActor
struct ArtifactDialogsTests {
    private static let artifact = ArtifactFixtureModel.standardItems[0]
    private static let collection = ArtifactCollection(id: "acol_1", name: "제주 여행", count: 1, createdAt: "2026-12-01T00:00:00Z")

    /// 뒤에 도구줄이 있는 화면에 창을 띄운다.
    private func show(
        _ dialog: ArtifactDialog, model: ArtifactFixtureModel = ArtifactFixtureModel(), state: ArtifactScreenState = ArtifactScreenState(),
        size: CGSize = CGSize(width: 900, height: 640), dark: Bool = true
    ) async -> (ArtifactPickRig, ArtifactFixtureModel, ArtifactScreenState) {
        state.dialog = dialog
        let rig = ArtifactPickRig(
            ZStack(alignment: .topLeading) {
                ArtifactToolbar(model: model, state: state).padding(20)
                ArtifactDialogs(model: model, state: state)
            }, size: size, dark: dark)
        #expect(await rig.until { rig.dialogButton("artifact.dialog.cancel") != nil })
        return (rig, model, state)
    }

    // MARK: 이름

    @Test func 이름을_바꾸면_한_번만_보내고_닫힌다() async throws {
        let (rig, model, state) = await show(.rename(Self.artifact))
        defer { rig.close() }
        #expect(await rig.until { rig.focused == "artifact.dialog.name" })
        #expect(rig.field("artifact.dialog.name")?.string == "제주 3박 4일 일정표")
        rig.write("  새 이름  ", in: "artifact.dialog.name")
        // 답이 오기 전에 두 번 누른 것과 같다: 사이에 다른 일이 끼지 않는다.
        rig.dialogButton("artifact.dialog.confirm")?.choose()
        rig.dialogButton("artifact.dialog.confirm")?.choose()
        #expect(await rig.until { state.dialog == nil })
        #expect(model.calls == ["rename art_jeju 새 이름"])
    }

    @Test func 실패하면_창과_글과_까닭이_남는다() async throws {
        let model = ArtifactFixtureModel()
        model.succeeds = false
        let (rig, _, state) = await show(.newCollection(adding: ["art_jeju"]), model: model)
        defer { rig.close() }
        rig.write("부모님 생신", in: "artifact.dialog.name")
        rig.enter()
        #expect(await rig.until { rig.node("artifact.dialog.failure") != nil })
        #expect(model.calls == ["makeCollection 부모님 생신 art_jeju"])
        #expect(state.dialog == .newCollection(adding: ["art_jeju"]))
        #expect(rig.field("artifact.dialog.name")?.string == "부모님 생신")
        model.succeeds = true
        #expect(await rig.until { rig.focused == "artifact.dialog.name" })
        rig.enter()
        #expect(await rig.until { state.dialog == nil })
        #expect(model.calls.count == 2)
    }

    /// 묶음은 생겼으므로 창은 닫힌다. 고른 것이 남아 있어야 다시 넣을 수 있다.
    @Test func 묶음은_만들고_넣지_못하면_닫히고_고른_것이_남는다() async throws {
        let bench = LibraryBench(LibraryBench.many(2))
        await bench.appear()
        bench.library.selection = ["a1"]
        bench.server.failures = ["batch collect": LibraryServerDouble.broken]
        let state = ArtifactScreenState()
        state.dialog = .newCollection(adding: ["a1"])
        let rig = ArtifactPickRig(ArtifactDialogs(model: bench.library, state: state))
        defer { rig.close() }
        #expect(await rig.until { rig.focused == "artifact.dialog.name" })
        rig.write("제주", in: "artifact.dialog.name")
        rig.enter()
        #expect(await rig.until { state.dialog == nil })
        #expect(bench.server.count("batch collect a1 acol_new") == 1)
        #expect(bench.library.selection == ["a1"])
        #expect(bench.library.notice?.text == "묶음은 만들었지만 넣지 못했어요. 다시 넣어 주세요")
    }

    @Test func 한도를_넘은_이름은_자르지_않고_넘은_수를_보이며_막는다() async throws {
        let (rig, model, _) = await show(.renameCollection(Self.collection))
        defer { rig.close() }
        let long = String(repeating: "가", count: 63)
        rig.board.setString(long, forType: .string)
        #expect(await rig.until { rig.focused == "artifact.dialog.name" })
        rig.key("a", code: KeyCode.a, .command)
        rig.key("v", code: KeyCode.v, .command)
        #expect(rig.field("artifact.dialog.name")?.string == long)
        #expect(await rig.until { rig.ax("artifact.dialog.name.over")?.text?.hasPrefix("3자 넘었어요") == true })
        #expect(rig.dialogButton("artifact.dialog.confirm")?.isEnabled == false)
        rig.enter()
        #expect(model.calls.isEmpty)
        rig.write(String(repeating: "가", count: 60), in: "artifact.dialog.name")
        #expect(await rig.until { rig.dialogButton("artifact.dialog.confirm")?.isEnabled == true })
    }

    @Test func 고친_글이_있으면_닫기_전에_묻는다() async throws {
        let (rig, model, state) = await show(.rename(Self.artifact))
        defer { rig.close() }
        rig.write("고치던 이름", in: "artifact.dialog.name")
        rig.escape()
        #expect(await rig.until { rig.focused == "artifact.dialog.keep" })
        #expect(state.dialog != nil)
        rig.space()
        #expect(await rig.until { rig.focused == "artifact.dialog.name" })
        #expect(rig.field("artifact.dialog.name")?.string == "고치던 이름")
        // 바깥을 눌러도 묻는다.
        rig.click(at: NSPoint(x: 8, y: 8))
        #expect(await rig.until { rig.dialogButton("artifact.dialog.discard") != nil })
        rig.clickDialog("artifact.dialog.discard")
        #expect(await rig.until { state.dialog == nil })
        #expect(model.calls.isEmpty)
    }

    @Test func 고친_글이_없으면_바깥과_Esc로_바로_닫히고_창_안의_빈_곳은_닫지_않는다() async throws {
        let (rig, _, state) = await show(.rename(Self.artifact))
        defer { rig.close() }
        // 제목과 같은 줄의 오른쪽 빈 곳.
        let cancel = try #require(rig.dialogButton("artifact.dialog.cancel"))
        let frame = cancel.convert(cancel.bounds, to: nil)
        rig.click(at: NSPoint(x: frame.minX - 150, y: frame.midY))
        #expect(state.dialog != nil)
        rig.escape()
        #expect(state.dialog == nil)
        state.dialog = .rename(Self.artifact)
        #expect(await rig.until { rig.dialogButton("artifact.dialog.cancel") != nil })
        rig.click(at: NSPoint(x: 8, y: 8))
        #expect(state.dialog == nil)
    }

    @Test func 묶음_지우기는_결과물이_남는다고_알리고_취소에_커서를_둔다() async throws {
        let (rig, model, state) = await show(.deleteCollection(Self.collection))
        defer { rig.close() }
        #expect(await rig.until { rig.focused == "artifact.dialog.cancel" })
        #expect(rig.ax("artifact.dialog.message")?.text?.contains("결과물은 그대로 남아요") == true)
        rig.clickDialog("artifact.dialog.confirm")
        #expect(await rig.until { state.dialog == nil })
        #expect(model.calls == ["deleteCollection acol_1"])
    }

    // MARK: 새로 만들기

    @Test func 첫_게이트는_관제실이고_거른_게이트가_있으면_그것이다() async throws {
        let first = await show(.create)
        #expect(await first.0.until { first.2.create.projectID == "prj_1" })
        #expect(first.2.create.profile == "nova")
        first.0.close()

        let model = ArtifactFixtureModel()
        model.query.projectID = "prj_2"
        let (rig, _, state) = await show(.create, model: model)
        defer { rig.close() }
        #expect(await rig.until { state.create.projectID == "prj_2" })
        #expect(state.create.profile == "mira")
    }

    @Test func 만들면_고른_직원과_게이트로_보내고_비운_뒤_벨트가_보이게_한다() async throws {
        let model = ArtifactFixtureModel()
        model.query.kind = .table
        model.query.sort = .title
        let (rig, _, state) = await show(.create, model: model)
        defer { rig.close() }
        model.calls = []
        #expect(rig.dialogButton("artifact.dialog.confirm")?.isEnabled == false)
        rig.write("주말 영화", in: "artifact.create.text")
        rig.clickDialog("artifact.create.gate.prj_2")
        #expect(await rig.until { rig.dialogButton("artifact.create.person.atlas") != nil })
        #expect(state.create.profile == "mira")
        #expect(rig.dialogButton("artifact.create.person.nova") == nil)
        rig.clickDialog("artifact.create.person.atlas")
        #expect(state.create.profile == "atlas")
        rig.clickDialog("artifact.dialog.confirm")
        #expect(await rig.until { state.dialog == nil })
        #expect(model.calls == ["create prj_2 atlas 주말 영화", "query"])
        #expect(state.create == ArtifactCreateDraft())
        #expect(model.query == ArtifactQuery(sort: .title))
    }

    @Test func 쓰던_글은_닫거나_실패해도_남는다() async throws {
        let model = ArtifactFixtureModel()
        model.succeeds = false
        let (rig, _, state) = await show(.create, model: model)
        defer { rig.close() }
        rig.write("첫 줄\n둘째 줄", in: "artifact.create.text")
        rig.clickDialog("artifact.create.gate.prj_2")
        rig.clickDialog("artifact.dialog.confirm")
        #expect(await rig.until { rig.node("artifact.dialog.failure") != nil })
        #expect(state.create.text == "첫 줄\n둘째 줄")
        rig.escape()
        #expect(state.dialog == nil)
        state.dialog = .create
        #expect(await rig.until { rig.field("artifact.create.text")?.string == "첫 줄\n둘째 줄" })
        #expect(state.create.projectID == "prj_2")
    }

    @Test func 시작하기는_쓰던_글을_지우지_않고_앞_문구만_바꾼다() async throws {
        #expect(ArtifactStarter.compare.apply(to: "") == "두세 가지를 골라 표로 비교해 줘: ")
        #expect(ArtifactStarter.file.apply(to: "두세 가지를 골라 표로 비교해 줘: 노트북") == "파일로 만들어 줘: 노트북")
        let (rig, _, state) = await show(.create)
        defer { rig.close() }
        rig.write("장보기", in: "artifact.create.text")
        rig.clickDialog("artifact.create.start.2")
        #expect(await rig.until { rig.field("artifact.create.text")?.string == "체크할 수 있는 할 일 목록으로 만들어 줘: 장보기" })
        #expect(state.create.text == "체크할 수 있는 할 일 목록으로 만들어 줘: 장보기")
        #expect(await rig.until { rig.focused == "artifact.create.text" })
    }

    @Test func 맡길_직원이_없는_게이트에서는_만들_수_없다() async throws {
        let model = ArtifactFixtureModel()
        model.peopleByProject["prj_1"] = []
        let (rig, _, _) = await show(.create, model: model)
        defer { rig.close() }
        rig.write("무엇이든", in: "artifact.create.text")
        #expect(await rig.until { rig.node("artifact.create.nobody") != nil })
        #expect(rig.dialogButton("artifact.dialog.confirm")?.isEnabled == false)
    }

    @Test func Tab은_창_안에서만_돈다() async throws {
        let (rig, _, _) = await show(.create)
        defer { rig.close() }
        rig.write("글", in: "artifact.create.text")
        var visited: [String] = []
        // 글, 시작하기 5, 직원 1, 게이트 2, 취소, 만들기 = 11곳.
        for _ in 0..<11 {
            rig.tab()
            visited.append(rig.focused ?? "-")
        }
        #expect(visited == [
            "artifact.create.start.0", "artifact.create.start.1", "artifact.create.start.2", "artifact.create.start.3",
            "artifact.create.start.4", "artifact.create.person.nova", "artifact.create.gate.prj_1", "artifact.create.gate.prj_2",
            "artifact.dialog.cancel", "artifact.dialog.confirm", "artifact.create.text",
        ])
        rig.tab(back: true)
        #expect(rig.focused == "artifact.dialog.confirm")
        #expect(rig.field("artifact.create.text")?.string == "글")
    }

    // MARK: 다른 대화에서 쓰기

    @Test func 고른_대화에_붙이고_닫힌다() async throws {
        let (rig, model, state) = await show(.use(Self.artifact))
        defer { rig.close() }
        #expect(await rig.until { rig.focused == "artifact.use.topic.top_1" }, "커서가 있는 곳: \(rig.focused ?? "없음")")
        rig.space()
        #expect(await rig.until { state.dialog == nil })
        #expect(model.calls == ["use art_jeju top_1"])
    }

    @Test func 새_대화는_그_결과물의_게이트이고_지워졌으면_관제실이다() async throws {
        for (project, expected) in [("prj_2", "prj_2"), ("prj_gone", "prj_1")] {
            var artifact = Self.artifact
            artifact.projectID = project
            let (rig, model, state) = await show(.use(artifact))
            rig.clickDialog("artifact.use.new")
            #expect(await rig.until { state.dialog == nil })
            #expect(model.calls == ["use art_jeju new \(expected)"])
            rig.close()
        }
    }

    // MARK: 자리

    @Test(arguments: [true, false])
    func 게이트와_이름이_많고_길어도_작은_화면_안에_들어온다(dark: Bool) async throws {
        let model = ArtifactFixtureModel()
        let long = String(repeating: "아주 긴 이름 ", count: 9)
        model.gates += (3...30).map { ArtifactGate(id: "prj_\($0)", code: "G\($0)", name: $0 == 3 ? long : "게이트 \($0)") }
        model.topics = (1...30).map {
            ArtifactTopicChoice(id: "top_\($0)", projectID: "prj_2", flightCode: "HJ0\($0)", title: $0 == 1 ? long : "주제 \($0)", projectName: long)
        }
        let size = CGSize(width: 620, height: 560)
        for dialog in [ArtifactDialog.create, .use(Self.artifact), .rename(Self.artifact), .deleteCollection(Self.collection)] {
            let (rig, _, _) = await show(dialog, model: model, size: size, dark: dark)
            // 대화 목록과 직원은 창이 뜬 다음에 채워진다.
            if dialog == .create { #expect(await rig.until { rig.dialogButton("artifact.create.person.nova") != nil }) }
            if dialog == .use(Self.artifact) { #expect(await rig.until { rig.dialogButton("artifact.use.topic.top_1") != nil }) }
            for id in ["artifact.dialog.cancel", "artifact.dialog.confirm"] {
                guard let button = rig.dialogButton(id) else { continue }
                let frame = button.convert(button.bounds, to: nil)
                #expect(CGRect(origin: .zero, size: size).insetBy(dx: 20, dy: 20).contains(frame), "\(dialog) \(id) \(frame)")
            }
            try rig.render("dialog-\(Self.name(dialog))-\(dark ? "dark" : "light")")
            rig.close()
        }
    }

    private static func name(_ dialog: ArtifactDialog) -> String {
        switch dialog {
        case .create: "create"
        case .use: "use"
        case .rename: "rename"
        default: "delete"
        }
    }
}
