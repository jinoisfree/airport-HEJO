// HEJO v1-1 REQ-HV11-06(갈래 BOARD). 프로젝트 고정과 순서 바꾸기: 순수 규칙(`ProjectPins`), 저장(`ProjectPinsStore`),
// 모델(`TerminalModel.visibleProjects`·동작)과 화면 연결(GatesView 소스). 저장소는 시험마다 만든 임시 UserDefaults 묶음만 쓴다.
// 시험 이름은 프로젝트 박스 컨트롤(G1)에 붙어 `g1_`로 시작한다(`ControlInventoryTests`의 대응표 검사가 찾는다).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

/// 시험 전용 UserDefaults 묶음(실제 `UserDefaults.standard`를 쓰지 않는다). 끝나면 지운다.
private struct IsolatedDefaults {
    let name = TestDefaults.name("pins")
    let defaults: UserDefaults
    init() { defaults = UserDefaults(suiteName: name)! }
    func cleanup() { TestDefaults.remove(name) }
}

// MARK: 순수 규칙

@Suite struct ProjectPinsRuleTests {
    private struct Item: Equatable { let id: String }
    private let items = ["p1", "p2", "p3", "p4", "p5"].map(Item.init)

    // AC-01: 고정한 것이 고정한 순서대로 맨 위, 나머지는 서버 순서 그대로. 아직 목록에 없는 고정 ID는 건너뛴다.
    @Test func g1_sortPutsPinnedFirstInPinnedOrderAndKeepsServerOrderForTheRest() {
        #expect(ProjectPins.sorted(items, pinned: [], id: \.id) == items)
        #expect(ProjectPins.sorted(items, pinned: ["p4", "p2"], id: \.id).map(\.id) == ["p4", "p2", "p1", "p3", "p5"])
        #expect(ProjectPins.sorted(items, pinned: ["p9", "p3"], id: \.id).map(\.id) == ["p3", "p1", "p2", "p4", "p5"])
    }

    // AC-01·02: 고정은 뒤에 더하고, 이미 고정됐거나 3개가 차 있으면 바뀌지 않는다. 해제는 빼기만 한다.
    @Test func g1_pinAppendsUpToThreeAndUnpinRemoves() {
        var pinned: [String] = []
        for id in ["p2", "p5", "p1"] {
            #expect(ProjectPins.canPin(id, in: pinned))
            pinned = ProjectPins.pinning(id, in: pinned)
        }
        #expect(pinned == ["p2", "p5", "p1"])
        #expect(!ProjectPins.canPin("p3", in: pinned))
        #expect(ProjectPins.pinning("p3", in: pinned) == pinned)
        #expect(!ProjectPins.canPin("p2", in: ["p2"]) && ProjectPins.pinning("p2", in: ["p2"]) == ["p2"])
        #expect(ProjectPins.unpinning("p5", in: pinned) == ["p2", "p1"])
        #expect(ProjectPins.unpinning("p9", in: pinned) == pinned)
        #expect(ProjectPins.limit == 3)
        #expect(ProjectPins.limitNotice == "고정은 3개까지")
        #expect(ProjectPins.pinTitle == "고정" && ProjectPins.unpinTitle == "고정 해제")
        #expect(ProjectPins.moveUpTitle == "위로 이동" && ProjectPins.moveDownTitle == "아래로 이동")
    }

