import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

private actor DefaultsTransport: HTTPTransport {
    private var replies: [(Int, String)]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [(Int, String)]) { self.replies = replies }

    /// "GET choices=true", "PUT"처럼 적은 요청 순서.
    var sent: [String] { requests.map { [$0.httpMethod, $0.url?.query].compactMap { $0 }.joined(separator: " ") } }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        #expect(request.url?.path == "/api/plugins/hejo_app/studio/defaults")
        requests.append(request)
        guard !replies.isEmpty else { throw URLError(.timedOut) }
        let (status, json) = replies.removeFirst()
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}

@MainActor private final class ServerBox { var client: PluginClient?; init(_ client: PluginClient?) { self.client = client } }

@MainActor
@Suite(.serialized) struct StudioDefaultsSettingsTests {
    private static let choices = """
    [{"provider":"claude","error":null,"models":[
       {"id":"c-main","label":"C Main","is_default":true,"thinking":[
         {"id":"medium","label":"medium","is_default":true},{"id":"high","label":"high","is_default":false}]},
       {"id":"c-plain","label":"C Plain","is_default":false,"thinking":[]}]},
     {"provider":"codex","error":null,"models":[
       {"id":"x-main","label":"X Main","is_default":true,"thinking":[
         {"id":"low","label":"low","is_default":true},{"id":"high","label":"high","is_default":false}]}]}]
    """
    private static let implement = #"{"provider":"claude","model":"c-main","thinking":"medium"}"#
    private static let review = #"{"provider":"codex","model":"x-main","thinking":"high"}"#

    private static func body(_ method: String = "parallel", build: String = "null", plan: String = #"{"model":"c-main","thinking":"high"}"#,
                             implement: String = implement, review: String = review, revision: Int = 3,
                             choices: String? = choices) -> String {
        let tail = choices.map { #","choices":"# + $0 } ?? ""
        return #"{"values":{"method":"\#(method)","build":\#(build),"plan":\#(plan),"implement":\#(implement),"review":\#(review)},"revision":\#(revision)\#(tail)}"#
    }
    private static func example(_ name: String) throws -> (Int, String) {
        let example = try ConsentFixtures.example(name)
        return (example.status, try ConsentFixtures.text(example.response))
    }

    private func client(_ transport: DefaultsTransport, port: Int = 9119) -> PluginClient {
        PluginClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!,
                     credential: .sessionCookie("hermes_session_at=\(PetScriptedServer.token)"), transport: transport)
    }
    private func agents(_ box: ServerBox) -> AgentSettingsModel {
        AgentSettingsModel(api: PluginSettingsAPI(plugin: { await box.client }, hermesStatus: { nil }), confirmation: MockConfirmation())
    }
    private func screen(_ replies: [(Int, String)]) async -> (StudioDefaultsSettingsModel, DefaultsTransport) {
        let transport = DefaultsTransport(replies)
        let model = StudioDefaultsSettingsModel(agents: agents(ServerBox(client(transport))))
        await model.load()
        return (model, transport)
    }
    private func expectPut(_ transport: DefaultsTransport, _ expected: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let request = try #require(await transport.requests.last, sourceLocation: sourceLocation)
        #expect(request.httpMethod == "PUT", sourceLocation: sourceLocation)
        let actual = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? NSDictionary
        #expect(actual == (try JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary), sourceLocation: sourceLocation)
    }

    // MARK: 읽기와 저장

