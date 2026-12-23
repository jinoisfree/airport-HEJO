import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 설정 > 직원의 '작업 승인' 카드: 직원 단위 허용의 목록·취소(REQ-01 AC-04)와 질문 대기 시간(REQ-05 AC-01).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct AgentGrantSettingsTests {
    private static let delete = AgentGrant(id: "agr_example_2", server: "example-notes", tool: "delete_page", createdAt: "2026-01-01T00:20:00Z")
    private static let update = AgentGrant(id: "agr_example_1", server: "example-notes", tool: "update_page", createdAt: "2026-01-01T00:10:00Z")
    private static let other = AgentGrant(id: "agr_example_3", server: "example-mail", tool: "send_mail", createdAt: "2026-01-01T00:30:00Z")

    private func makeAPI(question: Int? = 90) -> FakeSettingsAPI {
        var config = FakeSettingsAPI.sampleConfig()
        config.approvals.questionTimeout = question
        let api = FakeSettingsAPI(configs: ["mira": config, "writer": config])
        api.grants = ["mira": [Self.delete, Self.update], "writer": [Self.other]]
        return api
    }

    private func makeModel(_ api: any SettingsServerAPI) async -> AgentSettingsModel {
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        await model.select("mira")
        return model
    }

    // MARK: 허용 목록과 취소

    @Test func listShowsServerOrderAndRemovalUsesTheServersRemainingList() async {
        let api = makeAPI()
        let model = await makeModel(api)
        await model.loadGrants()
        #expect(model.grants == .loaded([Self.delete, Self.update]))

        // 그 사이 다른 곳에서 준 허용도 취소 응답의 남은 목록으로 보인다.
        api.grants?["mira"]?.insert(Self.other, at: 0)
        await model.removeGrant(Self.delete.id)
        #expect(model.grants == .loaded([Self.other, Self.update]) && model.grantsMessage == nil)
        #expect(api.requests(containing: "DELETE") == ["DELETE /agents/mira/grants/agr_example_2"])
        #expect(api.grants?["writer"] == [Self.other])
    }

    @Test func failedRemovalKeepsTheItemAndTells() async {
        let api = makeAPI()
        let model = await makeModel(api)
        await model.loadGrants()
        api.grantDeleteFailure = .failed(message: "연결 끊김")
        await model.removeGrant(Self.delete.id)
        #expect(model.grants == .loaded([Self.delete, Self.update]))
        #expect(model.grantsMessage?.contains("연결 끊김") == true)

        api.grantDeleteFailure = nil
        await model.removeGrant(Self.delete.id)
        #expect(model.grants == .loaded([Self.update]) && model.grantsMessage == nil)
    }

    /// 읽기에 실패해도 다른 설정은 그대로 쓰고, 다시 읽을 수 있다.
    @Test func readFailureLeavesOtherSettingsUsable() async {
        let api = makeAPI()
        api.grantsReadFailure = .failed(message: "연결 끊김")
        let model = await makeModel(api)
        await model.loadGrants()
        #expect(model.grants == .failed("연결 끊김"))
        #expect(model.config != nil && model.message == nil && !model.busy)
        #expect(await model.setApprovalTimeout("120"))
        api.grantsReadFailure = nil
        await model.loadGrants()
        #expect(model.grants == .loaded([Self.delete, Self.update]))
    }

    /// 경로를 모르는 옛 서버(코드 없는 404)와 없는 직원(`profile_not_found`)을 나눈다.
    @Test func adapterSeparatesOldServerFromMissingEmployee() async throws {
        let transport = GrantsTransport([
            (200, #"{"items":[{"id":"agr_example_1","server":"example-notes","tool":"update_page","created_at":"2026-01-01T00:10:00Z"}]}"#),
            (200, #"{"items":[]}"#),
            (404, #"{"detail":"Not Found"}"#),
            (404, #"{"error":{"code":"profile_not_found","message":"Hermes에 없는 직원입니다.","details":{"profiles":["mira"]}}}"#),
        ])
        let client = PluginClient(
            baseURL: PetScriptedServer.baseURL,
            credential: .sessionCookie("hermes_session_at=\(PetScriptedServer.token)"), transport: transport)
        let model = await makeModel(PluginSettingsAPI(plugin: { client }, hermesStatus: { nil }))
        await model.loadGrants()
        #expect(model.grants == .loaded([Self.update]))
        await model.removeGrant("agr_example_1")
        #expect(model.grants == .loaded([]))
        await model.loadGrants()
        #expect(model.grants == .unsupported)
        await model.loadGrants()
        #expect(model.grants == .failed("Hermes에 없는 직원이에요."))

        let requests = await transport.requests
        #expect(requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" } == [
            "GET /api/plugins/hejo_app/agents/mira/grants",
            "DELETE /api/plugins/hejo_app/agents/mira/grants/agr_example_1",
            "GET /api/plugins/hejo_app/agents/mira/grants",
            "GET /api/plugins/hejo_app/agents/mira/grants",
        ])
    }

    // MARK: 늦게 온 응답

    @Test(arguments: [true, false])
    func lateReadCannotCoverTheNewEmployee(fails: Bool) async {
        let api = makeAPI()
        let hold = Hold("GET /agents/mira/grants")
        api.grantsPause = { await hold.wait($0) }
        api.grantsReadFailure = fails ? .failed(message: "늦은 실패") : nil
        let model = await makeModel(api)
        let late = Task { await model.loadGrants() }
        await hold.reached()
        api.grantsReadFailure = nil
        await model.select("writer")
        #expect(model.grants == .loading, "이전 직원의 목록을 남기지 않는다")
        await model.loadGrants()
        hold.open()
        await late.value
        #expect(model.profile == "writer" && model.grants == .loaded([Self.other]) && model.grantsMessage == nil)
    }

    @Test(arguments: [true, false])
    func lateRemovalCannotCoverTheNewEmployee(fails: Bool) async {
        let api = makeAPI()
        let hold = Hold("DELETE /agents/mira/grants/agr_example_2")
        api.grantsPause = { await hold.wait($0) }
        let model = await makeModel(api)
        await model.loadGrants()
        api.grantDeleteFailure = fails ? .failed(message: "늦은 실패") : nil
        let late = Task { await model.removeGrant(Self.delete.id) }
        await hold.reached()
        await model.select("writer")
        await model.loadGrants()
        hold.open()
        await late.value
        #expect(model.profile == "writer" && model.grants == .loaded([Self.other]) && model.grantsMessage == nil)
    }

    /// 취소하기 전의 목록을 들고 늦게 온 읽기가 지운 항목을 되살리지 않는다.
    @Test func staleReadCannotReviveTheRemovedItem() async {
        let api = makeAPI()
        let model = await makeModel(api)
        await model.loadGrants()
        let hold = Hold("GET /agents/mira/grants")
        api.grantsPause = { await hold.wait($0) }
        let stale = Task { await model.loadGrants() }
        await hold.reached()
        await model.removeGrant(Self.delete.id)
        hold.open()
        await stale.value
        #expect(model.grants == .loaded([Self.update]))
    }

    // MARK: 질문 대기 시간

    @Test func questionTimeoutAcceptsOnlyTheContractRange() async {
        let api = makeAPI()
        let model = await makeModel(api)
        for text in ["", "0", "-1", "3601", "1.5", "열"] {
            #expect(await model.setQuestionTimeout(text) == false)
            #expect(model.message?.contains("1–3600초") == true)
        }
        #expect(api.requests(containing: "PUT").isEmpty)
        #expect(await model.setQuestionTimeout("1"))
        #expect(await model.setQuestionTimeout(" 3600 "))
        #expect(model.config?.approvals == SettingsApprovalValues(mode: .smart, timeout: 300, questionTimeout: 3_600))
        #expect(model.message == nil)
        #expect(api.requests(containing: "PUT") == [
            "PUT /agents/mira/config approvals.question_timeout=1 confirm=false",
            "PUT /agents/mira/config approvals.question_timeout=3600 confirm=false",
        ])
    }

    /// 제한 없음(0)은 비운 칸으로 보이고, 고치지 않고 저장하면 아무것도 보내지 않는다.
    @Test func untouchedUnlimitedIsNotSentAndCanBeLimited() async {
        #expect(QuestionTimeoutRule.display(0) == "제한 없음" && QuestionTimeoutRule.fieldText(0) == "")
        #expect(QuestionTimeoutRule.display(90) == "90초" && QuestionTimeoutRule.fieldText(90) == "90")
        let api = makeAPI(question: 0)
        let model = await makeModel(api)
        for text in [QuestionTimeoutRule.fieldText(0), "0"] {
            #expect(await model.setQuestionTimeout(text))
            #expect(model.message == nil)
        }
        #expect(api.requests(containing: "PUT").isEmpty)
        #expect(await model.setQuestionTimeout("600"))
        #expect(model.config?.approvals.questionTimeout == 600)
    }

    // MARK: 화면

    @Test func cardShowsGrantsAndHidesQuestionTimeoutOnOldServers() async throws {
        let api = makeAPI(question: 0)
        let model = await makeModel(api)
        let screen = Screen(model, api)
        defer { screen.close() }
        #expect(await screen.settle { $0.contains("settings.agents.grant.agr_example_2.remove") })
        #expect(screen.identifiers.contains("settings.agents.grant.agr_example_1.remove"))
        #expect(screen.identifiers.contains("settings.agents.questionTimeout"))
        #expect(screen.labels.contains { $0.contains("delete_page") } && screen.labels.contains { $0.contains("example-notes") })
        #expect(screen.labels.contains { $0.contains(QuestionTimeoutRule.unlimited) })

        // 직원을 바꾸면 그 직원의 목록을 읽는다.
        await model.select("writer")
        #expect(await screen.settle { $0.contains("settings.agents.grant.agr_example_3.remove") })
        #expect(!screen.identifiers.contains("settings.agents.grant.agr_example_1.remove"))

        // 옛 서버: 질문 대기 시간 줄이 없고 승인 설정은 남는다.
        api.setConfig(FakeSettingsAPI.sampleConfig(), for: "mira")
        api.grants = nil
        await model.select("mira")
        #expect(await screen.settle { _ in screen.labels.contains { $0.contains(AgentSettingsText.grantsUnsupported) } })
        #expect(!screen.identifiers.contains("settings.agents.questionTimeout"))
        #expect(screen.identifiers.contains("settings.agents.approvalTimeout"))
    }

    @Test func emptyListShowsAShortGuide() async throws {
        let api = makeAPI()
        api.grants = [:]
        let model = await makeModel(api)
        let screen = Screen(model, api)
        defer { screen.close() }
        #expect(await screen.settle { _ in screen.labels.contains { $0.contains(AgentSettingsText.grantsEmpty) } })
    }
}

