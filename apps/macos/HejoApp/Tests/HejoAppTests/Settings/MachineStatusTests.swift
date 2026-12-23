import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 설정 > 서버 및 계정의 '작업을 맡길 컴퓨터' 카드(REQ-MB-01).
@MainActor
@Suite(.timeLimit(.minutes(2))) struct MachineStatusTests {
    private let macbook = MachineList(supported: true, items: [MachineStatus(name: "macbook", allowed: true, reachable: true)])
    private let workstation = MachineList(supported: true, items: [MachineStatus(name: "workstation", allowed: false, reachable: nil)])

    private func makeModel(_ rig: SettingsRig, _ api: HeldMachinesAPI) -> ConnectionSettingsModel {
        let credentials = rig.credentials
        return ConnectionSettingsModel(
            store: rig.store, switching: rig.switching, api: api,
            credentialStoreFor: { credentials.storeFor($0) }, now: { 0 })
    }

    // AC-01
    @Test func reachableAllowedMachineShowsNameAndStatus() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let api = HeldMachinesAPI()
        let model = makeModel(SettingsRig(defaults: defaults), api)
        let load = Task { await model.loadMachines() }
        try await api.waitForCalls(1)
        #expect(model.machineState == .checking)

        api.answer(0, .success(macbook))
        await load.value
        #expect(model.machineState.notice == nil)
        #expect(model.machineState.machines.map(\.name) == ["macbook"])
        #expect(model.machineState.machines.map(MachineStatusState.summary) == ["연결됨 · 사용 허용"])
    }

    // AC-08: 조회가 끝나지 않았거나 실패해도 같은 화면의 다른 기능은 그대로다.
    @Test func slowOrFailedQueryLeavesOtherFeaturesUsable() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let api = HeldMachinesAPI()
        let model = makeModel(rig, api)
        let load = Task { await model.loadMachines() }
        try await api.waitForCalls(1)
        #expect(!model.busy)

        await model.refreshStatus()
        #expect(model.status?.hermesVersion == "9.9.9" && model.latencyMilliseconds == 0)
        #expect(!model.busy && model.message == nil)
        try model.addServer(remoteAddress)
        #expect(model.servers.contains { $0.address == remoteAddress })
        model.presentLogin()
        #expect(rig.switching.logins == 1)
        #expect(model.machineState == .checking)

        api.answer(0, .failure(SettingsAPIError.failed(message: "시간 초과")))
        await load.value
        #expect(model.machineState == .failed)
        #expect(model.status?.hermesVersion == "9.9.9")
        #expect(!model.busy && model.message == nil)

        await model.logout()
        #expect(rig.switching.disconnects == 1 && model.message == "로그아웃했어요.")
    }

    // AC-09: 이전 서버의 결과는 새 결과보다 먼저 오든 늦게 오든 버린다.
    @Test(arguments: [true, false])
    func switchingServerDiscardsPreviousResult(previousAnswersFirst: Bool) async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let api = HeldMachinesAPI()
        let model = makeModel(SettingsRig(defaults: defaults), api)
        let previous = Task { await model.loadMachines() }
        try await api.waitForCalls(1)
        await model.switchTo(remoteAddress)
        #expect(model.activeAddress == remoteAddress)

        if previousAnswersFirst {
            api.answer(0, .success(macbook))
            await previous.value
            #expect(model.machineState == .checking)
        }
        let current = Task { await model.loadMachines() }
        try await api.waitForCalls(2)
        api.answer(1, .success(workstation))
        await current.value
        if !previousAnswersFirst {
            api.answer(0, .success(macbook))
            await previous.value
        }
        #expect(model.machineState == .loaded(workstation))
    }

    // AC-09: 이미 보이던 이전 서버의 결과도 서버를 바꾸면 사라진다.
    @Test func switchingServerClearsShownResult() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let api = HeldMachinesAPI()
        let model = makeModel(SettingsRig(defaults: defaults), api)
        let load = Task { await model.loadMachines() }
        try await api.waitForCalls(1)
        api.answer(0, .success(macbook))
        await load.value
        #expect(model.machineState == .loaded(macbook))
        await model.switchTo(remoteAddress)
        #expect(model.machineState == .checking)
    }

    // AC-10
    @Test func noticeForEachSituation() {
        #expect(MachineStatusState.checking.notice == "확인 중")
        #expect(MachineStatusState.failed.notice == "상태를 확인하지 못했어요.")
        #expect(MachineStatusState.loaded(MachineList(supported: false, items: [])).notice == "이 서버의 Hermes에서는 확인할 수 없어요.")
        #expect(MachineStatusState.loaded(MachineList(supported: true, items: [])).notice
            == "등록한 컴퓨터가 없어요. 서버 터미널에서 hermes machines add로 등록해요.")
        #expect(MachineStatusState.loaded(macbook).notice == nil)
    }

    // AC-10
    @Test(arguments: [
        (true, true, "연결됨 · 사용 허용"), (false, true, "연결 안 됨 · 사용 허용"), (nil, true, "응답 없음 · 사용 허용"),
        (true, false, "연결됨 · 사용 안 함"), (false, false, "연결 안 됨 · 사용 안 함"), (nil, false, "응답 없음 · 사용 안 함"),
    ] as [(Bool?, Bool, String)])
    func summaryForEachStatus(reachable: Bool?, allowed: Bool, expected: String) {
        #expect(MachineStatusState.summary(MachineStatus(name: "macbook", allowed: allowed, reachable: reachable)) == expected)
    }

    // AC-10: 어댑터가 응답을 그대로 넘기고, 옛 플러그인의 404는 조회 실패로 보인다.
    @Test func adapterReadsMachinesAndOldPluginFails() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let transport = MachinesTransport([
            (200, #"{"supported":true,"items":[{"name":"macbook","allowed":true,"reachable":true}]}"#),
            (404, #"{"detail":"Not Found"}"#),
        ])
        let client = PluginClient(
            baseURL: PetScriptedServer.baseURL,
            credential: .sessionCookie("hermes_session_at=\(PetScriptedServer.token)"), transport: transport)
        let credentials = rig.credentials
        let model = ConnectionSettingsModel(
            store: rig.store, switching: rig.switching,
            api: PluginSettingsAPI(plugin: { client }, hermesStatus: { nil }),
            credentialStoreFor: { credentials.storeFor($0) })

        await model.loadMachines()
        #expect(model.machineState == .loaded(macbook))
        await model.loadMachines()
        #expect(model.machineState == .failed && model.message == nil)
        let requests = await transport.requests
        #expect(requests.map(\.httpMethod) == ["GET", "GET"])
        #expect(requests.allSatisfy { $0.url?.path.hasSuffix("/api/plugins/hejo_app/machines") == true })
    }

    // AC-12: 실제 화면에서 열 때 한 번, 사용 중 서버가 바뀔 때마다 한 번만 조회한다.
    // 불필요한 조회가 있었다면 다음 서버 전환의 조회보다 먼저 세어져 횟수가 어긋난다.
    @Test func screenQueriesOnlyOnOpenAndServerChange() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let api = HeldMachinesAPI()
        let model = makeModel(rig, api)
        await model.refreshStatus()
        #expect(api.calls == 0)

        let navigation = SettingsNavigation()
        navigation.select(.connection)
        let host = NSHostingView(rootView: ConnectionTabView(model: model).environmentObject(navigation))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 800),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await api.waitForCalls(1, pumping: host)
        api.answer(0, .success(macbook))

        // 새로 고침, 서버 추가, 같은 서버 선택, 실패한 전환은 조회하지 않는다.
        await model.refreshStatus()
        await model.refreshStatus()
        try model.addServer(remoteAddress)
        await model.switchTo(model.activeAddress)
        rig.switching.failure = HejoError.invalidAddress("나쁜 주소")
        await model.switchTo(remoteAddress)
        rig.switching.failure = nil
        host.layoutSubtreeIfNeeded()
        #expect(api.calls == 1)

        await model.switchTo(remoteAddress)
        try await api.waitForCalls(2, pumping: host)
        #expect(api.calls == 2)
        api.answer(1, .success(workstation))

        // 사용 중 서버를 지우면 이 Mac으로 바뀐다.
        await model.refreshStatus()
        await model.removeServer(remoteAddress)
        try await api.waitForCalls(3, pumping: host)
        #expect(api.calls == 3)
        api.answer(2, .success(macbook))
    }
}

