import Foundation
import HejoCore
import Testing
@testable import HejoApp

private actor OptionsTransport: HTTPTransport {
    private var requests: [String] = []
    private var attempts = 0
    private let pause: @Sendable () async -> Void

    init(pause: @escaping @Sendable () async -> Void = {}) {
        self.pause = pause
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let url = try #require(request.url)
        requests.append(request.httpMethod ?? "")
        let json: String
        if url.lastPathComponent == "config" {
            let profile = url.deletingLastPathComponent().lastPathComponent
            json = #"{"profile":"\#(profile)","model":null,"reasoning":null,"approvals":{"mode":"smart","timeout":300},"toolsets":[],"skills":[],"format_guide":true,"format_guide_set":false}"#
        } else {
            try #require(url.lastPathComponent == "models")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let profile = try #require(items?.first(where: { $0.name == "agent" })?.value)
            if profile == "atlas" { await pause() }
            if profile == "nova" {
                attempts += 1
                if attempts == 1 { throw URLError(.notConnectedToInternet) }
            }
            let models = profile == "empty" ? "[]" :
                #"[{"provider":"example-provider","provider_name":"Example","id":"\#(profile)-model","label":"Example","context_window":null}]"#
            json = #"{"agent":"\#(profile)","current":null,"models":\#(models)}"#
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
    var methods: [String] { requests }
}

@MainActor struct AgentOptionsLoadTests {
    private func makeModel(_ transport: OptionsTransport) -> AgentSettingsModel {
        let client = PluginClient(baseURL: PetScriptedServer.baseURL,
            credential: .sessionCookie("hermes_session_at=\(PetScriptedServer.token)"), transport: transport)
        return AgentSettingsModel(api: PluginSettingsAPI(plugin: { client }, hermesStatus: { nil }),
                                  confirmation: MockConfirmation())
    }

    @Test func configFailureCanRetryWithoutHiring() async {
        let api = FakeSettingsAPI(configs: ["writer": FakeSettingsAPI.sampleConfig()])
        let model = AgentSettingsModel(api: api, confirmation: MockConfirmation())
        api.agentConfigReadFailure = .failed(message: "설정 조회 실패")
        await model.select("writer")
        #expect(model.config == nil)
        #expect(model.message == "설정 조회 실패")
        #expect(model.modelOptionsState == .idle)
        api.agentConfigReadFailure = nil
        await model.select(model.profile)
        #expect(model.message == nil)
        #expect(model.modelOptionsState == .loaded)
        #expect(model.modelOptions?.models.count == 2)
        #expect(api.requests(containing: "POST").isEmpty)
    }

    @Test func emptyAndFailedOptionsAreDistinct() async {
        let transport = OptionsTransport()
        let model = makeModel(transport)
        await model.select("empty")
        #expect(model.modelOptionsState == .loaded)
        #expect(model.modelOptions?.models.isEmpty == true)
        await model.select("nova")
        #expect(model.config != nil)
        #expect(model.modelOptions == nil)
        guard case .failed(let reason) = model.modelOptionsState else {
            Issue.record("후보 조회 실패가 표시되지 않음")
            return
        }
        #expect(!reason.isEmpty)
        await model.select(model.profile)
        #expect(model.modelOptionsState == .loaded)
        #expect(model.modelOptions?.models.map(\.ref.id) == ["nova-model"])
        let methods = await transport.methods
        #expect(methods.allSatisfy { $0 == "GET" })
        await model.select(nil)
        #expect(model.modelOptions == nil)
        #expect(model.modelOptionsState == .idle)
    }

    @Test func lateOptionsCannotReplaceCurrentSelection() async {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let model = makeModel(OptionsTransport {
            started.continuation.finish()
            for await _ in release.stream {}
        })
        let previous = Task {
            await model.select("atlas")
            started.continuation.finish()
        }
        for await _ in started.stream {}
        #expect(model.modelOptionsState == .loading)
        await model.select("writer")
        release.continuation.finish()
        await previous.value
        #expect(model.profile == "writer")
        #expect(model.modelOptionsState == .loaded)
        #expect(model.modelOptions?.models.map(\.ref.id) == ["writer-model"])
    }
}
