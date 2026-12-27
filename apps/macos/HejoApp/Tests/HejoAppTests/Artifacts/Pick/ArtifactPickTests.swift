import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite("아티팩트 필터·도구줄·메뉴", .serialized, .oneWindow)
@MainActor
struct ArtifactPickTests {
    private let model = ArtifactFixtureModel()
    private let state = ArtifactScreenState()
    private static let sideSize = CGSize(width: 240, height: 640)

    // MARK: 왼쪽

    @Test func 게이트와_묶음과_모아_보기는_하나만_걸리고_다시_누르면_풀린다() async throws {
        model.query.kind = .table
        model.query.search = "여행"
        let rig = ArtifactPickRig(ArtifactSidebar(model: model, state: state), size: Self.sideSize)
        defer { rig.close() }
        await rig.press("artifact.side.gate.prj_2")
        #expect(model.query == ArtifactQuery(projectID: "prj_2", kind: .table, search: "여행"))
        #expect(await rig.until { rig.ax("artifact.side.gate.prj_2")?.isSelected == true })
        #expect(rig.ax("artifact.side.gate.all")?.isSelected == false)
        await rig.press("artifact.side.collection.acol_1")
        #expect(model.query == ArtifactQuery(kind: .table, collectionID: "acol_1", search: "여행"))
        await rig.press("artifact.side.scope.trash")
        #expect(model.query == ArtifactQuery(kind: .table, scope: .trash, search: "여행"))
        await rig.press("artifact.side.scope.trash")
        #expect(model.query == ArtifactQuery(kind: .table, search: "여행"))
        #expect(await rig.until { rig.ax("artifact.side.gate.all")?.isSelected == true })
        await rig.press("artifact.side.scope.pinned")
        await rig.press("artifact.side.gate.all")
        #expect(model.query == ArtifactQuery(kind: .table, search: "여행"))
    }

    @Test func 개수와_지워진_게이트가_보인다() async throws {
        model.counts.projects.append(.init(projectID: nil, name: "옛 이사", count: 3))
        model.counts.daily = 4
        let rig = ArtifactPickRig(ArtifactSidebar(model: model, state: state), size: Self.sideSize)
        defer { rig.close() }
        #expect(await rig.until { rig.node("artifact.side.gate.all") != nil })
        #expect(rig.node("artifact.side.gate.all")?.label == "모든 게이트, 5개")
        #expect(rig.node("artifact.side.gate.prj_1")?.label == "관제실, 0개")
        #expect(rig.node("artifact.side.gate.prj_2")?.label == "여행, 5개")
        #expect(rig.node("artifact.side.scope.daily")?.label == "자동으로 갱신, 4개")
        let gone = try #require(rig.ax("artifact.side.gate.gone.0"))
        #expect(rig.node("artifact.side.gate.gone.0")?.label == "옛 이사, 지워진 게이트, 3개")
        // 게이트 가운데 맨 아래, 묶음보다 위(AppKit 좌표라 아래가 작다).
        #expect(gone.frame.maxY <= rig.ax("artifact.side.gate.prj_2")!.frame.minY)
        #expect(gone.frame.minY >= rig.ax("artifact.side.collection.acol_1")!.frame.maxY)
    }

    @Test func 새_묶음과_묶음_메뉴가_창을_띄운다() async throws {
        let collection = model.collections[0]
        let rig = ArtifactPickRig(
            HStack(alignment: .top) {
                ArtifactSidebar(model: model, state: state)
                VStack { ArtifactCollectionRowMenu(collection: collection, state: state) }.frame(width: 160)
            }, size: CGSize(width: 420, height: 640))
        defer { rig.close() }
        await rig.press("artifact.side.collection.new")
        #expect(state.dialog == .newCollection(adding: []))
        await rig.press("artifact.collection.rename")
        #expect(state.dialog == .renameCollection(collection))
        await rig.press("artifact.collection.delete")
        #expect(state.dialog == .deleteCollection(collection))
    }

    // MARK: 도구줄

    private func toolbar(width: CGFloat = 900) -> ArtifactPickRig {
        ArtifactPickRig(ArtifactToolbar(model: model, state: state).padding(10), size: CGSize(width: width, height: 160))
    }