/// 정한 요청 하나의 응답을 `open`까지 붙잡는다. 나머지 요청은 바로 지나간다.
private final class Hold: Sendable {
    private let request: String
    private let arrived = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()

    init(_ request: String) { self.request = request }

    func wait(_ request: String) async {
        guard request == self.request else { return }
        arrived.continuation.finish()
        for await _ in released.stream {}
    }

    func reached() async { for await _ in arrived.stream {} }
    func open() { released.continuation.finish() }
}

/// 직원 탭을 실제 창에 띄우고 접근성 트리로 읽는다.
@MainActor private final class Screen {
    private let window: NSWindow
    private let host: NSView

    init(_ model: AgentSettingsModel, _ api: FakeSettingsAPI) {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let navigation = SettingsNavigation()
        navigation.select(.agents)
        host = NSHostingView(rootView: AgentsTabView(model: model, hire: AgentHireModel(api: api, agents: model))
            .environmentObject(navigation)
            .environment(\.palette, TerminalPalette.make(isDark: true)))
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 1800),
                          styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window.close() }
    var identifiers: [String] { StudioViewLabels.nodes(window).map(\.identifier) }
    var labels: [String] { StudioViewLabels.collect(window) }

    func settle(_ condition: ([String]) -> Bool) async -> Bool {
        for _ in 0..<200 {
            host.layoutSubtreeIfNeeded()
            if condition(identifiers) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(identifiers)
    }
}

private actor GrantsTransport: HTTPTransport {
    private var responses: [(Int, String)]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(Int, String)]) { self.responses = responses }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let url = try #require(request.url)
        let json: (Int, String)
        if url.path.contains("/grants") {
            requests.append(request)
            try #require(!responses.isEmpty)
            json = responses.removeFirst()
        } else if url.lastPathComponent == "config" {
            json = (200, #"{"profile":"mira","model":null,"reasoning":null,"approvals":{"mode":"smart","timeout":300},"toolsets":[],"skills":[]}"#)
        } else {
            json = (200, #"{"agent":"mira","current":null,"models":[]}"#)
        }
        return HTTPResponse(status: json.0, headers: ["Content-Type": "application/json"], body: Data(json.1.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}
