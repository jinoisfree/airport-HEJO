// controls.md의 컨트롤 ID(T·G·C·H·I·M, 펫 P)마다 동작 시험이 있는지 단정하고, T·G·C 시험을 담는다.
// 각 시험은 모의 서버에 **실제로 나간 요청(메서드·경로·본문)** 과 화면 모델 상태를 단정한다.
// H·I 시험은 `ControlInventoryMessageTests.swift`·`ControlInventoryComposerTests.swift`에 있다(시험 이름이 `t1_`·`h4_`·`i9plus_`처럼 ID로 시작한다).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

/// 시험 파일이 읽는 저장소 파일 위치(`#filePath`에서 계산. 실제 홈 경로에 의존하지 않는다).
enum RepositoryFiles {
    /// 저장소 최상위: 이 파일 → Terminal → HejoAppTests → Tests → HejoApp → macos → apps → 최상위.
    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<7 { url.deleteLastPathComponent() }
        return url
    }()

    static var controlsDocument: URL { root.appendingPathComponent("docs/changes/hejo-v1/controls.md") }
    static var testsDirectory: URL { root.appendingPathComponent("apps/macos/HejoApp/Tests/HejoAppTests", isDirectory: true) }
}

// MARK: 대응표

@Suite struct ControlInventoryTests {
    /// controls.md(두 표)의 ID 전부. `| ID |`로 시작하는 표 행에서 읽는다.
    static func controlIDs() throws -> Set<String> {
        let text = try String(contentsOf: RepositoryFiles.controlsDocument, encoding: .utf8)
        var ids = Set<String>()
        for line in text.split(separator: "\n") where line.hasPrefix("| ") {
            let cell = line.dropFirst(2).prefix { $0 != " " }
            // 대문자 한 글자 이상 + 숫자로 시작하는 ID(`T1`·`G3+`·`CU1`).
            let letters = cell.prefix { $0.isUppercase && $0.isLetter }
            guard !letters.isEmpty, cell.dropFirst(letters.count).first?.isNumber == true else { continue }
            let id = String(cell)
            // S*(설정 창)는 7단계라 이번 범위가 아니다.
            if id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" }), !id.hasPrefix("S") { ids.insert(id) }
        }
        return ids
    }

    /// 시험 함수 이름 머리말: `T1` → `t1_`, `I9+` → `i9plus_`.
    static func testPrefix(_ id: String) -> String { id.lowercased().replacingOccurrences(of: "+", with: "plus") + "_" }

    static func testFunctionNames() throws -> Set<String> {
        var names = Set<String>()
        let files = (FileManager.default.enumerator(at: RepositoryFiles.testsDirectory, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        for url in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.split(separator: "\n") {
                guard let range = line.range(of: "func ") else { continue }
                let name = line[range.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                if line.contains("@Test") || line.trimmingCharacters(in: .whitespaces).hasPrefix("func ") { names.insert(String(name)) }
            }
        }
        return names
    }

    // 규칙: controls.md의 두 표에 있는 ID가 하나라도 대응표(T·G·C·H·I는 `TerminalControlMap`, M은 `MenuBarCommand`, P는 펫 쪽)에 없으면 실패한다.
    @Test func everyControlIDHasAMappedAction() throws {
        let documented = try Self.controlIDs()
        #expect(documented.isSuperset(of: ["T1", "T5", "G5", "C8", "H8", "H9", "I10", "I9+", "I4+", "P1", "P4", "M1", "G3+", "G6", "G7", "G8", "L1", "L2"]))
        let terminal = TerminalControlMap.allIDs
        let pet = Set(PetControls.ids)
        let missing = documented.subtracting(terminal).subtracting(pet)
        #expect(missing.isEmpty, "대응표에 없는 ID: \(missing.sorted())")
        let extra = terminal.subtracting(documented)
        #expect(extra.isEmpty, "controls.md에 없는 ID: \(extra.sorted())")
        // 대응표가 가리키는 동작 이름은 실제 동작(enum)에 있다.
        // 보여 주기만 하는 컨트롤(H4 작업 줄: 중지 버튼 없음)만 동작 없이 둘 수 있다.
        for (id, names) in TerminalControlMap.actions where !TerminalControlMap.displayOnly.contains(id) {
            #expect(!names.isEmpty, "\(id)에 동작이 없다")
        }
        for id in TerminalControlMap.displayOnly { #expect(TerminalControlMap.actions[id]?.isEmpty == true, "\(id)는 동작 없이 보여 주기만 한다") }
    }

    // 규칙: ID마다 그 ID로 시작하는 시험 함수가 시험 폴더(터미널·펫)에 있어야 한다. 하나라도 빠지면 실패한다.
    @Test func everyControlIDHasABehaviourTest() throws {
        let names = try Self.testFunctionNames()
        var missing: [String] = []
        for id in try Self.controlIDs().sorted() where !names.contains(where: { $0.hasPrefix(Self.testPrefix(id)) }) {
            missing.append(id)
        }
        #expect(missing.isEmpty, "동작 시험이 없는 ID: \(missing)")
    }

    // 규칙: 동작 이름 전부가 어떤 ID에 한 번 이상 대응한다(어느 컨트롤에도 속하지 않는 동작을 남기지 않는다).
    @Test func everyActionNameBelongsToSomeControl() {
        let mapped = Set(TerminalControlMap.actions.values.flatMap { $0 })
        let unmapped = Set(TerminalAction.Name.allCases).subtracting(mapped)
        #expect(unmapped.isEmpty, "대응 ID가 없는 동작: \(unmapped.map(\.rawValue).sorted())")
    }
}

// MARK: T 위쪽 막대·연결·로그인

@Suite @MainActor struct ControlInventoryTopBarTests {
    // T1: 내 답 필요 N → 대기 목록 순서대로 다음 HOLDING·PAGING 주제로 이동, 끝이면 처음으로, N=0이면 아무 일도 없다.
    @Test func t1_attentionJumpFollowsPendingOrderAndWraps() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([
                Fixture.approval("pnd_1", topic: "topic_b"), Fixture.question("pnd_2", project: "proj_b", topic: "topic_z"),
            ])))
        }
        let m = h.model
        #expect(await waitUntil { m.attentionCount == 2 })
        #expect(m.selectedTopicID == "topic_a")

        await m.perform(.jumpToNextAttention)
        #expect(m.selectedProjectID == "proj_a" && m.selectedTopicID == "topic_b")
        #expect(await waitUntil { h.server.sent("GET", "/topics/topic_b/messages").count == 1 })