    @Test func 종류와_정렬과_선택과_보기를_바꾼다() async throws {
        let rig = toolbar()
        defer { rig.close() }
        await rig.press("artifact.toolbar.kind.web")
        #expect(model.query.kind == .web)
        #expect(await rig.until { rig.ax("artifact.toolbar.kind.web")?.isSelected == true })
        #expect(rig.node("artifact.toolbar.kind.all")?.label == "전체, 5개")
        await rig.press("artifact.toolbar.kind.all")
        #expect(model.query.kind == nil)
        await rig.press("artifact.toolbar.select")
        #expect(model.selection == [])
        await rig.press("artifact.toolbar.select")
        #expect(model.selection == nil)
        await rig.press("artifact.toolbar.view.board")
        #expect(state.board)
        await rig.press("artifact.toolbar.view.cards")
        #expect(!state.board)
        await rig.press("artifact.toolbar.create")
        #expect(state.dialog == .create)

        let menu = ArtifactPickRig(VStack { ArtifactSortMenu(model: model) }, size: CGSize(width: 200, height: 160))
        defer { menu.close() }
        await menu.press("artifact.sort.title")
        #expect(model.query.sort == .title)
    }

    @Test func 끊기면_새로_만들_수_없다() async throws {
        model.phase = .offline
        let rig = toolbar()
        defer { rig.close() }
        #expect(await rig.until { rig.node("artifact.toolbar.create") != nil })
        #expect(rig.node("artifact.toolbar.create")?.enabled == false)
        await rig.press("artifact.toolbar.create")
        #expect(state.dialog == nil)
    }

    @Test func 검색칸은_부르면_커서가_오고_Esc로_지우고_놓는다() async throws {
        let rig = toolbar()
        defer { rig.close() }
        #expect(rig.focused != "artifact.toolbar.search")
        state.searchFocusRequest += 1
        #expect(await rig.until { rig.focused == "artifact.toolbar.search" })
        rig.write("보일러", in: "artifact.toolbar.search")
        #expect(model.query.search == "보일러")
        rig.escape()
        #expect(model.query.search == "")
        #expect(await rig.until { rig.field("artifact.toolbar.search")?.string == "" })
        #expect(rig.focused != "artifact.toolbar.search")
        rig.write("다시", in: "artifact.toolbar.search")
        await rig.press("artifact.toolbar.search.clear")
        #expect(model.query.search == "")
        // 다른 곳에서 바꾼 검색어도 칸에 보인다.
        model.query.search = "여행"
        #expect(await rig.until { rig.field("artifact.toolbar.search")?.string == "여행" })
    }

    @Test func 너무_긴_검색어는_자르지_않고_검색하지_않는다() async throws {
        let rig = toolbar()
        defer { rig.close() }
        rig.write("앞", in: "artifact.toolbar.search")
        let long = String(repeating: "나", count: 205)
        rig.write(long, in: "artifact.toolbar.search")
        #expect(rig.field("artifact.toolbar.search")?.string == long)
        #expect(model.query.search == "앞")
        #expect(await rig.until { rig.ax("artifact.toolbar.search.over")?.text == "5자 넘음" })
    }

    @Test(arguments: [1040.0, 620.0, 420.0])
    func 도구줄이_좁아도_넘치지_않는다(width: CGFloat) async throws {
        model.counts.all = 12_345
        model.counts.kinds = ["document": 1_234, "table": 1_234, "web": 1_234, "image": 1_234, "file": 1_234]
        model.selection = []
        for dark in [true, false] {
            let size = ViewProbe.reportedSize(of: ArtifactToolbar(model: model, state: state), proposedWidth: width, dark: dark)
            #expect(size.width <= width + 0.5)
            let rig = ArtifactPickRig(ArtifactToolbar(model: model, state: state), size: CGSize(width: width, height: 130), dark: dark)
            let last = rig.ax("artifact.toolbar.view.board")
            #expect(last.map { rig.window.convertFromScreen($0.frame).maxX <= width + 0.5 } == true)
            try rig.render("toolbar-\(Int(width))-\(dark ? "dark" : "light")")
            rig.close()
        }
    }

    // MARK: 고르기 막대