    // AC-03: 위로·아래로(±1)는 고정한 것끼리만, 끝을 넘지 않는다. 끌어다 놓기는 놓은 자리(대상의 자리)로 옮긴다.
    @Test func g1_moveReordersOnlyAmongPinned() {
        let pinned = ["a", "b", "c"]
        #expect(ProjectPins.moving("b", by: -1, in: pinned) == ["b", "a", "c"])
        #expect(ProjectPins.moving("b", by: 1, in: pinned) == ["a", "c", "b"])
        #expect(ProjectPins.moving("a", by: -1, in: pinned) == pinned)
        #expect(ProjectPins.moving("c", by: 1, in: pinned) == pinned)
        #expect(ProjectPins.moving("x", by: -1, in: pinned) == pinned)
        #expect(!ProjectPins.canMove("a", by: -1, in: pinned) && ProjectPins.canMove("a", by: 1, in: pinned))
        #expect(ProjectPins.moving("a", onto: "c", in: pinned) == ["b", "c", "a"])
        #expect(ProjectPins.moving("c", onto: "a", in: pinned) == ["c", "a", "b"])
        // 고정되지 않은 쪽이 끼면(끌어온 것이든 놓은 곳이든) 그대로다.
        #expect(ProjectPins.moving("x", onto: "a", in: pinned) == pinned)
        #expect(ProjectPins.moving("a", onto: "x", in: pinned) == pinned)
        // 끄는 글은 머리말이 있는 것만 프로젝트로 읽는다.
        #expect(ProjectPins.projectID(fromDragPayload: ProjectPins.dragPayload("proj_a")) == "proj_a")
        #expect(ProjectPins.projectID(fromDragPayload: "proj_a") == nil)
        #expect(ProjectPins.projectID(fromDragPayload: ProjectPins.dragPayload("")) == nil)
    }

    // AC-05: 깨진 저장값(배열 아님·글자 아닌 칸·빈 칸·겹침)과 3개 넘는 값은 앞에서 3개까지만 쓴다. 지워진 ID는 뺀다.
    @Test func g1_normalizeAndPruneHandleCorruptedValues() {
        #expect(ProjectPins.normalized(nil).isEmpty)
        #expect(ProjectPins.normalized("proj_a").isEmpty)
        #expect(ProjectPins.normalized(["x": 1]).isEmpty)
        #expect(ProjectPins.normalized(["a", 7, "", "a", "b"] as [Any]) == ["a", "b"])
        #expect(ProjectPins.normalized(["a", "b", "c", "d", "e"]) == ["a", "b", "c"])
        #expect(ProjectPins.pruned(["a", "gone", "c"], existing: ["a", "b", "c"]) == ["a", "c"])
    }

    // 저장: 키 `hejo.terminal.pinnedProjects`에 순서 있는 배열. 비면 키를 지우고, 깨진 값은 읽을 때 고친다.
    @Test func g1_storeRoundTripsAndToleratesCorruption() {
        let isolated = IsolatedDefaults()
        defer { isolated.cleanup() }
        let store = ProjectPinsStore(defaults: isolated.defaults)
        #expect(ProjectPinsStore.key == "hejo.terminal.pinnedProjects")
        #expect(store.load().isEmpty)
        store.save(["b", "a"])
        #expect(isolated.defaults.stringArray(forKey: ProjectPinsStore.key) == ["b", "a"])
        #expect(store.load() == ["b", "a"])
        store.save([])
        #expect(isolated.defaults.object(forKey: ProjectPinsStore.key) == nil)
        isolated.defaults.set("깨진 값", forKey: ProjectPinsStore.key)
        #expect(store.load().isEmpty)
        isolated.defaults.set(["a", "b", "c", "d"], forKey: ProjectPinsStore.key)
        #expect(store.load() == ["a", "b", "c"])
    }
}

// MARK: 모델·화면

@Suite @MainActor struct ProjectPinsModelTests {
    /// 프로젝트 넷이 한 쪽에 다 오는 서버(목록을 끝까지 읽은 상태가 된다).
    private static func fourProjects(_ server: MockHejoServer) {
        server.plugin("GET", "/projects", .ok(Fixture.page([
            Fixture.project("proj_a", "랜딩 페이지"), Fixture.project("proj_b", "가계부 자동화"),
            Fixture.project("proj_c", "블로그 연재"), Fixture.project("proj_d", "가게 홍보"),
        ])))
    }

    /// 미리 채운 저장소로 모델을 새로 만들어 연결한다(앱을 다시 켠 것과 같다). 연결 정보는 메모리 저장소뿐이다.
    private static func relaunch(server: MockHejoServer, defaults: UserDefaults) -> TerminalModel {
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: server,
            credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        let model = TerminalModel(dependencies: TerminalDependencies(
            connect: { await connector.connect() },
            login: { provider, username, password in try await connector.login(provider: provider, username: username, password: password) },
            currentAddress: { "http://127.0.0.1:9119" }), settingsDefaults: defaults, settingsCenter: NotificationCenter())
        model.start()
        return model
    }