        await m.perform(.jumpToNextAttention)
        #expect(m.selectedProjectID == "proj_b" && m.selectedTopicID == "topic_z")
        #expect(await waitUntil { h.server.sent("GET", "/projects/proj_b/topics").count == 1 })
        #expect(await waitUntil { h.server.sent("GET", "/topics/topic_z/messages").count == 1 })

        await m.perform(.jumpToNextAttention)   // 끝에서 처음으로
        #expect(m.selectedProjectID == "proj_a" && m.selectedTopicID == "topic_b")
    }

    // T1: N=0이면 눌러도 이동하지 않고 새 요청도 없다(버튼은 비활성).
    @Test func t1_attentionJumpWithNothingPendingStaysPut() async {
        let h = await TerminalHarness.make()
        let before = h.server.requests.count
        await h.model.perform(.jumpToNextAttention)
        #expect(h.model.attentionCount == 0)
        #expect(h.model.selectedTopicID == "topic_a")
        #expect(h.server.requests.count == before)
    }

    // T2: 닫기 → 창 닫기 동작을 정확히 한 번 부르고, 연결·선택·목록 상태는 그대로다. 서버 요청은 없다.
    @Test func t2_closeCallsCloseHandlerAndKeepsState() async {
        let h = await TerminalHarness.make()
        let m = h.model
        var closes = 0
        m.closeHandler = { closes += 1 }
        let before = h.server.requests.count
        await m.perform(.closeTerminal)
        #expect(closes == 1)
        #expect(m.phase.isConnected && m.selectedTopicID == "topic_a" && m.projects.items.count == 2)
        #expect(h.server.requests.count == before)
    }

    // T6: 초록 단추와 Option + 초록 단추는 각자 창 동작만 한 번 실행한다.
    @Test func t6_maximizeCallsMaximizeHandlerAndKeepsState() async {
        let h = await TerminalHarness.make()
        let m = h.model
        var calls = 0, fullScreenCalls = 0
        m.maximizeHandler = { calls += 1 }
        m.fullScreenHandler = { fullScreenCalls += 1 }
        let before = h.server.requests.count
        await m.perform(.toggleFullScreen)
        #expect(fullScreenCalls == 1 && calls == 0)
        await m.perform(.maximizeTerminal)
        #expect(calls == 1 && fullScreenCalls == 1)
        #expect(m.phase.isConnected && m.selectedTopicID == "topic_a" && m.projects.items.count == 2)
        #expect(h.server.requests.count == before)
    }

    // T7: 최소화 → 창 최소화 동작을 정확히 한 번 부르고, 연결·선택·목록 상태는 그대로다. 서버 요청은 없다.
    @Test func t7_minimizeCallsMinimizeHandlerAndKeepsState() async {
        let h = await TerminalHarness.make()
        let m = h.model
        var calls = 0
        m.minimizeHandler = { calls += 1 }
        let before = h.server.requests.count
        await m.perform(.minimizeTerminal)
        #expect(calls == 1)
        #expect(m.phase.isConnected && m.selectedTopicID == "topic_a" && m.projects.items.count == 2)
        #expect(h.server.requests.count == before)
    }

    // T3: 다시 연결 →상태 재조회(GET /api/status)·성공하면 목록 다시 불러오기. 실패 원인은 문구로 구분된다.
    @Test func t3_reconnectRefetchesStatusAndListsAndDistinguishesFailures() async {
        let h = await TerminalHarness.make(ready: false) { $0.route("GET", "/api/status", .failure(.cannotConnectToHost)) }
        let m = h.model
        #expect(await waitUntil { if case .disconnected = m.phase { true } else { false } })
        #expect(m.connectionText.label == "Hermes 연결 안 됨 (연결 거부)")
        #expect(m.projects.items.isEmpty)
        #expect(h.server.sent("GET", "/projects").isEmpty)

        h.server.route("GET", "/api/status", .ok(#"{"version":"1.0.2","auth_required":true,"profiles":["default"]}"#))
        await m.perform(.reconnect)
        #expect(await waitUntil { m.phase.isConnected && m.projects.items.count == 2 })
        #expect(h.server.requests.filter { $0.method == "GET" && $0.path == "/api/status" }.count == 2)
        #expect(h.server.sent("GET", "/projects").count >= 1)

        // 원인별 문구: 시간 초과·403은 거부와 다르다.
        let timeout = await TerminalHarness.make(ready: false) { $0.route("GET", "/api/status", .failure(.timedOut)) }
        let forbidden = await TerminalHarness.make(ready: false) { $0.route("GET", "/api/auth/me", .error(403, code: "forbidden")) }
        let (tm, fm) = (timeout.model, forbidden.model)
        #expect(await waitUntil { if case .disconnected = tm.phase { true } else { false } })
        #expect(await waitUntil { if case .disconnected = fm.phase { true } else { false } })
        #expect(tm.connectionText.label == "Hermes 응답 없음 (시간 초과)")
        #expect(fm.connectionText.label == "접근 권한 없음 (403)")
        #expect(Set([m.connectionText.label, tm.connectionText.label, fm.connectionText.label]).count == 3)
    }

    // T4: 주소 입력 + 연결 → 검증·저장 뒤 그 주소로 `/api/status`를 물어 모드를 정한다. 규칙에 어긋난 주소는 요청 없이 거절한다.
    @Test func t4_changeAddressValidatesSavesAndProbesStatus() async {
        let server = MockHejoServer()
        Fixture.installStandard(server)
        let store = ScenarioAddressStore()
        let connections = ConnectorProvider(
            addressStore: store, transport: server,
            credentialStoreFor: { _ in InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")) })
        let model = TerminalModel(dependencies: TerminalDependencies(connections: connections))

        // 사설 주소를 평문(http)으로: 거절, 저장·요청 없음.
        let rejected = await model.perform(.changeAddress("http://hejo.example.com:9119"))
        #expect(rejected?.isEmpty == false)
        #expect(store.load() == nil && server.requests.isEmpty)

        let accepted = await model.perform(.changeAddress("https://hejo.example.com:8443"))
        #expect(accepted == nil)
        #expect(store.load() == "https://hejo.example.com:8443")
        #expect(model.currentAddress == "https://hejo.example.com:8443")
        let status = server.requests.first { $0.path == "/api/status" }
        #expect(status?.method == "GET" && status?.host == "hejo.example.com")
        #expect(await waitUntil { model.phase.isConnected })
        model.shutdown()
    }

    // T5: 로그인 → POST /auth/password-login {provider, username, password, next}, 성공하면 연결·목록 로드, 401이면 문구.
    @Test func t5_loginPostsCredentialsAndLoadsListsOrShowsRejection() async {
        func gated(_ server: MockHejoServer, loginStatus: Int) {
            server.route("GET", "/api/status", .ok(#"{"version":"0.21.5","auth_required":true,"profiles":["default"]}"#))
            server.route("GET", "/api/auth/providers", .ok(#"{"providers":[{"name":"example-password","display_name":"Example Password","supports_password":true}]}"#))
            server.route("GET", "/api/auth/me", .ok(#"{"user_id":"user_example_1","email":"user@example.com","display_name":"Example User","org_id":null,"provider":"example-password","expires_at":1767225600}"#))
            if loginStatus == 200 {
                server.route("POST", "/auth/password-login", .jsonWithHeaders(200, #"{"ok":true,"next":"/"}"#, ["Set-Cookie": "hermes_session_at=tok_example_1; Path=/; HttpOnly"]))
            } else {
                server.route("POST", "/auth/password-login", .json(401, #"{"detail":"Invalid credentials"}"#))
            }
        }
        let wrong = await TerminalHarness.make(credential: nil, ready: false) { gated($0, loginStatus: 401) }
        #expect(await waitUntil { if case .authRequired = wrong.model.phase { true } else { false } })
        let failure = await wrong.model.perform(.login(provider: "example-password", username: "user@example.com", password: "pw_wrong_1"))
        #expect(failure?.isEmpty == false)
        #expect(wrong.model.phase == .authRequired(.credentialRejected))
        #expect(wrong.model.projects.items.isEmpty)

        let h = await TerminalHarness.make(credential: nil, ready: false) { gated($0, loginStatus: 200) }
        let m = h.model
        #expect(await waitUntil { if case .authRequired = m.phase { true } else { false } })
        let result = await m.perform(.login(provider: "example-password", username: "user@example.com", password: "pw_example_1"))
        #expect(result == nil)
        let login = h.server.requests.first { $0.method == "POST" && $0.path == "/auth/password-login" }
        #expect(login?.json["provider"] == .string("example-password"))
        #expect(login?.json["username"] == .string("user@example.com"))
        #expect(login?.json["password"] == .string("pw_example_1"))
        #expect(await waitUntil { m.phase.isConnected && m.projects.items.count == 2 })

        // DB 번호가 그대로인 재로그인도 앞 사용자의 대화와 작성 중인 내용을 넘기지 않는다.
        let fake = FakeStudioSessionClient()
        let job = StudioFixture.leadJob("L")
        await fake.setJobs([job])
        await fake.setLead(StudioFixture.leadPerson)
        if let epoch = m.clients?.health.dbEpoch { await fake.setEpoch(.success(epoch)) }
        await fake.scriptStatus("L", .success(StudioFixture.status(job, timeline: [(1, "lead_message", "lead", "이전 글")])))
        let workspace = StudioWorkspaceModel(client: fake)
        await workspace.configure(developer: "dev", server: "server-1")
        workspace.text = "이전 초안"
        #expect(workspace.timeline.count == 1 && workspace.hasUnsentWork)
        let again = await m.login(provider: "example-password", username: "user@example.com", password: "pw_example_1")
        #expect(again == nil && workspace.timeline.isEmpty && !workspace.hasUnsentWork)

    }
}

// MARK: G GATES

@Suite @MainActor struct ControlInventoryGatesTests {
    // G1: 프로젝트 박스 클릭 → 그 프로젝트 선택, 주제 목록 첫 페이지 요청.
    @Test func g1_selectProjectRequestsTopicsFirstPage() async {
        let h = await TerminalHarness.make()
        let m = h.model
        await m.perform(.selectProject("proj_b"))
        #expect(m.selectedProjectID == "proj_b")
        #expect(await waitUntil { h.server.sent("GET", "/projects/proj_b/topics").count == 1 })
        #expect(h.server.sent("GET", "/projects/proj_b/topics").first?.query["after"] == nil)
        #expect(await waitUntil { m.topics.items.map(\.id) == ["topic_z"] })
    }

    // G2: 스크롤 끝 근접 → 다음 페이지를 한 번만 요청한다(여러 번 보여도 중복 요청 없음).
    @Test func g2_nearEndRequestsNextPageExactlyOnce() async {
        let h = await TerminalHarness.make()
        let m = h.model
        #expect(m.projects.hasMoreBelow)
        for _ in 0..<3 { await m.perform(.projectRowAppeared("proj_b")) }
        #expect(await waitUntil { m.projects.items.count == 3 })
        let pages = h.server.sent("GET", "/projects").filter { $0.query["after"] == "cur_p2" }
        #expect(pages.count == 1)
        #expect(m.projects.items.map(\.id) == ["proj_a", "proj_b", "proj_c"])
    }

    // G3: ＋ 새 프로젝트 → 만들기 → POST /projects {name}, 목록 맨 끝에 추가·선택. 이름이 빈칸이면 만들기 비활성(요청 없음).
    @Test func g3_createProjectPostsNameAppendsAndSelects() async {
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/projects", .created(Fixture.project("proj_new", "새 프로젝트", lead: nil, members: [], topics: 0)))
            $0.plugin("GET", "/projects/proj_new/topics", .ok(Fixture.page([])))
        }
        let m = h.model
        await m.perform(.projectRowAppeared("proj_b"))                 // 목록 끝(마지막 쪽)까지 불러 둔다
        #expect(await waitUntil { m.projects.items.count == 3 && !m.projects.hasMoreBelow })
        await m.perform(.showOverlay(.newProject))
        #expect(m.overlay == .newProject)
        #expect(!NameRules.canSubmit("   ", limit: ContractConstants.projectNameMaxChars))
        #expect(NameRules.canSubmit("새 프로젝트", limit: ContractConstants.projectNameMaxChars))
        let blank = await m.perform(.createProject(name: "   "))
        #expect(blank?.isEmpty == false)
        #expect(h.server.sent("POST", "/projects").isEmpty)

        let failure = await m.perform(.createProject(name: "새 프로젝트"))
        #expect(failure == nil)
        let post = h.server.sent("POST", "/projects")
        #expect(post.count == 1 && post[0].json["name"] == .string("새 프로젝트"))
        #expect(await waitUntil { m.projects.items.last?.id == "proj_new" })
        #expect(m.selectedProjectID == "proj_new")
        await m.perform(.dismissOverlay)
        #expect(m.overlay == nil)
    }

    // G4: 검색 → 불러온 목록만 걸러 보이고 요청은 없다. 닫으면 검색어가 지워지고 전체가 보인다.
    @Test func g4_searchFiltersLoadedListWithoutRequestsAndResetsOnClose() async {
        let h = await TerminalHarness.make()
        let m = h.model
        let before = h.server.requests.count
        await m.perform(.setProjectSearch(active: true, query: "가계"))
        #expect(m.visibleProjects.map(\.id) == ["proj_b"])
        await m.perform(.setProjectSearch(active: true, query: "없는이름"))
        #expect(m.visibleProjects.isEmpty)
        await m.perform(.setProjectSearch(active: false, query: "가계"))
        #expect(m.projectSearch == ProjectSearch(isActive: false, query: ""))
        #expect(m.visibleProjects.count == 2)
        #expect(h.server.requests.count == before)
    }

    // G5: 재시도 → 실패한 페이지만 다시 요청하고, 보이던 내용은 그대로 둔다.
    @Test func g5_retryRefetchesOnlyTheFailedPageKeepingVisibleItems() async {
        let h = await TerminalHarness.make()
        let m = h.model
        h.server.plugin("GET", "/projects") { request in
            if request.query["after"] == "cur_p2" { return .error(500, code: "internal_error", message: "잠시 오류") }
            return .ok(Fixture.page([Fixture.project("proj_a", "랜딩 페이지"), Fixture.project("proj_b", "가계부 자동화", lead: nil)], after: "cur_p2"))
        }
        await m.perform(.projectRowAppeared("proj_b"))
        #expect(await waitUntil { m.projects.failure != nil })
        #expect(m.projects.items.map(\.id) == ["proj_a", "proj_b"])   // 보이던 내용 유지

        h.server.plugin("GET", "/projects") { request in
            request.query["after"] == "cur_p2"
                ? .ok(Fixture.page([Fixture.project("proj_c", "블로그 연재", lead: nil)])) : .ok(Fixture.page([]))
        }
        let firstPageRequests = h.server.sent("GET", "/projects").filter { $0.query["after"] == nil }.count
        await m.perform(.retryProjects)
        #expect(await waitUntil { m.projects.items.count == 3 })
        #expect(h.server.sent("GET", "/projects").filter { $0.query["after"] == nil }.count == firstPageRequests)
        #expect(m.projects.failure == nil)
    }
}

// MARK: G3+·G6–G8 프로젝트 작업 폴더

@Suite @MainActor struct ControlInventoryWorkspaceTests {
    // G3+: 새 프로젝트 창의 작업 폴더 칸 — 비우면 기본 폴더(~/HEJO/<이름>)를 미리 보여 주고 본문에 workspace_path를 넣지 않는다.
    @Test func g3plus_emptyFolderShowsDefaultPreviewAndOmitsWorkspacePath() async {
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/projects", .created(Fixture.project("proj_new", "새/프로젝트", lead: nil, members: [], topics: 0, workspace: "/srv/example-home/HEJO/새-프로젝트")))
            $0.plugin("GET", "/projects/proj_new/topics", .ok(Fixture.page([])))
        }
        let m = h.model
        await m.perform(.projectRowAppeared("proj_b"))                 // 목록 끝(마지막 쪽)까지 불러 둔다
        #expect(await waitUntil { m.projects.items.count == 3 && !m.projects.hasMoreBelow })
        #expect(WorkspaceText.defaultPreview(forProjectName: "새프로젝트") == "~/HEJO/새프로젝트")
        #expect(WorkspaceText.defaultPreview(forProjectName: " a/b:c. ") == "~/HEJO/a-b-c")
        #expect(WorkspaceText.defaultPreview(forProjectName: " . ") == "~/HEJO/project")
        #expect(await m.perform(.createProject(name: "새/프로젝트", workspacePath: "  ")) == nil)
        let post = h.server.sent("POST", "/projects")
        #expect(post.count == 1 && post[0].json["name"] == .string("새/프로젝트") && post[0].json["workspace_path"] == nil)
        #expect(await waitUntil { m.projects.items.contains { $0.id == "proj_new" } })
        #expect(m.projects.items.first { $0.id == "proj_new" }?.workspacePath == "/srv/example-home/HEJO/새-프로젝트")
    }

    // G3+: 입력하면 GET /fs/complete?path=로 폴더 후보를 받고(홈 밖이면 문구), 고른 경로는 workspace_path로 나간다. 잘못된 경로·쓰는 중인 폴더는 문구를 보이고 만들지 않는다.
    @Test func g3plus_folderAutocompleteAndWorkspaceErrors() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/fs/complete") { request in
                request.query["path"] == "/etc/"
                    ? .error(400, code: "invalid_workspace", message: "홈 밖", details: #"{"reason":"outside_home"}"#)
                    : .ok(#"{"path":"~/Pro","items":[{"name":"Projects","path":"/srv/example-home/Projects"},{"name":"Prototypes","path":"/srv/example-home/Prototypes"}],"truncated":false}"#)
            }
        }
        let m = h.model
        #expect(WorkspaceText.shouldComplete("~/Pro") && WorkspaceText.shouldComplete("/home") && !WorkspaceText.shouldComplete("Pro") && !WorkspaceText.shouldComplete(""))
        guard case .success(let completion) = await m.completeFolder("~/Pro") else { Issue.record("자동완성 실패"); return }
        #expect(completion.items.map(\.name) == ["Projects", "Prototypes"] && !completion.truncated)
        #expect(h.server.sent("GET", "/fs/complete").first?.query["path"] == "~/Pro")
        let outside = await m.perform(.completeFolder("/etc/"))
        #expect(outside?.contains("홈 폴더 안") == true)

        // 고른 폴더는 그대로 본문에 실린다. 잘못된 경로 문구.
        h.server.plugin("POST", "/projects", .error(400, code: "invalid_workspace", message: "없음", details: #"{"reason":"not_found"}"#))
        let missing = await m.perform(.createProject(name: "새 프로젝트", workspacePath: "~/없는폴더"))
        #expect(missing?.contains("찾지 못했어요") == true)
        #expect(h.server.sent("POST", "/projects").last?.json["workspace_path"] == .string("~/없는폴더"))
        h.server.plugin("POST", "/projects", .error(409, code: "workspace_in_use", message: "사용 중", details: #"{"project_id":"proj_a"}"#))
        let used = await m.perform(.createProject(name: "새 프로젝트", workspacePath: "/srv/example-home/HEJO/랜딩 페이지"))
        #expect(used?.contains("이미 쓰는 폴더") == true)
        #expect(m.projects.items.count == 2)
    }

    // G6: Finder에서 보기 — 연결 주소가 루프백일 때만 그 프로젝트의 작업 폴더를 연다(요청 없음). 다른 Mac이면 열지 않고 도움말 문구.
    @Test func g6_revealInFinderOnlyWhenServerIsLocal() async {
        let local = await TerminalHarness.make()
        let revealer = RecordingRevealer()
        local.model.fileRevealer = revealer
        let before = local.server.requests.count
        #expect(local.model.isServerLocal)
        #expect(await local.model.perform(.revealWorkspace(projectID: "proj_a")) == nil)
        #expect(revealer.revealed == ["/srv/example-home/HEJO/랜딩 페이지"])
        #expect(local.server.requests.count == before)

        let remote = await TerminalHarness.make(address: "https://hejo.example.com:8443")
        let remoteRevealer = RecordingRevealer()
        remote.model.fileRevealer = remoteRevealer
        #expect(!remote.model.isServerLocal)
        #expect(await remote.model.perform(.revealWorkspace(projectID: "proj_a")) == "서버 Mac에서만 열 수 있어요")
        #expect(remoteRevealer.revealed.isEmpty)
    }

    // G7: 경로 복사 — 서버 절대 경로가 클립보드에 들어가고 요청은 없다.
    @Test func g7_copyWorkspacePathPutsServerPathOnClipboard() async {
        let h = await TerminalHarness.make()
        let clipboard = RecordingClipboard()
        h.model.clipboard = clipboard
        let before = h.server.requests.count
        #expect(await h.model.perform(.copyWorkspacePath(projectID: "proj_b")) == nil)
        #expect(clipboard.copied == ["/srv/example-home/HEJO/가계부 자동화"])
        #expect(await h.model.perform(.copyWorkspacePath(projectID: "proj_없음")) != nil)
        #expect(h.server.requests.count == before)
    }

    // G8: 작업 폴더 바꾸기 → PATCH /projects/{id} {workspace_path}, 목록이 새 경로로 바뀐다. 진행 중이면 project_busy 문구, 잘못된 경로면 invalid_workspace 문구.
    @Test func g8_changeWorkspacePatchesPathAndShowsBusyAndInvalidMessages() async {
        let h = await TerminalHarness.make {
            $0.plugin("PATCH", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지", workspace: "/srv/example-home/Work/landing")))
        }
        let m = h.model
        await m.perform(.showOverlay(.changeWorkspace("proj_a")))
        #expect(m.overlay == .changeWorkspace("proj_a"))
        #expect(await m.perform(.changeWorkspace(id: "proj_a", path: "~/Work/landing")) == nil)
        let patch = h.server.sent("PATCH", "/projects/proj_a")
        #expect(patch.count == 1 && patch[0].json == ["workspace_path": .string("~/Work/landing")])
        #expect(await waitUntil { m.projects.items.first?.workspacePath == "/srv/example-home/Work/landing" })

        h.server.plugin("PATCH", "/projects/proj_a", .error(409, code: "project_busy", message: "진행 중"))
        let busy = await m.perform(.changeWorkspace(id: "proj_a", path: "~/Other"))
        #expect(busy?.contains("작업 폴더를 바꿀 수 없어요") == true)
        #expect(m.projects.items.first?.workspacePath == "/srv/example-home/Work/landing")

        h.server.plugin("PATCH", "/projects/proj_a", .error(400, code: "invalid_workspace", message: "파일", details: #"{"reason":"not_a_directory"}"#))
        #expect(await m.perform(.changeWorkspace(id: "proj_a", path: "~/a.txt"))?.contains("폴더가 아니라") == true)
        #expect(await m.perform(.changeWorkspace(id: "proj_a", path: "  ")) != nil)
        #expect(h.server.sent("PATCH", "/projects/proj_a").count == 3)
    }
}

// MARK: C 가운데

@Suite @MainActor struct ControlInventoryCenterTests {
    // C1(10단계 추가 4): ＋ → 직원 입장·퇴장 팝오버. 효과 시험은 `CrewManagerTests.swift`(`c1_…`)에 있다.
    // 여기서는 대응표가 새 동작에 이어져 있고 옛 고용 동작이 없는지만 본다.
    @Test func c1_mapPointsAtCrewManagerActionsAndHireIsGone() {
        #expect(TerminalControlMap.actions["C1"] == [.showCrewManager, .dismissCrewManager, .addMember, .askRemoveMember, .cancelRemoveMember, .removeMember, .openAgentSettings])
        #expect(!TerminalAction.Name.allCases.map(\.rawValue).contains("hire") && !TerminalAction.Name.allCases.map(\.rawValue).contains("loadHireTemplates"))
    }

    // C2: ALL·ACTIVE·DONE → filter를 바꿔 첫 페이지를 다시 요청하고 카운트를 보인다.
    @Test func c2_filterRequestsFirstPageWithFilterAndShowsCounts() async {
        let h = await TerminalHarness.make()
        let m = h.model
        await m.perform(.setFilter(.active))
        #expect(m.topicFilter == .active)
        #expect(await waitUntil { h.server.sent("GET", "/projects/proj_a/topics").contains { $0.query["filter"] == "active" } })
        #expect(await waitUntil { m.topics.counts != nil })
        #expect(m.topics.counts.map { [$0.all, $0.active, $0.done] } == [2, 1, 1])
        await m.perform(.setFilter(.done))
        #expect(await waitUntil { h.server.sent("GET", "/projects/proj_a/topics").contains { $0.query["filter"] == "done" } })
    }

    // C3: 주제 행 클릭 → 주제 선택, 메시지 최신 페이지 요청, 설정·컨텍스트 조회.
    @Test func c3_selectTopicRequestsMessagesSettingsAndContext() async {
        let h = await TerminalHarness.make()
        let m = h.model
        await m.perform(.selectTopic("topic_b"))
        #expect(m.selectedTopicID == "topic_b")
        #expect(await waitUntil { h.server.sent("GET", "/topics/topic_b/messages").count == 1 })
        #expect(h.server.sent("GET", "/topics/topic_b/messages").first?.query["before"] == nil)
        await m.perform(.composerTargetChanged(profile: m.composerRecipient.primaryProfile))
        #expect(await waitUntil { m.composer.settings != nil && m.composer.context != nil && m.composer.models != nil })
        #expect(h.server.sent("GET", "/topics/topic_b/agents/atlas/settings").count == 1)
        #expect(h.server.sent("GET", "/topics/topic_b/agents/atlas/context").count == 1)
        #expect(h.server.sent("GET", "/models").first?.query["agent"] == "atlas")
    }

    // C3: 주제 목록도 스크롤 끝 근접에 다음 페이지를 한 번만 요청하고, 실패하면 그 페이지만 다시 요청한다.
    @Test func c3_topicListPagesOnceAndRetriesOnlyFailedPage() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics") { request in
                request.query["after"] == "cur_t2"
                    ? .error(500, code: "internal_error", message: "잠시 오류")
                    : .ok(Fixture.page([Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING"), Fixture.topic("topic_b", title: "견적 정리", no: 2)], after: "cur_t2", counts: Fixture.counts))
            }
        }
        let m = h.model
        for _ in 0..<3 { await m.perform(.topicRowAppeared("topic_b")) }
        #expect(await waitUntil { m.topics.failure != nil })
        #expect(h.server.sent("GET", "/projects/proj_a/topics").filter { $0.query["after"] == "cur_t2" }.count == 1)
        #expect(m.topics.items.map(\.id) == ["topic_a", "topic_b"])
        h.server.plugin("GET", "/projects/proj_a/topics") { request in
            request.query["after"] == "cur_t2" ? .ok(Fixture.page([Fixture.topic("topic_c", title: "셋째", no: 3)])) : .ok(Fixture.page([]))
        }
        await m.perform(.retryTopics)
        #expect(await waitUntil { m.topics.items.map(\.id) == ["topic_a", "topic_b", "topic_c"] })
    }

    // C4(hejo-v1-2): ＋ New Topic → "무엇을 할까요?" 질문창 → 글을 쓰고 보내기 → POST /projects/{id}/topics/start {text, client_message_id}
    // 한 번, 새 주제가 맨 위에 추가·선택되고 내 글이 첫 글. 취소·바깥 누르기(빈 카드)로 닫힌다. 자세한 수락 시험은 `TopicStartTests`(T-03-02~10).
    @Test func c4_newTopicOpensQuestionCardAndStartsTopic() async {
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/projects/proj_a/topics/start", .created(StartFixture.result(title: "첫 주제", text: "첫 주제")))
            StartFixture.install($0, text: "첫 주제", topicTitle: "첫 주제")
        }
        let m = h.model
        await m.perform(.showOverlay(.newTopic))
        #expect(m.overlay == .newTopic && m.topicStart?.buttons == [.cancel, .send])
        await m.perform(.tapOverlayBackground)
        #expect(m.overlay == nil, "빈 카드는 바깥을 누르면 닫힌다")
        await m.perform(.showOverlay(.newTopic))
        await m.perform(.setTopicStartText("첫 주제"))
        #expect(await m.perform(.sendTopicStart) == nil)
        let post = h.server.sent("POST", "/projects/proj_a/topics/start")
        #expect(post.count == 1 && post[0].json["text"] == .string("첫 주제") && post[0].json["client_message_id"] != nil)
        #expect(h.server.sent("POST", "/projects/proj_a/topics").isEmpty, "옛 제목 생성 경로를 부르지 않는다")
        #expect(m.overlay == nil)
        #expect(await waitUntil { m.topics.items.first?.id == "topic_new" })
        #expect(m.selectedTopicID == "topic_new")
        #expect(await waitUntil { m.messages.items.map(\.id) == ["msg_new"] })
        #expect(TerminalControlMap.actions["C4"]?.contains(.sendTopicStart) == true)
    }

    // C5: 직원 카드 문맥 메뉴 → 담당 지정(PUT /lead)·해제(DELETE /lead)·프로젝트에서 빼기(DELETE /members/{profile}). 진행 중이면 409 문구.
    @Test func c5_crewMenuAssignsClearsAndRemovesWithBusyMessage() async {
        let h = await TerminalHarness.make {
            $0.plugin("PUT", "/projects/proj_a/lead", .ok(Fixture.project("proj_a", "랜딩 페이지", lead: "mira")))
            $0.plugin("DELETE", "/projects/proj_a/lead", .ok(Fixture.project("proj_a", "랜딩 페이지", lead: nil)))
            $0.plugin("DELETE", "/projects/proj_a/members/nova", .ok(Fixture.project("proj_a", "랜딩 페이지", lead: nil, members: [Fixture.member("mira", "Mira", role: "writer"), Fixture.member("atlas", "Atlas")])))
            $0.plugin("DELETE", "/projects/proj_a/members/atlas", .error(409, code: "member_busy", message: "진행 중"))
        }
        let m = h.model
        #expect(await m.perform(.assignLead(profile: "mira")) == nil)
        let put = h.server.sent("PUT", "/projects/proj_a/lead")
        #expect(put.count == 1 && put[0].json["profile"] == .string("mira"))
        #expect(await waitUntil { m.selectedProject?.leadProfile == "mira" })

        #expect(await m.perform(.clearLead) == nil)
        #expect(h.server.sent("DELETE", "/projects/proj_a/lead").count == 1)
        #expect(await waitUntil { m.selectedProject?.leadProfile == nil })

        await m.perform(.showOverlay(.confirmRemoveMember("nova")))
        #expect(m.overlay == .confirmRemoveMember("nova"))
        #expect(await m.perform(.removeMember(profile: "nova")) == nil)
        #expect(h.server.sent("DELETE", "/projects/proj_a/members/nova").count == 1)
        #expect(await waitUntil { m.crew.map(\.profile) == ["mira", "atlas"] })

        let busy = await m.perform(.removeMember(profile: "atlas"))
        #expect(busy?.contains("뺄 수 없어요") == true && m.notice?.contains("뺄 수 없어요") == true)
        #expect(m.crew.map(\.profile) == ["mira", "atlas"])
    }

    // C6: 프로젝트 박스 문맥 메뉴 → 이름 바꾸기(PATCH {name})·삭제 확인(DELETE). 진행 중이면 409 문구, 지우면 목록에서 빠지고 선택이 옮겨 간다.
    @Test func c6_projectMenuRenamesAndDeletesAfterConfirmation() async {
        let h = await TerminalHarness.make {
            $0.plugin("PATCH", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지 v2")))
            $0.plugin("DELETE", "/projects/proj_b", .error(409, code: "project_busy", message: "진행 중"))
        }
        let m = h.model
        await m.perform(.showOverlay(.renameProject("proj_a")))
        #expect(m.overlay == .renameProject("proj_a"))
        #expect(await m.perform(.renameProject(id: "proj_a", name: "랜딩 페이지 v2")) == nil)
        let patch = h.server.sent("PATCH", "/projects/proj_a")
        #expect(patch.count == 1 && patch[0].json["name"] == .string("랜딩 페이지 v2"))
        #expect(await waitUntil { m.projects.items.first?.name == "랜딩 페이지 v2" })

        await m.perform(.showOverlay(.confirmDeleteProject("proj_b")))
        let busy = await m.perform(.deleteProject(id: "proj_b"))
        #expect(busy?.contains("삭제할 수 없어요") == true)
        #expect(m.projects.items.map(\.id).contains("proj_b"))

        h.server.plugin("DELETE", "/projects/proj_a", .ok(#"{"id":"proj_a","deleted":true}"#))
        #expect(await m.perform(.deleteProject(id: "proj_a")) == nil)
        #expect(h.server.sent("DELETE", "/projects/proj_a").count == 1)
        #expect(await waitUntil { !m.projects.items.map(\.id).contains("proj_a") })
        #expect(await waitUntil { m.selectedProjectID == "proj_b" })
    }

    // C7: 탑승권 머리 메뉴 → 주제 보관(POST /archive, 목록에서 빠짐, 진행 중이면 409 문구)·제목 바꾸기(PATCH /topics/{id} {title}).
    @Test func c7_topicMenuArchivesAndRenames() async {
        let archived = LockedFlag()
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/topics/topic_a/archive", .ok(Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, archived: true)))
            $0.plugin("PATCH", "/topics/topic_b", .ok(Fixture.topic("topic_b", title: "새 제목", no: 2)))
            $0.plugin("GET", "/projects/proj_a/topics") { _ in
                archived.value
                    ? .ok(Fixture.page([Fixture.topic("topic_b", title: "새 제목", no: 2)], counts: #"{"all":1,"active":0,"done":1}"#))
                    : .ok(Fixture.page([Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING"), Fixture.topic("topic_b", title: "견적 정리", no: 2)], counts: Fixture.counts))
            }
        }
        let m = h.model
        await m.perform(.showOverlay(.renameTopic("topic_b")))
        #expect(m.overlay == .renameTopic("topic_b"))
        #expect(await m.perform(.renameTopic(id: "topic_b", title: " 새 제목 ")) == nil)
        let patch = h.server.sent("PATCH", "/topics/topic_b")
        #expect(patch.count == 1 && patch[0].json["title"] == .string("새 제목"))
        #expect(await waitUntil { m.topics.items.first { $0.id == "topic_b" }?.title == "새 제목" })

        // 보관된 주제 이름 바꾸기는 409 문구.
        h.server.plugin("PATCH", "/topics/topic_b", .error(409, code: "topic_archived", message: "보관됨"))
        #expect(await m.perform(.renameTopic(id: "topic_b", title: "또 바꿈")) == "보관된 주제예요.")

        // 진행 중이면 보관 거절.
        h.server.plugin("POST", "/topics/topic_a/archive", .error(409, code: "topic_busy", message: "진행 중"))
        let busy = await m.perform(.archiveTopic(id: "topic_a"))
        #expect(busy?.contains("보관할 수 없어요") == true)
        #expect(m.topics.items.map(\.id).contains("topic_a"))

        h.server.plugin("POST", "/topics/topic_a/archive", .ok(Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, archived: true)))
        archived.value = true
        #expect(await m.perform(.archiveTopic(id: "topic_a")) == nil)
        #expect(await waitUntil { m.topics.items.map(\.id) == ["topic_b"] })
        #expect(h.server.sent("POST", "/topics/topic_a/archive").count == 2)
        #expect(await waitUntil { m.selectedTopicID == "topic_b" })
    }

    @Test func c7_deleteOnlyAfterConfirmationAndOnlyOnce() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                Fixture.topic("topic_a", title: "같은 제목", no: 1),
                Fixture.topic("topic_b", title: "같은 제목", no: 2),
            ])))
            $0.plugin("DELETE", "/topics/topic_b", .ok(#"{"id":"topic_b","deleted":true}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        model.setDraftText("보존할 글")
        let b = try #require(model.displayedTopics.last)
        let target = try #require(model.deletionTarget(for: b))
        #expect(target.title == "같은 제목" && target.detail.contains("HJ002"))
        #expect(model.selectedTopicID == "topic_a" && h.server.writes.isEmpty)
        let gate = h.server.gate("DELETE", "/topics/topic_b")
        defer { gate.open() }
        target.confirm()
        target.confirm()
        #expect(await waitUntil { !h.server.writes.isEmpty })
        #expect(model.deletionTarget(for: b) == nil)
        #expect(model.displayedTopics.count == 2)
        gate.open()
        #expect(await waitUntil { model.displayedTopics.map(\.id) == ["topic_a"] })
        #expect(model.selectedTopicID == "topic_a" && model.draft.text == "보존할 글")
        #expect(h.server.writes.map(\.pluginPath) == ["/topics/topic_b"])
        #expect(h.server.writes.first?.method == "DELETE")
    }

    // C7 선택 모드: 여러 주제를 골라 한 번에 보관한다. 진행 중이라 거절된(409) 주제는 고른 채로 남고 개수가 안내된다.
    @Test func c7_bulkSelectionArchivesCheckedTopicsAndKeepsBusyOnes() async {
        let archived = LockedFlag()
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/topics/topic_a/archive", .error(409, code: "topic_busy", message: "진행 중"))
            $0.plugin("POST", "/topics/topic_b/archive", .ok(Fixture.topic("topic_b", title: "견적 정리", no: 2, archived: true)))
            $0.plugin("GET", "/projects/proj_a/topics") { _ in
                archived.value
                    ? .ok(Fixture.page([Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING")], counts: #"{"all":1,"active":1,"done":0}"#))
                    : .ok(Fixture.page([Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING"), Fixture.topic("topic_b", title: "견적 정리", no: 2)], counts: Fixture.counts))
            }
        }
        let m = h.model
        #expect(await waitUntil { m.displayedTopics.count == 2 })
        let selected = m.selectedTopicID

        // 켜기: 문맥 메뉴에서 켜면 그 줄이 골라진 채로, 선택 모드에서 줄을 누르면 대화를 열지 않고 고르기만 한다.
        await m.perform(.startTopicBulk(checking: "topic_b"))
        #expect(m.topicBulk?.checked == ["topic_b"])
        await m.perform(.toggleTopicChecked("topic_b"))
        #expect(m.topicBulk?.checked == [])
        await m.perform(.toggleAllTopicsChecked)
        #expect(m.topicBulk?.checked == ["topic_a", "topic_b"])
        await m.perform(.toggleAllTopicsChecked)
        #expect(m.topicBulk?.checked == [])
        #expect(m.selectedTopicID == selected)
        #expect(h.server.sent("POST", "/topics/topic_a/archive").isEmpty)

        // 아무것도 고르지 않으면 요청이 없다.
        #expect(await m.perform(.archiveCheckedTopics) != nil)
        #expect(h.server.sent("POST", "/topics/topic_b/archive").isEmpty)

        // 둘을 골라 보관: 하나는 보관되고, 진행 중인 하나는 남는다.
        await m.perform(.toggleAllTopicsChecked)
        archived.value = true
        let partial = await m.perform(.archiveCheckedTopics)
        #expect(partial?.contains("1개를 보관했어요") == true && partial?.contains("진행 중인 1개") == true)
        #expect(h.server.sent("POST", "/topics/topic_a/archive").count == 1)
        #expect(h.server.sent("POST", "/topics/topic_b/archive").count == 1)
        #expect(await waitUntil { m.topics.items.map(\.id) == ["topic_a"] })
        #expect(m.topicBulk?.checked == ["topic_a"] && m.topicBulk?.busy == false)

        // 취소하면 꺼진다.
        await m.perform(.endTopicBulk)
        #expect(m.topicBulk == nil)
    }

    // C7 선택 모드 삭제: 확인 카드를 거쳐 고른 주제마다 DELETE /topics/{id}. 모두 지워지면 선택 모드가 꺼진다.
    @Test func c7_bulkSelectionDeletesCheckedTopicsAfterConfirmation() async {
        let deleted = LockedFlag()
        let h = await TerminalHarness.make {
            $0.plugin("DELETE", "/topics/topic_a", .ok(#"{"id":"topic_a","deleted":true}"#))
            $0.plugin("DELETE", "/topics/topic_b", .ok(#"{"id":"topic_b","deleted":true}"#))
            $0.plugin("GET", "/projects/proj_a/topics") { _ in
                deleted.value
                    ? .ok(Fixture.page([], counts: #"{"all":0,"active":0,"done":0}"#))
                    : .ok(Fixture.page([Fixture.topic("topic_a", title: "헤드라인 후보", no: 1), Fixture.topic("topic_b", title: "견적 정리", no: 2)], counts: Fixture.counts))
            }
        }
        let m = h.model
        #expect(await waitUntil { m.displayedTopics.count == 2 })
        await m.perform(.startTopicBulk(checking: nil))
        await m.perform(.toggleAllTopicsChecked)
        // 삭제 버튼은 확인 카드만 연다(요청 없음).
        await m.perform(.showOverlay(.confirmDeleteTopics(2)))
        #expect(m.overlay == .confirmDeleteTopics(2))
        #expect(h.server.sent("DELETE", "/topics/topic_a").isEmpty)

        deleted.value = true
        let result = await m.perform(.deleteCheckedTopics)
        #expect(result == nil)
        #expect(h.server.sent("DELETE", "/topics/topic_a").count == 1 && h.server.sent("DELETE", "/topics/topic_b").count == 1)
        #expect(await waitUntil { m.topics.items.isEmpty })
        #expect(m.topicBulk == nil)
        #expect(m.selectedTopicID == nil)
        #expect(TopicBulkText.deleteConfirmMessage(2).contains("2개") && TopicBulkText.deleteConfirmMessage(2).contains("되돌릴 수 없어요"))
    }

    @Test func c7_bulkResultText() {
        #expect(TopicBulkText.result(verb: "보관", done: 3, busy: 0, failed: 0, failure: nil) == "3개를 보관했어요.")
        #expect(TopicBulkText.result(verb: "보관", done: 0, busy: 0, failed: 0, failure: nil) == nil)
        #expect(TopicBulkText.result(verb: "보관", done: 1, busy: 2, failed: 1, failure: "연결 끊김")
            == "1개를 보관했어요. 진행 중인 2개는 보관하지 않고 남겼어요. 1개는 보관하지 못했어요 · 연결 끊김")
        #expect(TopicBulkText.count(0) == "주제를 골라 주세요" && TopicBulkText.count(2) == "2개 선택됨")
    }

    // C8: 직원 카드 클릭 → 정보 팝오버: GET /agents/{profile}와 이 주제의 설정을 읽고, 이름·역할·상태·모델·추론·허용, 켜진 도구·스킬, 연결 필요 도구를 보인다.
    @Test func c8_crewCardClickShowsAgentInfo() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/agents/atlas", .ok(#"{"profile":"atlas","display_name":"Atlas","role":"developer","toolsets":[{"name":"terminal","configured":true,"enabled":true},{"name":"browser","configured":false,"enabled":true},{"name":"file","configured":true,"enabled":false}],"skills":[{"name":"example-skill","enabled":true},{"name":"off-skill","enabled":false}]}"#))
        }
        let m = h.model
        await m.perform(.showAgentInfo(profile: "atlas"))
        #expect(h.server.sent("GET", "/agents/atlas").count == 1)
        #expect(h.server.sent("GET", "/agents/atlas/config").count == 1) // AC-7
        #expect(h.server.sent("GET", "/topics/topic_a/agents/atlas/settings").count == 1)
        #expect(m.agentInfoPanel?.phase == .loaded)
        let summary = m.agentInfoSummary
        #expect(summary?.name == "Atlas" && summary?.role == "개발자" && summary?.status == "STANDBY")
        #expect(summary?.model == "model-example-1" && summary?.reasoning == "High" && summary?.permission == "Ask")
        #expect(summary?.enabledToolsets == ["terminal"])
        #expect(summary?.enabledSkills == ["example-skill"])
        #expect(summary?.needsConnection == ["browser"])
        #expect(summary?.workspacePath == "/srv/example-home/HEJO/랜딩 페이지")   // 이 프로젝트의 작업 폴더
        await m.perform(.dismissAgentInfo)
        #expect(m.agentInfoPanel == nil)

        // Hermes 연결 실패는 문구로 보이고 팝오버는 실패 상태가 된다.
        h.server.plugin("GET", "/agents/nova", .error(503, code: "hermes_unavailable", message: "Hermes 응답 없음"))
        await m.perform(.showAgentInfo(profile: "nova"))
        if case .failed(let text)? = m.agentInfoPanel?.phase { #expect(text.contains("Hermes")) } else { Issue.record("실패 상태가 아니다") }
    }
}

/// 시험 안에서 응답이 바뀌는 것을 따라가는 작은 상자.
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.withLock { flag } }
        set { lock.withLock { flag = newValue } }
    }
}