    @Test func 고르는_중이_아니면_막대가_없고_0개면_누를_수_없다() async throws {
        let rig = ArtifactPickRig(ArtifactSelectionBar(model: model, state: state).padding(40))
        defer { rig.close() }
        #expect(rig.node("artifact.bulk.count") == nil)
        model.selection = []
        #expect(await rig.until { rig.node("artifact.bulk.count") != nil })
        for id in ["collect", "pin", "export", "trash"] { #expect(rig.node("artifact.bulk.\(id)")?.enabled == false, "\(id)") }
        await rig.press("artifact.bulk.cancel")
        #expect(model.selection == nil)
    }

    @Test func 고른_것을_한꺼번에_처리하고_고르기를_끝낸다() async throws {
        model.selection = ["art_room", "art_jeju"]
        let rig = ArtifactPickRig(ArtifactSelectionBar(model: model, state: state).padding(40))
        defer { rig.close() }
        #expect(await rig.until { rig.ax("artifact.bulk.count")?.text == "2개 고름" })
        #expect(rig.node("artifact.bulk.export")?.enabled == true)
        await rig.press("artifact.bulk.pin")
        #expect(await rig.until { model.selection == nil })
        model.selection = ["art_room"]
        await rig.press("artifact.bulk.trash")
        #expect(await rig.until { model.selection == nil })
        #expect(model.calls == ["pin art_jeju,art_room", "trash art_room"])
    }

    @Test func 지운_것_보기에서는_되살리기만_된다() async throws {
        model.query.scope = .trash
        model.calls = []
        model.selection = ["art_room"]
        let rig = ArtifactPickRig(ArtifactSelectionBar(model: model, state: state).padding(40))
        defer { rig.close() }
        #expect(await rig.until { rig.node("artifact.bulk.restore") != nil })
        for id in ["collect", "pin", "export", "trash"] { #expect(rig.node("artifact.bulk.\(id)") == nil, "\(id)") }
        await rig.press("artifact.bulk.restore")
        #expect(await rig.until { model.calls == ["restore art_room"] })
    }

    @Test func 처리하지_못하면_고른_것이_남는다() async throws {
        model.succeeds = false
        model.selection = ["art_jeju", "art_room"]
        let bar = ArtifactPickRig(ArtifactSelectionBar(model: model, state: state).padding(40))
        for id in ["pin", "trash", "restore"] {
            model.query.scope = id == "restore" ? .trash : nil
            #expect(await bar.until { bar.node("artifact.bulk.\(id)")?.enabled == true }, "\(id)")
            model.calls = []
            await bar.press("artifact.bulk.\(id)")
            #expect(await bar.until { model.calls == ["\(id) art_jeju,art_room"] }, "\(id)")
            bar.spin()
            #expect(model.selection == ["art_jeju", "art_room"], "\(id)")
        }
        bar.close()
        model.calls = []
        let menu = ArtifactPickRig(
            VStack { ArtifactCollectionMenu(ids: ["art_jeju", "art_room"], model: model, state: state) }, size: CGSize(width: 240, height: 160))
        defer { menu.close() }
        await menu.press("artifact.collect.acol_1")
        #expect(await menu.until { model.calls == ["collect art_jeju,art_room acol_1"] })
        menu.spin()
        #expect(model.selection == ["art_jeju", "art_room"])
    }

    @Test func 내보내면_고르기가_끝나고_내보내지_못하면_남는다() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-pick-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        model.selection = ["art_laptop"]
        let rig = ArtifactPickRig(
            ArtifactSelectionBar(model: model, state: state, exporter: ArtifactExporter(folder: folder)).padding(40))
        defer { rig.close() }
        // 내용을 읽지 못하면 넣을 것이 없다.
        await rig.press("artifact.bulk.export")
        #expect(await rig.until { model.notice != nil })
        #expect(model.selection == ["art_laptop"])
        model.contents[1] = ArtifactFixtureModel.detail(ArtifactFixtureModel.standardItems[1], content: ArtifactFixtureModel.table).latest
        #expect(await rig.until { rig.node("artifact.bulk.export")?.enabled == true })
        await rig.press("artifact.bulk.export")
        #expect(await rig.until { model.selection == nil })
        #expect(model.notice?.text == "1개를 압축 파일로 저장했어요")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    }

    // MARK: 메뉴

    private func itemMenu(_ artifact: Artifact, inViewer: Bool = false) -> ArtifactPickRig {
        ArtifactPickRig(
            VStack(alignment: .leading) { ArtifactItemMenu(artifact: artifact, model: model, state: state, inViewer: inViewer) }
                .frame(width: 280), size: CGSize(width: 320, height: 420))
    }

    @Test func 결과물_메뉴의_동작이_모델과_창으로_간다() async throws {
        let artifact = ArtifactFixtureModel.standardItems[0]
        let rig = itemMenu(artifact)
        defer { rig.close() }
        await rig.press("artifact.menu.open")
        await rig.press("artifact.menu.pin")
        await rig.press("artifact.menu.topic")
        await rig.press("artifact.menu.trash")
        #expect(await rig.until { model.calls.count == 4 })
        #expect(model.calls == ["open art_jeju", "unpin art_jeju", "goToTopic top_HJ041", "trash art_jeju"])
        await rig.press("artifact.menu.rename")
        #expect(state.dialog == .rename(artifact))
        await rig.press("artifact.menu.use")
        #expect(state.dialog == .use(artifact))
        #expect(rig.node("artifact.menu.export") != nil)
        #expect(rig.node("artifact.menu.restore") == nil)
    }

    @Test func 보호된_것과_대화가_없는_것은_막고_까닭을_보인다() async throws {
        var artifact = ArtifactFixtureModel.artifact("art_x", "이름", .document, protected: true)
        artifact.topicID = nil
        let rig = itemMenu(artifact)
        defer { rig.close() }
        #expect(await rig.until { rig.node("artifact.menu.use.reason") != nil })
        #expect(rig.node("artifact.menu.use")?.enabled == false)
        #expect(rig.node("artifact.menu.topic")?.enabled == false)
        #expect(rig.node("artifact.menu.trash")?.enabled == true)
    }

    @Test func 지운_것은_되살리기만_열어_보기에서는_열기와_내보내기가_없다() async throws {
        let gone = itemMenu(ArtifactFixtureModel.artifact("art_x", "이름", .document, trashed: "2026-12-20T00:00:00Z"))
        #expect(await gone.until { gone.node("artifact.menu.restore") != nil })
        #expect(StudioViewLabels.nodes(gone.window).filter { $0.identifier.hasPrefix("artifact.menu.") }.map(\.identifier) == ["artifact.menu.restore"])
        gone.close()
        let viewer = itemMenu(ArtifactFixtureModel.standardItems[0], inViewer: true)
        defer { viewer.close() }
        #expect(await viewer.until { viewer.node("artifact.menu.trash") != nil })
        #expect(viewer.node("artifact.menu.open") == nil)
        #expect(viewer.node("artifact.menu.export") == nil)
    }

    @Test func 묶음은_모두_들어_있을_때만_체크되고_누르면_빠진다() async throws {
        func menu(_ ids: [String]) -> ArtifactPickRig {
            ArtifactPickRig(VStack { ArtifactCollectionMenu(ids: ids, model: model, state: state) }, size: CGSize(width: 240, height: 160))
        }
        // art_jeju만 묶음에 들어 있다.
        let one = menu(["art_jeju"])
        await one.press("artifact.collect.acol_1")
        #expect(await one.until { model.calls == ["uncollect art_jeju acol_1"] })
        one.close()
        model.calls = []
        model.selection = ["art_jeju", "art_room"]
        let two = menu(["art_jeju", "art_room"])
        defer { two.close() }
        await two.press("artifact.collect.acol_1")
        #expect(await two.until { model.calls == ["collect art_jeju,art_room acol_1"] })
        #expect(await two.until { model.selection == nil })
        await two.press("artifact.collect.new")
        #expect(state.dialog == .newCollection(adding: ["art_jeju", "art_room"]))
    }

    // MARK: 자리

    @Test(arguments: [true, false])
    func 왼쪽은_이름이_길고_많아도_폭을_지키고_스크롤한다(dark: Bool) async throws {
        let long = String(repeating: "아주 긴 이름 ", count: 9)
        model.gates += (2...20).map { ArtifactGate(id: "prj_x\($0)", code: "G\($0)", name: $0 == 2 ? long : "게이트 \($0)") }
        model.collections.append(ArtifactCollection(id: "acol_2", name: long, count: 1_234, createdAt: ""))
        model.query.projectID = "prj_2"
        let view = ArtifactSidebar(model: model, state: state)
        #expect(ViewProbe.reportedSize(of: view, proposedWidth: 900, height: 600, dark: dark) == CGSize(width: 216, height: 600))
        let rig = ArtifactPickRig(
            HStack(alignment: .top, spacing: 20) {
                view
                VStack {
                    ArtifactToolbar(model: model, state: state)
                    Spacer()
                    ArtifactSelectionBar(model: model, state: state)
                }
            }.padding(16), size: CGSize(width: 1216, height: 700), dark: dark)
        defer { rig.close() }
        model.selection = ["art_jeju"]
        #expect(await rig.until { rig.node("artifact.bulk.count") != nil })
        let row = try #require(rig.ax("artifact.side.gate.prj_x2"))
        #expect(row.frame.width <= 216)
        try rig.render("gallery-\(dark ? "dark" : "light")")
    }
}