/// 컴퓨터 상태 응답을 시험이 정한 순서로 돌려주는 대역. 나머지는 고정 값이다.
@MainActor private final class HeldMachinesAPI: SettingsServerAPI {
    private var held: [CheckedContinuation<MachineList, any Error>] = []
    var calls: Int { held.count }

    func machines() async throws -> MachineList {
        try await withCheckedThrowingContinuation { held.append($0) }
    }

    func answer(_ call: Int, _ result: Result<MachineList, any Error>) { held[call].resume(with: result) }

    /// 조회가 `count`번 도착할 때까지 기다린다. 끝내 오지 않으면 묶음의 시간 제한이 취소한다.
    func waitForCalls(_ count: Int, pumping host: NSView? = nil) async throws {
        while calls < count {
            host?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func agents() async throws -> [SettingsAgentSummary] { [] }
    func agentConfig(profile: String) async throws -> SettingsAgentConfig { FakeSettingsAPI.sampleConfig() }
    func updateAgentConfig(profile: String, update: SettingsAgentConfigUpdate, confirm: Bool) async throws -> SettingsAgentConfig {
        FakeSettingsAPI.sampleConfig()
    }
    func setToolset(profile: String, name: String, enabled: Bool) async throws {}
    func setSkill(profile: String, name: String, enabled: Bool) async throws {}
    func modelOptions(profile: String) async throws -> ModelOptions { ModelOptions(current: nil, models: []) }
    func workspaceRoot() async throws -> String { "~/HEJO" }
    func setWorkspaceRoot(_ path: String) async throws -> String { path }
    func archivedTopics() async throws -> [ArchivedTopic] { [] }
    func unarchive(topicID: String) async throws {}
    func serverStatus() async throws -> ServerStatusInfo {
        ServerStatusInfo(hermesVersion: "9.9.9", contractVersion: "1.4", loginMode: "gate")
    }
}

private actor MachinesTransport: HTTPTransport {
    private var responses: [(Int, String)]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(Int, String)]) { self.responses = responses }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        requests.append(request)
        try #require(!responses.isEmpty)
        let (status, json) = responses.removeFirst()
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}