    @Test func contractExampleIsShownAndOnlyTheChangedItemIsSaved() async throws {
        let (model, transport) = await screen([try Self.example("studio-defaults-get-choices"), try Self.example("studio-defaults-put-ok")])
        #expect(await transport.sent == ["GET choices=true"])
        #expect(model.draft == model.saved?.values && !model.canSave && model.message == nil)
        #expect(model.modelOptions(.plan).map(\.label) == ["Model Example"])
        #expect(model.thinkingOptions(.implement).map(\.id) == ["medium", "high"])
        // 목록을 읽지 못한 제공자는 까닭을 보이고 지금 값은 그대로 둔다.
        #expect(model.problem(.plan) == nil)
        #expect(model.problem(.review) == "지금 쓸 수 있는 모델 목록을 읽지 못했으니 잠시 뒤 다시 시도하세요.")
        #expect(model.modelOptions(.review) == [StudioDefaultsOption(id: "model-example-2", label: "model-example-2")])
        #expect(model.thinkingOptions(.review) == [StudioDefaultsOption(id: "high", label: "high")])

        await model.save()
        #expect(await transport.requests.count == 1, "바뀐 것이 없으면 보내지 않는다")
        model.choose(thinking: "high", for: .implement)
        #expect(model.canSave)
        await model.save()
        try await expectPut(transport, #"{"revision":0,"values":{"implement":{"provider":"claude","model":"model-example","thinking":"high"}}}"#)
        #expect(model.saved?.revision == 1 && model.saved?.values.implement.thinking == "high")
        #expect(!model.changed && !model.busy && model.message == nil)
        #expect(model.modelOptions(.plan).map(\.label) == ["Model Example"], "저장한 뒤에도 읽어 둔 목록을 쓴다")
    }

    @Test func pressingSaveTwiceSendsOnce() async throws {
        let (model, transport) = await screen([(200, Self.body()), (200, Self.body("solo", revision: 4, choices: nil))])
        model.choose(method: "solo")
        let first = Task { await model.save() }, second = Task { await model.save() }
        await first.value
        await second.value
        #expect(await transport.sent == ["GET choices=true", "PUT"])
        try await expectPut(transport, #"{"revision":3,"values":{"method":"solo"}}"#)
        #expect(model.saved?.revision == 4 && !model.canSave)
    }

    @Test func aConflictShowsTheNewValuesAndWaitsForTheUser() async throws {
        let fresh = Self.body("cross", build: #""single""#, revision: 8)
        let (model, transport) = await screen([(200, Self.body()), try Self.example("studio-defaults-put-conflict"), (200, fresh), (200, fresh)])
        model.choose(method: "solo")
        await model.save()
        #expect(await transport.sent == ["GET choices=true", "PUT", "GET choices=true"], "스스로 다시 저장하지 않는다")
        #expect(model.saved?.revision == 8 && model.draft?.method == "cross" && !model.changed && !model.busy)
        #expect(model.message?.contains("다시 골라 주세요") == true)
        // 다시 고르면 새 판으로 보낸다.
        model.choose(build: "parallel")
        #expect(model.message == nil)
        await model.save()
        try await expectPut(transport, #"{"revision":8,"values":{"build":"parallel"}}"#)
    }

    @Test func refusalsKeepTheChoiceAndSayWhy() async throws {
        let unavailable = #"{"error":{"code":"studio_unavailable","message":"x","details":{}}}"#
        let (model, transport) = await screen([(200, Self.body()), try Self.example("studio-defaults-put-invalid"), (503, unavailable), (500, "{}")])
        model.choose(thinking: "medium", for: .plan)
        let picked = model.draft
        for expected in ["model-missing 모델은 지금 쓸 수 있는 목록에 없습니다.",
                         "지금은 모델 목록을 읽지 못해 바꿀 수 없어요. 잠시 뒤 다시 시도해 주세요.",
                         "저장됐는지 확인하지 못했어요. 새로고침해서 지금 값을 확인해 주세요.",
                         "저장됐는지 확인하지 못했어요. 새로고침해서 지금 값을 확인해 주세요."] {
            await model.save()
            #expect(model.message == expected)
            #expect(model.draft == picked && model.saved?.revision == 3 && model.canSave)
        }
        #expect(await transport.sent == ["GET choices=true"] + Array(repeating: "PUT", count: 4))
    }

    @Test func aFailedReadShowsNoValues() async throws {
        let (model, transport) = await screen([try Self.example("studio-defaults-get-error"), (200, Self.body())])
        #expect(model.draft == nil && !model.canSave && model.message?.contains("불러오지 못했어요") == true)
        await model.load()
        #expect(model.draft != nil && model.message == nil)
        await model.load()
        #expect(model.draft == nil, "다시 읽지 못하면 옛 값을 지금 값처럼 두지 않는다")
        #expect(await transport.requests.count == 3)

        let offline = StudioDefaultsSettingsModel(agents: agents(ServerBox(nil)))
        await offline.load()
        #expect(offline.draft == nil && offline.message?.contains("서버에 연결하면") == true)
    }

    @Test func valuesOfAnotherServerAreNotSaved() async throws {
        let old = DefaultsTransport([(200, Self.body())])
        let new = DefaultsTransport([(200, Self.body("cross", build: #""single""#))])
        let box = ServerBox(client(old))
        let model = StudioDefaultsSettingsModel(agents: agents(box))
        await model.load()
        model.choose(method: "solo")
        box.client = client(new, port: 9120)
        await model.save()
        #expect(await old.sent == ["GET choices=true"])
        #expect(await new.sent == ["GET choices=true"])
        #expect(model.draft?.method == "cross" && model.message?.contains("서버가 바뀌어") == true)
    }

    // MARK: 고르기 규칙

    @Test func crossNeedsABuildAndParallelNeedsClaude() async throws {
        let (model, transport) = await screen([(200, Self.body()), (200, Self.body("cross", build: #""single""#, revision: 4, choices: nil))])
        model.choose(method: "cross")
        #expect(model.draft?.build == nil && !model.canSave, "구현 방식을 고르기 전에는 저장하지 않는다")
        model.choose(build: "single")
        model.choose(provider: "codex", for: .implement)
        #expect(!model.canSave && model.modelOptions(.implement).map(\.label) == ["골라 주세요", "X Main"])
        #expect(model.thinkingOptions(.implement).isEmpty)
        model.choose(model: "x-main", for: .implement)
        #expect(model.draft?.implement == StudioDevWorker(provider: "codex", model: "x-main", thinking: "low"))
        // 병렬개발로 바꾸면 Codex 구현은 저장된 Claude 구현으로 돌아간다.
        model.choose(method: "parallel")
        #expect(model.draft?.build == nil && !model.changed)

        model.choose(method: "cross")
        model.choose(build: "single")
        model.choose(provider: "codex", for: .implement)
        model.choose(model: "x-main", for: .implement)
        await model.save()
        try await expectPut(transport, #"""
        {"revision":3,"values":{"method":"cross","build":"single","implement":{"provider":"codex","model":"x-main","thinking":"low"}}}
        """#)
    }

    @Test func leavingCrossWithACodexImplementer() async throws {
        let codex = #"{"provider":"codex","model":"x-main","thinking":"low"}"#
        let (model, transport) = await screen([(200, Self.body("cross", build: #""single""#, implement: codex)),
                                               (200, Self.body("solo", implement: codex, revision: 4, choices: nil))])
        model.choose(method: "parallel")
        #expect(model.draft?.implement == StudioDevWorker(provider: "claude", model: "", thinking: nil))
        #expect(!model.canSave, "Claude 모델을 고르기 전에는 저장하지 않는다")
        // 고르다 만 구현은 남지 않는다. 단독개발은 구현과 검증을 쓰지 않지만 저장된 값은 그대로다.
        model.choose(method: "solo")
        #expect(model.draft?.implement == model.saved?.values.implement && model.draft?.review == model.saved?.values.review)
        await model.save()
        try await expectPut(transport, #"{"revision":3,"values":{"method":"solo","build":null}}"#)
    }

    @Test func reviewCanBeTurnedOffAndBack() async throws {
        let (model, transport) = await screen([(200, Self.body()), (200, Self.body(review: "null", revision: 4, choices: nil))])
        let review = model.draft?.review
        model.choose(provider: nil, for: .review)
        #expect(model.draft?.review == nil && model.canSave)
        model.choose(provider: "codex", for: .review)
        #expect(model.draft?.review == review && !model.changed)
        model.choose(provider: nil, for: .review)
        await model.save()
        try await expectPut(transport, #"{"revision":3,"values":{"review":null}}"#)
        model.choose(provider: "claude", for: .review)
        #expect(!model.canSave)
        model.choose(model: "c-plain", for: .review)
        #expect(model.draft?.review == StudioDevWorker(provider: "claude", model: "c-plain", thinking: "") && model.canSave)
        #expect(model.thinkingOptions(.review) == [StudioDefaultsOption(id: "", label: "추론 없음")])
    }

    @Test func aMissingModelKeepsItsNameAndANewModelKeepsASupportedThinking() async throws {
        let gone = #"{"provider":"claude","model":"c-gone","thinking":"max"}"#
        let (model, _) = await screen([(200, Self.body(plan: #"{"model":"c-main","thinking":"xhigh"}"#, implement: gone))])
        #expect(!model.changed)
        #expect(model.modelOptions(.implement).map(\.label) == ["c-gone", "C Main", "C Plain"])
        #expect(model.thinkingOptions(.implement) == [StudioDefaultsOption(id: "max", label: "max")])
        #expect(model.problem(.implement)?.contains("쓸 수 없는 모델") == true)
        #expect(model.thinkingOptions(.plan).map(\.label) == ["xhigh", "medium (기본)", "high"])
        #expect(model.problem(.plan)?.contains("쓸 수 없는 추론") == true)

        model.choose(model: "c-main", for: .implement)
        #expect(model.problem(.implement) == nil)
        #expect(model.draft?.implement.thinking == "medium", "지원하지 않는 추론은 그 모델의 기본값으로 바꾼다")
        #expect(model.modelOptions(.implement).map(\.id) == ["c-main", "c-plain"])
        model.choose(thinking: "high", for: .plan)
        model.choose(model: "c-plain", for: .plan)
        #expect(model.draft?.plan.thinking == "")
        model.choose(model: "없는 모델", for: .plan)
        #expect(model.draft?.plan.model == "c-plain", "목록에 없는 모델은 고를 수 없다")

        let (kept, _) = await screen([(200, Self.body(implement: #"{"provider":"claude","model":"c-gone","thinking":"high"}"#))])
        kept.choose(model: "c-main", for: .implement)
        #expect(kept.draft?.implement.thinking == "high")
    }

    // MARK: 화면

    @Test func soloShowsTheUnusedValuesDisabled() async throws {
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let transport = DefaultsTransport([(200, Self.body("solo"))])
        let host = NSHostingView(rootView: StudioDefaultsSettingsView(agents: agents(ServerBox(client(transport))))
            .environmentObject(SettingsNavigation())
            .environment(\.palette, TerminalPalette.make(isDark: true)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 900), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let prefix = "settings.studio.defaults."
        var shown: [String: Bool] = [:]
        for _ in 0..<300 where shown.count < 11 {
            host.layoutSubtreeIfNeeded()
            shown = Dictionary(StudioViewLabels.nodes(window).filter { $0.identifier.hasPrefix(prefix) }
                .map { (String($0.identifier.dropFirst(prefix.count)), $0.enabled) }, uniquingKeysWith: { $0 || $1 })
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(shown == ["method": true, "plan.model": true, "plan.thinking": true, "reload": true, "save": false,
                          "implement.provider": false, "implement.model": false, "implement.thinking": false,
                          "review.provider": false, "review.model": false, "review.thinking": false])
        let labels = StudioViewLabels.collect(window)
        #expect(labels.filter { $0.contains("단독개발은 쓰지 않아요") }.count == 2)
        #expect(labels.contains { $0.contains("저장된 값이에요") })
    }
}
