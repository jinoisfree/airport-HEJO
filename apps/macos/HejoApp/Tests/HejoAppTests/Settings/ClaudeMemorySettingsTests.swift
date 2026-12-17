import Foundation
import HejoCore
import Testing
@testable import HejoApp

private actor ClaudeSettingsTransport: HTTPTransport {
    private var responses: [(Int, String)]
    private let pauseFirst: @Sendable () async -> Void
    private(set) var requests: [URLRequest] = []

    init(_ responses: [(Int, String)], pauseFirst: @escaping @Sendable () async -> Void = {}) {
        self.responses = responses
        self.pauseFirst = pauseFirst
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        requests.append(request)
        try #require(!responses.isEmpty)
        let (status, json) = responses.removeFirst()
        if requests.count == 1 { await pauseFirst() }
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}

@MainActor
@Suite(.serialized) struct ClaudeMemorySettingsTests {
    private let initial = #"{"revision":3,"folders":[],"candidates":[{"label":"A","path":"/example/a","count":2}]}"#
    private let added = #"{"revision":4,"folders":[{"id":"cf_b","path":"/example/b","label":"B","count":1,"enabled":true,"state":"ok"}],"candidates":[]}"#
    private let disabled = #"{"revision":5,"folders":[{"id":"cf_b","path":"/example/b","label":"B","count":1,"enabled":false,"state":"ok"}],"candidates":[]}"#
    private let removed = #"{"revision":6,"folders":[],"candidates":[]}"#

    private func model(_ transport: ClaudeSettingsTransport) -> ControlRoomSettingsModel {
        let client = PluginClient(baseURL: PetScriptedServer.baseURL,
            credential: .sessionCookie("hermes_session_at=\(PetScriptedServer.token)"), transport: transport)
        return ControlRoomSettingsModel(api: PluginSettingsAPI(plugin: { client }, hermesStatus: { nil }),
                                        confirmation: MockConfirmation())
    }

    @Test func discoverAddDisableAndRemoveWithoutHead() async throws {
        let candidates = #"{"candidates":[{"label":"B","path":"/example/b","count":1},{"label":"A","path":"/example/a","count":2}]}"#
        let transport = ClaudeSettingsTransport([(200, initial), (200, candidates), (200, added), (200, disabled), (200, removed)])
        let model = model(transport)
        await model.loadClaudeMemory()
        #expect(model.head == nil)
        #expect(model.claudeCandidates.map(\.label) == ["A"])
        await model.discoverClaudeMemory(root: "/example")
        #expect(model.claudeCandidates.map(\.label) == ["B", "A"])
        let candidate = try #require(model.claudeCandidates.first)
        try await confirmation(expectedCount: 3) { changed in
            let observer = NotificationCenter.default.addObserver(
                forName: Notification.Name("hejo.claudeMemorySettingsChanged"), object: nil, queue: nil
            ) { _ in changed() }
            defer { NotificationCenter.default.removeObserver(observer) }
            await model.changeClaudeMemory(.add(candidate))
            let folder = try #require(model.claudeSettings?.folders.first)
            #expect(folder.label == "B" && folder.enabled && folder.count == 1)
            #expect(model.claudeCandidates.map(\.label) == ["A"])
            await model.changeClaudeMemory(.toggle(folder, false))
            let off = try #require(model.claudeSettings?.folders.first)
            #expect(!off.enabled)
            await model.changeClaudeMemory(.remove(off))
            #expect(model.claudeSettings?.folders.isEmpty == true)
        }
        let requests = await transport.requests
        try #require(requests.map(\.httpMethod) == ["GET", "POST", "PUT", "PUT", "PUT"])
        let expected = [
            #"{"root":"/example"}"#,
            #"{"revision":3,"folders":[{"path":"/example/b","enabled":true}]}"#,
            #"{"revision":4,"folders":[{"path":"/example/b","enabled":false}]}"#,
            #"{"revision":5,"folders":[]}"#,
        ]
        for (request, body) in zip(requests.dropFirst(), expected) {
            let actual = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? NSDictionary
            let wanted = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? NSDictionary
            #expect(actual == wanted)
        }
    }

    @Test func conflictLoadsCurrentFoldersWithoutRetryingWrite() async throws {
        let conflict = #"{"error":{"code":"revision_conflict","message":"변경됨","details":{"revision":6}}}"#
        let transport = ClaudeSettingsTransport([(200, added), (409, conflict), (200, removed)])
        let model = model(transport)
        await model.loadClaudeMemory()
        let folder = try #require(model.claudeSettings?.folders.first)
        await model.changeClaudeMemory(.toggle(folder, false))
        #expect(model.claudeSettings?.revision == 6)
        #expect(model.claudeSettings?.folders.isEmpty == true)
        #expect(model.claudeMessage?.contains("다른 곳") == true)
        #expect(!model.claudeBusy)
        let requests = await transport.requests
        #expect(requests.map(\.httpMethod) == ["GET", "PUT", "GET"])
    }

    @Test func lateReadCannotRestoreDisconnectedFolder() async {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let transport = ClaudeSettingsTransport([(200, added), (200, removed)]) {
            started.continuation.finish()
            for await _ in release.stream {}
        }
        let model = model(transport)
        let old = Task {
            await model.loadClaudeMemory()
            started.continuation.finish()
        }
        for await _ in started.stream {}
        await model.loadClaudeMemory()
        release.continuation.finish()
        await old.value
        #expect(model.claudeSettings?.revision == 6)
        #expect(model.claudeSettings?.folders.isEmpty == true)
        #expect(model.claudeCandidates.isEmpty)
    }

    @Test func stateLabelsAndLegacyServer() async {
        #expect(ClaudeMemorySettingsView.stateLabel("ok") == "연결됨")
        #expect(ClaudeMemorySettingsView.stateLabel("missing") == "폴더 없음")
        #expect(ClaudeMemorySettingsView.stateLabel("unreadable") == "읽을 수 없음")
        let model = ControlRoomSettingsModel(api: FakeSettingsAPI(), confirmation: MockConfirmation())
        await model.loadClaudeMemory()
        #expect(model.claudeSettings == nil && model.claudeMessage != nil)
    }
}