    // AC-01·04: 고정하면 맨 위로 오고 저장된다. 게이트 번호는 서버 순번 그대로이고 서버 목록 순서도 바뀌지 않는다.
    @Test func g1_pinMovesProjectToTheTopKeepingGateNumbers() async {
        let h = await TerminalHarness.make(Self.fourProjects)
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.projects.items.count == 4 })
        #expect(m.visibleProjects.map(\.id) == ["proj_a", "proj_b", "proj_c", "proj_d"])
        let writesBefore = h.server.requests.filter { $0.method != "GET" }.count
        #expect(await m.perform(.pinProject("proj_c")) == nil)
        #expect(await m.perform(.pinProject("proj_b")) == nil)
        #expect(m.visibleProjects.map(\.id) == ["proj_c", "proj_b", "proj_a", "proj_d"])
        #expect(m.isProjectPinned("proj_c") && !m.isProjectPinned("proj_a"))
        #expect(m.projects.items.map(\.id) == ["proj_a", "proj_b", "proj_c", "proj_d"])
        #expect(["proj_a", "proj_b", "proj_c", "proj_d"].map(m.gatePosition(of:)) == [1, 2, 3, 4])
        #expect(TerminalFormat.gateCode(position: m.gatePosition(of: "proj_c")) == TerminalFormat.gateCode(position: 3))
        #expect(h.settings.stringArray(forKey: ProjectPinsStore.key) == ["proj_c", "proj_b"])
        // 해제하면 서버 순서 자리로 돌아간다. 고정·해제는 서버에 요청을 보내지 않는다.
        await m.perform(.unpinProject("proj_c"))
        #expect(m.visibleProjects.map(\.id) == ["proj_b", "proj_a", "proj_c", "proj_d"])
        #expect(h.settings.stringArray(forKey: ProjectPinsStore.key) == ["proj_b"])
        #expect(h.server.requests.filter { $0.method != "GET" }.count == writesBefore)
    }

    // AC-02: 3개가 차 있으면 다른 프로젝트의 고정은 비활성이고 '고정은 3개까지'를 알려 준다(목록·저장값은 그대로).
    @Test func g1_fourthPinIsRefusedWithTheLimitNotice() async {
        let h = await TerminalHarness.make(Self.fourProjects)
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.projects.items.count == 4 })
        for id in ["proj_d", "proj_a", "proj_c"] { #expect(await m.perform(.pinProject(id)) == nil) }
        #expect(!m.canPinProject("proj_b"))
        #expect(await m.perform(.pinProject("proj_b")) == "고정은 3개까지")
        #expect(m.pinnedProjectIDs == ["proj_d", "proj_a", "proj_c"])
        #expect(m.visibleProjects.map(\.id) == ["proj_d", "proj_a", "proj_c", "proj_b"])
        // 하나를 풀면 다시 고정할 수 있다.
        await m.perform(.unpinProject("proj_a"))
        #expect(m.canPinProject("proj_b"))
    }

    // AC-03: 고정한 것끼리 위로·아래로·끌어다 놓기로 순서가 바뀐다. 고정되지 않은 것은 끌어도 바뀌지 않는다.
    @Test func g1_pinnedProjectsReorderByMenuAndDrop() async {
        let h = await TerminalHarness.make(Self.fourProjects)
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.projects.items.count == 4 })
        for id in ["proj_b", "proj_c", "proj_d"] { await m.perform(.pinProject(id)) }
        await m.perform(.movePinnedProject(id: "proj_d", offset: -1))
        #expect(m.visibleProjects.map(\.id) == ["proj_b", "proj_d", "proj_c", "proj_a"])
        #expect(!m.canMovePinnedProject("proj_b", by: -1) && m.canMovePinnedProject("proj_b", by: 1))
        await m.perform(.movePinnedProject(id: "proj_b", offset: -1))   // 맨 위라 그대로
        await m.perform(.movePinnedProject(id: "proj_b", offset: 1))
        #expect(m.pinnedProjectIDs == ["proj_d", "proj_b", "proj_c"])
        await m.perform(.dropPinnedProject(id: "proj_c", onto: "proj_d"))
        #expect(m.pinnedProjectIDs == ["proj_c", "proj_d", "proj_b"])
        // 고정되지 않은 프로젝트: 끌어다 놓기·이동 모두 순서가 바뀌지 않는다.
        await m.perform(.dropPinnedProject(id: "proj_a", onto: "proj_c"))
        await m.perform(.dropPinnedProject(id: "proj_c", onto: "proj_a"))
        await m.perform(.movePinnedProject(id: "proj_a", offset: -1))
        #expect(m.pinnedProjectIDs == ["proj_c", "proj_d", "proj_b"])
        #expect(m.visibleProjects.map(\.id) == ["proj_c", "proj_d", "proj_b", "proj_a"])
        #expect(h.settings.stringArray(forKey: ProjectPinsStore.key) == ["proj_c", "proj_d", "proj_b"])
        #expect(["proj_a", "proj_b", "proj_c", "proj_d"].map(m.gatePosition(of:)) == [1, 2, 3, 4])
    }

    // AC-04: 검색은 정렬된 목록에 그대로 걸린다(고정한 것이 먼저).
    @Test func g1_searchFiltersTheSortedList() async {
        let h = await TerminalHarness.make(Self.fourProjects)
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.projects.items.count == 4 })
        await m.perform(.pinProject("proj_d"))
        await m.perform(.setProjectSearch(active: true, query: "가"))
        #expect(m.visibleProjects.map(\.id) == ["proj_d", "proj_b"])
        await m.perform(.setProjectSearch(active: true, query: "블로그"))
        #expect(m.visibleProjects.map(\.id) == ["proj_c"])
    }

    // AC-04: 앱을 다시 켜도(같은 저장소로 새 모델) 고정과 순서가 남는다.
    @Test func g1_pinsSurviveRelaunch() async {
        let h = await TerminalHarness.make(Self.fourProjects)
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.projects.items.count == 4 })
        await m.perform(.pinProject("proj_c"))
        await m.perform(.pinProject("proj_a"))
        await m.perform(.movePinnedProject(id: "proj_a", offset: -1))
        let next = Self.relaunch(server: h.server, defaults: h.settings)
        #expect(next.pinnedProjectIDs == ["proj_a", "proj_c"])
        #expect(await waitUntil { next.projects.items.count == 4 })
        #expect(next.visibleProjects.map(\.id) == ["proj_a", "proj_c", "proj_b", "proj_d"])
        #expect(next.pinnedProjectIDs == ["proj_a", "proj_c"])
    }

    // AC-05: 지워진 프로젝트의 고정은 목록을 끝까지 다 읽은 뒤에만 뺀다(다음 쪽이 남았을 때는 건드리지 않는다).
    @Test func g1_deletedProjectIDsArePrunedOnlyAfterTheFullListLoaded() async {
        let isolated = IsolatedDefaults()
        defer { isolated.cleanup() }
        isolated.defaults.set(["proj_gone", "proj_c"], forKey: ProjectPinsStore.key)
        let server = MockHejoServer()
        Fixture.installStandard(server)   // 프로젝트 2쪽: A·B / C
        let m = Self.relaunch(server: server, defaults: isolated.defaults)
        #expect(await waitUntil { m.projects.hasLoadedInitialPage && m.projects.items.count == 2 })
        #expect(m.projects.hasMoreBelow)
        // 첫 쪽만 읽었을 때: 지운 것으로 보지 않는다. 아직 없는 proj_c는 목록에 끼지 않는다.
        #expect(m.pinnedProjectIDs == ["proj_gone", "proj_c"])
        #expect(m.visibleProjects.map(\.id) == ["proj_a", "proj_b"])
        await m.perform(.projectRowAppeared("proj_b"))
        #expect(await waitUntil { m.projects.items.count == 3 && !m.projects.hasMoreBelow })
        #expect(await waitUntil { m.pinnedProjectIDs == ["proj_c"] })
        #expect(isolated.defaults.stringArray(forKey: ProjectPinsStore.key) == ["proj_c"])
        #expect(m.visibleProjects.map(\.id) == ["proj_c", "proj_a", "proj_b"])
        #expect(m.gatePosition(of: "proj_c") == 3)
    }

    // AC-05: 깨졌거나 3개를 넘는 저장값이어도 앱은 정상 동작한다(앞에서 3개까지만 쓴다).
    @Test func g1_corruptedOrOversizedStoredValueStillWorks() async {
        for stored in ["깨진 값", ["proj_d", 42, "proj_b", "proj_a", "proj_c"]] as [Any] {
            let isolated = IsolatedDefaults()
            defer { isolated.cleanup() }
            isolated.defaults.set(stored, forKey: ProjectPinsStore.key)
            let server = MockHejoServer()
            Fixture.installStandard(server)
            Self.fourProjects(server)
            let m = Self.relaunch(server: server, defaults: isolated.defaults)
            #expect(await waitUntil { m.projects.items.count == 4 && m.selectedProjectID != nil })
            let expected: [String] = stored is String ? [] : ["proj_d", "proj_b", "proj_a"]
            #expect(m.pinnedProjectIDs == expected)
            #expect(m.visibleProjects.count == 4)
            #expect(m.visibleProjects.map(\.id).prefix(expected.count) == expected[...])
        }
    }

    // 삭제한 프로젝트는 고정에서도 바로 빠진다.
    @Test func g1_deletingAPinnedProjectUnpinsIt() async {
        let h = await TerminalHarness.make(Self.fourProjects)
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.projects.items.count == 4 })
        await m.perform(.pinProject("proj_b"))
        await m.perform(.pinProject("proj_d"))
        h.server.plugin("DELETE", "/projects/proj_b", .ok(#"{"id":"proj_b","deleted":true}"#))
        #expect(await m.perform(.deleteProject(id: "proj_b")) == nil)
        #expect(m.pinnedProjectIDs == ["proj_d"])
        #expect(h.settings.stringArray(forKey: ProjectPinsStore.key) == ["proj_d"])
    }

    // 화면 연결: GATES 목록은 `visibleProjects`를 그리고, 게이트 번호는 `gatePosition`(서버 순번)에서 나온다. 문맥 메뉴에 고정·해제·이동이
    // 있고 3개가 차면 고정이 비활성이며 이유를 보인다. 끌어다 놓기는 고정한 박스에만 붙는다. 박스에 핀 그림이 있다.
    @Test func g1_gatesViewWiresPinsIntoTheList() throws {
        let source = try SourceFiles.terminalView("GatesView.swift")
        #expect(source.contains("ForEach(model.visibleProjects)"))
        #expect(source.contains("model.gatePosition(of: project.id)"))
        for needle in [
            "ProjectPins.pinTitle", "ProjectPins.unpinTitle", "ProjectPins.moveUpTitle", "ProjectPins.moveDownTitle", "ProjectPins.limitNotice",
            ".pinProject(id)", ".unpinProject(id)", ".movePinnedProject(id: id, offset: -1)", ".movePinnedProject(id: id, offset: 1)",
            ".dropPinnedProject(id: dragged, onto: projectID)", "if isPinned {", ".draggable(", ".dropDestination(", "\"pin.fill\"",
            "model.canPinProject(id)",
        ] {
            #expect(source.contains(needle), "GatesView에 \(needle)가 없다")
        }
        let center = try SourceFiles.terminalView("CenterView.swift")
        // 머리줄 게이트 표시는 `gateLabel`(관제실은 TWR, 그 밖은 `gatePosition` 순번, ControlRoomFlowTests가 G1을 확인)을 쓴다.
        #expect(center.contains("model.gateLabel(of: project.id)"))
    }
}
