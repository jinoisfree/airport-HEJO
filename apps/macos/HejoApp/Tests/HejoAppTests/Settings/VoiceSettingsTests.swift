// 설정 > 관제실 > 음성대화(REQ-V05, T-07c). 모의 서버로 나간 요청과 화면 값을 단정하고, 말투 칸은 실제 창에서 키로 시험한다.
import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

private let headModel = ModelRef(provider: "anthropic", id: "claude-haiku-4-5")
private let otherModel = ModelRef(provider: "openai-codex", id: "gpt-5.5")
private let voices = ["sol", "maple", "vale"]

private func off(_ profile: String = "writer", auth: String = "auto", restorable: Bool = false) -> HeadVoice {
    HeadVoice(profile: profile, ready: false, auth: auth, voices: voices, restorable: restorable)
}

private func on(_ profile: String = "writer", model: ModelRef? = headModel, instructions: String = "짧게 말해 줘") -> HeadVoice {
    HeadVoice(profile: profile, ready: true, auth: "subscription", model: model, voice: "maple", voices: voices,
              instructions: instructions, restorable: true)
}

/// 시험이 열어 줄 때까지 응답을 붙잡는 문.
private final class Gate: Sendable {
    private let reached = AsyncStream<Void>.makeStream()
    private let opened = AsyncStream<Void>.makeStream()
    func pass() async {
        reached.continuation.finish()
        for await _ in opened.stream {}
    }
    func waitUntilReached() async { for await _ in reached.stream {} }
    func open() { opened.continuation.finish() }
}

/// 음성대화 경로만 흉내 내고 나머지는 `FakeSettingsAPI`에 넘긴다.
private final class FakeVoiceAPI: SettingsServerAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var stored: Result<HeadVoice, HeadVoiceSettingsError>
    /// 끄기가 돌려줄 값(`nil`은 헤드 없음).
    var afterReset: HeadVoice? = off()
    var writeFailures: [HeadVoiceSettingsError] = []
    var modelFailure: SettingsAPIError?
    var readGate: Gate?
    var writeGate: Gate?
    let base = FakeSettingsAPI()

    init(_ voice: Result<HeadVoice, HeadVoiceSettingsError>) { stored = voice }

    var voice: Result<HeadVoice, HeadVoiceSettingsError> {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    var requests: [String] { lock.withLock { log } }
    var writes: [String] { requests.filter { !$0.hasPrefix("GET") } }
    private func note(_ text: String) { lock.withLock { log.append(text) } }

    func headVoice() async throws -> HeadVoice {
        note("GET /head/voice")
        // 붙잡힌 읽기는 붙잡히기 전의 값을 돌려준다(늦게 온 옛 응답).
        let value = voice
        if let gate = readGate { readGate = nil; await gate.pass() }
        return try value.get()
    }

    func setHeadVoice(_ change: HeadVoiceChange) async throws -> HeadVoice {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        note("PUT /head/voice " + String(decoding: try encoder.encode(change), as: UTF8.self))
        if let gate = writeGate { writeGate = nil; await gate.pass() }
        if !writeFailures.isEmpty { throw writeFailures.removeFirst() }
        var next = try voice.get()
        next.ready = true
        next.auth = "subscription"
        next.restorable = true
        switch change.model {
        case .set(let ref): next.model = ref
        case .clear: next.model = nil
        case nil: break
        }
        if let name = change.voice { next.voice = name }
        if let text = change.instructions { next.instructions = text }
        voice = .success(next)
        return next
    }

    func resetHeadVoice() async throws -> HeadVoiceReset {
        note("DELETE /head/voice")
        if let gate = writeGate { writeGate = nil; await gate.pass() }
        if !writeFailures.isEmpty { throw writeFailures.removeFirst() }
        voice = afterReset.map { .success($0) } ?? .failure(.headMissing)
        return HeadVoiceReset(voice: afterReset)
    }

    func modelOptions(profile: String) async throws -> ModelOptions {
        note("GET /models?agent=\(profile)")
        if let modelFailure { throw modelFailure }
        return ModelOptions(current: nil, models: [headModel, otherModel].map {
            .init(ref: AgentModelRef(provider: $0.provider, id: $0.id), label: $0.id, subscriptionRoute: true)
        })
    }

    func head() async throws -> Head { try await base.head() }
    func setHead(profile: String, revision: Int, memoryProfile: String?) async throws -> Head {
        try await base.setHead(profile: profile, revision: revision, memoryProfile: memoryProfile)
    }
    func headScope() async throws -> [HeadScopeAgent] { try await base.headScope() }
    func headProactive() async throws -> HeadProactive { try await base.headProactive() }
    func ratingFeedback() async throws -> Bool { try await base.ratingFeedback() }
    func agents() async throws -> [SettingsAgentSummary] { [.init(profile: "writer", displayName: "작가"), .init(profile: "editor", displayName: "편집자")] }
    func agentConfig(profile: String) async throws -> SettingsAgentConfig { try await base.agentConfig(profile: profile) }
    func updateAgentConfig(profile: String, update: SettingsAgentConfigUpdate, confirm: Bool) async throws -> SettingsAgentConfig {
        try await base.updateAgentConfig(profile: profile, update: update, confirm: confirm)
    }
    func setToolset(profile: String, name: String, enabled: Bool) async throws {}
    func setSkill(profile: String, name: String, enabled: Bool) async throws {}
    func workspaceRoot() async throws -> String { try await base.workspaceRoot() }
    func setWorkspaceRoot(_ path: String) async throws -> String { path }
    func archivedTopics() async throws -> [ArchivedTopic] { [] }
    func unarchive(topicID: String) async throws {}
    func serverStatus() async throws -> ServerStatusInfo { try await base.serverStatus() }
}

@MainActor
private struct Rig {
    let api: FakeVoiceAPI
    let confirmation = MockConfirmation()
    let model: VoiceSettingsModel
    let defaults: UserDefaults
    let cleanup: () -> Void

    init(_ voice: Result<HeadVoice, HeadVoiceSettingsError>) {
        let made = TestDefaults.make("voice-settings")
        defaults = made.defaults
        cleanup = made.cleanup
        api = FakeVoiceAPI(voice)
        model = VoiceSettingsModel(api: api, confirmation: confirmation, preferences: VoicePreferences(defaults: made.defaults))
    }
}

@MainActor
@Suite(.serialized, .oneWindow) struct VoiceSettingsTests {
    private func agentRef(_ ref: ModelRef) -> AgentModelRef { AgentModelRef(provider: ref.provider, id: ref.id) }

    // MARK: 켜기

    @Test func nothingIsWrittenBeforeEnabling() async {
        let rig = Rig(.success(off()))
        defer { rig.cleanup() }
        await rig.model.load()
        #expect(rig.model.voice == off())
        await rig.model.setModel(agentRef(headModel))
        await rig.model.setModel(nil)
        await rig.model.setVoice("maple")
        rig.model.editInstructions("길게 말해 줘")
        await rig.model.saveInstructions()
        await rig.model.turnOff()
        #expect(rig.api.requests == ["GET /head/voice"])
        #expect(rig.model.instructions.isEmpty && rig.confirmation.asked.isEmpty)
    }

    @Test func enableSendsOneEmptyPutThenLoadsModels() async {
        let rig = Rig(.success(off(auth: "api_key")))
        defer { rig.cleanup() }
        await rig.model.load()
        await rig.model.enable()
        #expect(rig.api.writes == ["PUT /head/voice {}"])
        #expect(rig.model.voice?.ready == true && rig.model.action == nil)
        #expect(rig.model.notice == .init(place: .enabling, text: VoiceSettingsText.enabled, isProblem: false))
        #expect(rig.api.requests.last == "GET /models?agent=writer" && rig.model.modelOptionsState == .loaded)
        await rig.model.enable()
        #expect(rig.api.writes.count == 1, "이미 켜졌으면 보내지 않는다")
    }

    /// 안내를 본 뒤 헤드나 계정 방식이 바뀌었으면 켜지 않고 새 안내를 보인다.
    @Test(arguments: [off("editor"), off(auth: "nous")])
    func enableStopsWhenTheShownNoticeIsStale(_ changed: HeadVoice) async {
        let rig = Rig(.success(off(auth: "api_key")))
        defer { rig.cleanup() }
        await rig.model.load()
        rig.api.voice = .success(changed)
        await rig.model.enable()
        #expect(rig.api.writes.isEmpty)
        #expect(rig.model.voice == changed)
        #expect(rig.model.notice?.text == VoiceSettingsText.moved && rig.model.notice?.isProblem == true)
    }

    /// 다른 곳에서 껐거나 헤드가 바뀌었으면 값 하나를 고치다가 다시 켜지 않는다.
    @Test func valueChangeDoesNotTurnItBackOn() async {
        for changed in [off(), on("editor")] {
            let rig = Rig(.success(on()))
            defer { rig.cleanup() }
            await rig.model.load()
            rig.api.voice = .success(changed)
            await rig.model.setVoice("sol")
            #expect(rig.api.writes.isEmpty)
            #expect(rig.model.voice == changed && rig.model.notice?.text == VoiceSettingsText.moved)
        }
    }

    @Test func consentNamesTheAuthChange() {
        #expect(VoiceSettingsText.consentAuth("api_key") == "지금은 OpenAI API 키 방식이에요. 켜면 ChatGPT 계정으로 바뀌어요.")
        #expect(VoiceSettingsText.consentAuth("nous") == "지금은 Nous 크레딧 방식이에요. 켜면 ChatGPT 계정으로 바뀌어요.")
        #expect(VoiceSettingsText.consentAuth("auto").contains("ChatGPT 계정만"))
    }

    // MARK: 값 바꾸기

    @Test func eachValueSendsOnlyItsOwnKey() async {
        let rig = Rig(.success(on()))
        defer { rig.cleanup() }
        await rig.model.load()
        #expect(rig.api.requests == ["GET /head/voice", "GET /models?agent=writer"])
        await rig.model.setModel(agentRef(headModel))
        await rig.model.setVoice("maple")
        await rig.model.setVoice("unknown")
        #expect(rig.api.writes.isEmpty, "같은 값과 목록 밖의 목소리는 보내지 않는다")

        await rig.model.setModel(agentRef(otherModel))
        await rig.model.setModel(nil)
        await rig.model.setVoice("sol")
        await rig.model.setVoice("")
        rig.model.editInstructions("편하게")
        rig.model.editInstructions("편하게 말해 줘")
        #expect(rig.api.writes.count == 4, "글자를 칠 때는 보내지 않는다")
        await rig.model.saveInstructions()
        #expect(rig.api.writes == [
            #"PUT /head/voice {"model":{"id":"gpt-5.5","provider":"openai-codex"}}"#,
            #"PUT /head/voice {"model":null}"#,
            #"PUT /head/voice {"voice":"sol"}"#,
            #"PUT /head/voice {"voice":""}"#,
            #"PUT /head/voice {"instructions":"편하게 말해 줘"}"#,
        ])
        #expect(rig.model.voice?.instructions == "편하게 말해 줘" && !rig.model.instructionsChanged)
        #expect(rig.model.notice == .init(place: .instructions, text: VoiceSettingsText.saved, isProblem: false))
    }

    @Test func failedSaveKeepsServerValueAndTypedText() async {
        let rig = Rig(.success(on()))
        defer { rig.cleanup() }
        await rig.model.load()
        rig.api.writeFailures = [.hermes, .disconnected]
        await rig.model.setVoice("sol")
        #expect(rig.model.voice?.voice == "maple")
        #expect(rig.model.notice == .init(place: .voice, text: VoiceSettingsText.problem(.hermes), isProblem: true))
        rig.model.editInstructions("새 말투")
        await rig.model.saveInstructions()
        #expect(rig.model.instructions == "새 말투" && rig.model.canSaveInstructions)
        #expect(rig.model.notice?.text == VoiceSettingsText.problem(.disconnected))
        await rig.model.saveInstructions()
        #expect(rig.model.voice?.instructions == "새 말투" && !rig.model.instructionsChanged)
    }

    @Test func instructionsLimitCountsCodePointsAndNeverCuts() async {
        let rig = Rig(.success(on(instructions: "")))
        defer { rig.cleanup() }
        await rig.model.load()
        // 화면에는 한 글자지만 코드 포인트는 다섯이다.
        rig.model.editInstructions("👨‍👩‍👧")
        #expect(rig.model.instructionsRemaining == 495)
        let long = String(repeating: "가", count: 501)
        rig.model.editInstructions(long)
        #expect(rig.model.instructionsRemaining == -1 && !rig.model.canSaveInstructions && rig.model.instructions == long)
        await rig.model.saveInstructions()
        #expect(rig.api.writes.isEmpty)
        rig.model.editInstructions(String(long.dropLast()))
        #expect(rig.model.instructionsRemaining == 0 && rig.model.canSaveInstructions)
        rig.model.discardInstructions()
        #expect(rig.model.instructions.isEmpty && !rig.model.canSaveInstructions)
    }

    @Test func modelListFailureStillAllowsClearingAndRetry() async {
        let rig = Rig(.success(on()))
        defer { rig.cleanup() }
        rig.api.modelFailure = .failed(message: "목록 실패")
        await rig.model.load()
        #expect(rig.model.modelOptionsState == .failed("목록 실패"))
        #expect(rig.model.modelChoice.outsideTag != nil, "지금 모델은 목록이 없어도 보인다")
        rig.api.modelFailure = nil
        await rig.model.loadModels()
        #expect(rig.model.modelOptionsState == .loaded)
        #expect(rig.model.modelChoice.selection == .model(agentRef(headModel)))
        await rig.model.setModel(nil)
        #expect(rig.model.modelChoice.selection == nil)
    }

    // MARK: 끄기

    @Test func turnOffAsksThenDeletesAndTellsTheCall() async {
        let rig = Rig(.success(on()))
        defer { rig.cleanup() }
        var turnedOff = 0
        rig.model.onTurnedOff = { turnedOff += 1 }
        await rig.model.load()
        await rig.model.turnOff()
        #expect(rig.api.writes.isEmpty && turnedOff == 0, "확인하지 않으면 보내지 않는다")
        #expect(rig.confirmation.asked.first?.title == VoiceSettingsText.turnOffTitle)
        #expect(rig.confirmation.asked.first?.message.contains("직접 고친 값은 그대로") == true)

        rig.confirmation.answers = [true, true]
        rig.api.writeFailures = [.hermes]
        await rig.model.turnOff()
        #expect(rig.api.writes == ["DELETE /head/voice"] && turnedOff == 0)
        #expect(rig.model.voice == on() && rig.model.canTurnOff && rig.model.action == nil)
        #expect(rig.model.notice?.place == .turningOff && rig.model.notice?.isProblem == true)

        await rig.model.turnOff()
        #expect(rig.api.writes.count == 2 && turnedOff == 1)
        #expect(rig.model.voice == off() && !rig.model.canTurnOff)
        #expect(rig.model.notice == .init(place: .turningOff, text: VoiceSettingsText.turnedOff, isProblem: false))
    }

    /// 켜져 있지 않아도 이전 헤드의 기록이 있으면 되돌린다. 헤드를 해제한 뒤에도 같다.
    @Test func restoresWithoutBeingOn() async {
        let rig = Rig(.success(off("editor", restorable: true)))
        defer { rig.cleanup() }
        rig.confirmation.answers = [true, true]
        rig.api.afterReset = off("editor")
        await rig.model.load()
        await rig.model.turnOff()
        #expect(rig.api.writes == ["DELETE /head/voice"] && rig.model.voice == off("editor"))
        #expect(rig.confirmation.asked.first?.title == VoiceSettingsText.restoreTitle)

        rig.api.voice = .failure(.headMissing)
        rig.api.afterReset = nil
        await rig.model.load()
        #expect(rig.model.state == .failed(.headMissing) && rig.model.canTurnOff)
        await rig.model.turnOff()
        #expect(rig.model.state == .failed(.headMissing) && rig.model.notice?.text == VoiceSettingsText.turnedOff)
    }

    @Test func turnOffSaysWhenItWasAlreadyOnBefore() async {
        let rig = Rig(.success(on()))
        defer { rig.cleanup() }
        var before = on()
        before.restorable = false
        rig.api.afterReset = before
        rig.confirmation.answers = [true]
        await rig.model.load()
        await rig.model.turnOff()
        #expect(rig.model.voice == before && !rig.model.canTurnOff)
        #expect(rig.model.notice?.text == VoiceSettingsText.turnedOffStillReady)
    }

    // MARK: 상태 구분

    @Test func problemsHaveDifferentGuides() async {
        let errors: [HeadVoiceSettingsError] = [.headMissing, .unsupported, .disconnected, .hermes]
        #expect(Set(errors.map(VoiceSettingsText.problem)).count == errors.count)
        for error in errors {
            let rig = Rig(.failure(error))
            defer { rig.cleanup() }
            await rig.model.load()
            #expect(rig.model.state == .failed(error))
            #expect(rig.model.canTurnOff == (error == .headMissing))
        }
        let rig = Rig(.success(on()))
        defer { rig.cleanup() }
        await rig.model.load()
        rig.api.writeFailures = [.headMissing]
        await rig.model.setVoice("sol")
        #expect(rig.model.state == .failed(.headMissing), "저장하다가 헤드가 없어진 것도 같은 안내")
    }

    @Test func adapterKeepsTheCause() async throws {
        let ok = #"{"profile":"default","ready":true,"auth":"subscription","model":null,"voice":"","voices":["sol"],"instructions":"","restorable":true}"#
        let transport = VoiceTransport([
            (409, #"{"error":{"code":"head_not_assigned","message":"헤드 없음"}}"#),
            (404, #"{"detail":"Not Found"}"#),
            (502, #"{"error":{"code":"hermes_error","message":"원문"}}"#),
            (200, ok), (200, ok), (200, #"{"voice":null}"#),
        ])
        let client = PluginClient(baseURL: PetScriptedServer.baseURL,
            credential: .sessionCookie("hermes_session_at=\(PetScriptedServer.token)"), transport: transport)
        let api = PluginSettingsAPI(plugin: { client }, hermesStatus: { nil })
        for expected in [HeadVoiceSettingsError.headMissing, .unsupported, .hermes] {
            await #expect(throws: expected) { _ = try await api.headVoice() }
        }
        #expect(try await api.headVoice().ready)
        #expect(try await api.setHeadVoice(HeadVoiceChange(model: .clear)).model == nil)
        #expect(try await api.resetHeadVoice().voice == nil)
        let requests = await transport.requests
        #expect(requests.map(\.httpMethod) == ["GET", "GET", "GET", "GET", "PUT", "DELETE"])
        #expect(requests.allSatisfy { $0.url?.path.hasSuffix("/head/voice") == true })
        #expect(requests[4].httpBody.map { String(decoding: $0, as: UTF8.self) } == #"{"model":null}"#)

        await #expect(throws: HeadVoiceSettingsError.disconnected) {
            _ = try await PluginSettingsAPI(plugin: { nil }, hermesStatus: { nil }).headVoice()
        }
        #expect(HeadVoiceSettingsError(HejoError.connectionFailed(.refused)) == .disconnected)
    }

    // MARK: 화면을 떠남·늦은 응답

    @Test func leavingDropsValuesAndIgnoresTheLateRead() async {
        let rig = Rig(.success(on()))
        defer { rig.cleanup() }
        let gate = Gate()
        rig.api.readGate = gate
        let old = Task { await rig.model.load() }
        await gate.waitUntilReached()
        #expect(rig.model.state == .loading)
        rig.model.leave()
        gate.open()
        await old.value
        #expect(rig.model.state == .idle && rig.model.voice == nil)

        await rig.model.load()
        rig.model.editInstructions("쓰던 말투")
        rig.model.leave()
        #expect(rig.model.voice == nil && rig.model.instructions.isEmpty && rig.model.modelOptions == nil)
        await rig.model.load()
        #expect(rig.model.instructions == "쓰던 말투", "저장하지 않은 글은 같은 헤드로 돌아오면 남아 있다")
        rig.model.leave()
        rig.api.voice = .success(on("editor"))
        await rig.model.load()
        #expect(rig.model.instructions == "짧게 말해 줘", "다른 헤드에는 옮기지 않는다")
    }

    @Test func oldReadDoesNotCoverTheNewOne() async {
        let rig = Rig(.success(off()))
        defer { rig.cleanup() }
        let gate = Gate()
        rig.api.readGate = gate
        let old = Task { await rig.model.load() }
        await gate.waitUntilReached()
        rig.api.voice = .success(on("editor"))
        await rig.model.load()
        gate.open()
        await old.value
        #expect(rig.model.voice == on("editor"))
    }

    /// 저장하는 동안 화면을 떠났다 오면, 저장이 끝난 뒤의 값을 읽는다.
    @Test func returningDuringASaveWaitsForIt() async {
        let rig = Rig(.success(on()))
        defer { rig.cleanup() }
        await rig.model.load()
        let gate = Gate()
        rig.api.writeGate = gate
        let save = Task { await rig.model.setVoice("sol") }
        await gate.waitUntilReached()
        #expect(rig.model.action == .voice)
        await rig.model.setVoice("vale")
        rig.model.leave()
        await rig.model.load()
        #expect(rig.model.state == .loading)
        gate.open()
        await save.value
        #expect(rig.model.voice?.voice == "sol" && rig.model.action == nil)
        #expect(rig.api.writes.count == 1, "저장하는 동안에는 겹쳐 보내지 않는다")
    }

    @Test func serverChangeDropsTheLateSave() async {
        let rig = Rig(.success(on()))
        defer { rig.cleanup() }
        var turnedOff = 0
        rig.model.onTurnedOff = { turnedOff += 1 }
        rig.confirmation.answers = [true]
        await rig.model.load()
        rig.model.editInstructions("옛 서버에서 쓰던 글")
        let gate = Gate()
        rig.api.writeGate = gate
        let save = Task { await rig.model.turnOff() }
        await gate.waitUntilReached()
        rig.api.voice = .success(on("editor"))
        rig.model.connectionChanged()
        #expect(rig.model.voice == nil && rig.model.instructions.isEmpty, "이전 서버의 값은 바로 사라진다")
        await settle { rig.model.voice != nil }
        #expect(rig.model.voice == on("editor") && rig.model.instructions == "짧게 말해 줘")
        gate.open()
        await save.value
        #expect(rig.model.voice == on("editor") && rig.model.notice == nil && turnedOff == 0)
    }

    /// 켜기를 누르고 확인하는 사이에 서버가 바뀌면 새 서버에 켜기를 보내지 않는다.
    @Test func serverChangeDuringTheCheckSendsNoWrite() async {
        let rig = Rig(.success(off()))
        defer { rig.cleanup() }
        await rig.model.load()
        let gate = Gate()
        rig.api.readGate = gate
        let enable = Task { await rig.model.enable() }
        await gate.waitUntilReached()
        rig.model.connectionChanged()
        gate.open()
        await enable.value
        await settle { rig.model.voice != nil }
        #expect(rig.api.writes.isEmpty && rig.model.voice == off() && rig.model.action == nil)
    }

    @Test func contextFollowsHeadAndServer() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let api = FakeVoiceAPI(.success(on()))
        api.base.headState.profile = "writer"
        let preferences = VoicePreferences(defaults: defaults)
        var environment = SettingsEnvironment(
            store: rig.store, services: rig.services, api: api, switching: rig.switching,
            credentialStoreFor: { [credentials = rig.credentials] in credentials.storeFor($0) },
            petSettings: PetSettings(defaults: defaults), toggleTerminal: {}, homeDirectory: { fakeHome })
        environment.voicePreferences = preferences
        let context = SettingsContext(environment)
        #expect(context.voice.preferences === preferences)
        await context.voice.load()
        await context.controlRoom.loadHead()
        #expect(api.requests.filter { $0 == "GET /head/voice" }.count == 1, "처음 안 헤드로는 다시 읽지 않는다")

        api.voice = .success(off("editor"))
        api.base.headState.profile = "editor"
        await context.controlRoom.loadHead()
        #expect(context.voice.voice == nil, "헤드가 바뀌면 이전 헤드의 값을 바로 지운다")
        await settle { context.voice.voice != nil }
        #expect(context.voice.voice == off("editor"))

        api.voice = .success(on("writer"))
        await context.connection.switchTo(remoteAddress)
        await settle { context.voice.voice == on("writer") }
        #expect(context.voice.voice == on("writer"))
        // 서버를 옮기며 저장한 음성 설정 값에는 주소·계정·말투가 없다(이 모델은 아무것도 저장하지 않는다).
        #expect(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("hejo.voice.") }.isEmpty)
    }

    // MARK: 이 Mac

    @Test func thisMacValuesAreSavedWithoutPrivateData() async {
        let rig = Rig(.success(on(instructions: "비밀 말투")))
        defer { rig.cleanup() }
        await rig.model.load()
        rig.model.editInstructions("저장하지 않은 비밀 말투")
        await rig.model.saveInstructions()
        rig.model.preferences.greeting = false
        rig.model.preferences.keepsWhenClosed = false
        rig.model.preferences.idleMinutes = 10
        let again = VoicePreferences(defaults: rig.defaults)
        #expect(!again.greeting && !again.keepsWhenClosed && again.idleMinutes == 10)
        let stored = rig.defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("hejo.") }
        #expect(Set(stored.keys) == [
            VoicePreferences.Key.greeting, VoicePreferences.Key.keepsWhenClosed, VoicePreferences.Key.idleMinutes,
        ])
        #expect(stored.values.allSatisfy { $0 is NSNumber })
        #expect(rig.api.writes.count == 1, "이 Mac의 값은 서버로 보내지 않는다")
    }

    // MARK: 검색

    @Test func searchFindsVoice() {
        #expect(SettingsAnchor.headVoice.tab == .controlRoom)
        for term in ["음성대화", "음성", "목소리", "말투", "가벼운 모델", "자동 끊기", "먼저 인사하기"] {
            #expect(SettingsSearch.results(for: term).first == .headVoice, "\(term)")
        }
        #expect(SettingsSearch.results(for: "헤드").first == .head)
        #expect(SettingsSearch.results(for: "모델").first == .model)
        #expect(SettingsSearch.results(for: "관제실").first == .controlRoomBox)
    }

    /// 음성대화 값이 늦게 와서 카드가 커져도 그 아래로 바로 간 자리가 화면 밖으로 밀리지 않는다.
    @Test func lowerAnchorStaysVisibleWhenValuesArrive() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let api = FakeVoiceAPI(.success(on()))
        api.base.headState.profile = "writer"
        let gate = Gate()
        api.readGate = gate
        let context = SettingsContext(SettingsEnvironment(
            store: rig.store, services: rig.services, api: api, switching: rig.switching,
            credentialStoreFor: { [credentials = rig.credentials] in credentials.storeFor($0) },
            petSettings: PetSettings(defaults: defaults), toggleTerminal: {}, homeDirectory: { fakeHome }))
        let rows = AnchorRows()
        let host = NSHostingView(rootView: SettingsRootView(context: context)
            .environment(\.palette, TerminalPalette.make(isDark: true))
            .onPreferenceChange(SettingsRows.self) { rows.frames = $0 })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1024, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        context.navigation.select(.controlRoom, target: .headScope)
        await gate.waitUntilReached()
        await settle { host.layoutSubtreeIfNeeded(); return context.controlRoom.scope.isEmpty == false }
        gate.open()
        await settle { host.layoutSubtreeIfNeeded(); return context.voice.modelOptionsState == .loaded }
        await settle({ host.layoutSubtreeIfNeeded(); return false }, rounds: 30)
        let frame = try #require(rows.frames[.headScope]?.first)
        #expect((0...700).contains(frame.midY), "\(frame)")
    }

    // MARK: 말투 칸(실제 창)

    @Test func typingPastingAndUndoInARealWindow() async throws {
        let rig = Rig(.success(on(instructions: "")))
        defer { rig.cleanup() }
        let screen = await VoiceWindow(rig.model)
        defer { screen.close() }
        let field = try #require(screen.composer)
        screen.focus()
        screen.key("a", KeyCode.a)
        screen.key("b", KeyCode.b)
        #expect(field.string == "ab" && rig.model.instructions == "ab")

        let long = String(repeating: "가", count: 600)
        screen.board.clearContents()
        screen.board.setString(long, forType: .string)
        screen.key("v", KeyCode.v, .command)
        #expect(field.string == "ab" + long, "붙여넣은 긴 글을 말없이 자르지 않는다")
        #expect(rig.model.instructionsRemaining == -102 && !rig.model.canSaveInstructions)
        screen.key("\r", KeyCode.returnKey)
        await screen.wait()
        #expect(rig.api.writes.isEmpty && field.string == "ab" + long)

        screen.key("z", KeyCode.z, .command)
        #expect(!field.string.contains("가") && rig.model.instructions == field.string)
        screen.key("z", KeyCode.z, [.command, .shift])
        #expect(field.string == "ab" + long)

        screen.key("a", KeyCode.a, .command)
        screen.key("x", KeyCode.x, .command)
        #expect(field.string.isEmpty && screen.board.string(forType: .string) == "ab" + long)
        screen.board.clearContents()
        screen.board.setString("또박또박", forType: .string)
        screen.key("v", KeyCode.v, .command)
        screen.key("\r", KeyCode.returnKey, .shift)
        #expect(field.string == "또박또박\n", "Shift+Enter는 줄바꿈")
        #expect(rig.api.writes.isEmpty)
        screen.key("\r", KeyCode.returnKey)
        await screen.wait { !rig.api.writes.isEmpty && rig.model.action == nil }
        #expect(rig.api.writes == [#"PUT /head/voice {"instructions":"또박또박\n"}"#])
        #expect(field.string == "또박또박\n" && !rig.model.instructionsChanged)
        #expect(field.window != nil && screen.window.firstResponder === field, "저장한 뒤에도 커서가 남는다")

        // 되돌리기로 글을 바꾼 뒤의 실행 취소가 깨지지 않는다.
        screen.key("b", KeyCode.b)
        rig.model.discardInstructions()
        await screen.wait { screen.composer !== field }
        #expect(screen.composer?.string == "또박또박\n")
        screen.focus()
        screen.key("z", KeyCode.z, .command)
        #expect(screen.composer?.string == "또박또박\n" && rig.model.instructions == "또박또박\n")
        screen.key("b", KeyCode.b)
        #expect(screen.composer?.string == "또박또박\nb")
        screen.key("z", KeyCode.z, .command)
        #expect(screen.composer?.string == "또박또박\n" && rig.model.instructions == "또박또박\n")
    }

    @Test func enterDuringHangulCompositionDoesNotSave() async throws {
        let rig = Rig(.success(on(instructions: "")))
        defer { rig.cleanup() }
        let screen = await VoiceWindow(rig.model)
        defer { screen.close() }
        let field = try #require(screen.composer)
        screen.focus()
        let none = NSRange(location: NSNotFound, length: 0)
        field.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        field.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        await screen.wait()
        #expect(field.hasMarkedText() && field.string == "한", "조합 중에 글을 되쓰지 않는다")
        screen.key("\r", KeyCode.returnKey)
        await screen.wait()
        #expect(rig.api.writes.isEmpty && !field.string.contains("\n"))
        if field.hasMarkedText() { field.insertText("한", replacementRange: field.markedRange()) }
        #expect(field.string == "한" && rig.model.instructions == "한")
        screen.key("\r", KeyCode.returnKey)
        await screen.wait { !rig.api.writes.isEmpty && rig.model.action == nil }
        #expect(rig.api.writes == [#"PUT /head/voice {"instructions":"한"}"#])
    }

    @Test func openingTheScreenNeverWrites() async {
        for voice in [off(auth: "api_key", restorable: true), on()] {
            let rig = Rig(.success(voice))
            defer { rig.cleanup() }
            let screen = await VoiceWindow(rig.model)
            await screen.wait()
            #expect((screen.composer != nil) == voice.ready, "켜기 전에는 서버 값을 고치는 칸이 없다")
            screen.close()
            #expect(rig.api.writes.isEmpty)
        }
    }

    // MARK: 그림(HEJO_VOICE_EVIDENCE에 폴더를 주면 남긴다)

    @Test func rendersInBothThemes() async throws {
        var over = on(model: nil, instructions: "짧고 편안한 존댓말로 말해 줘")
        over.voice = ""
        let scenes: [(String, Result<HeadVoice, HeadVoiceSettingsError>)] = [
            ("off", .success(off(auth: "api_key", restorable: true))), ("on", .success(on())), ("on-none", .success(over)),
            ("head-missing", .failure(.headMissing)), ("unsupported", .failure(.unsupported)),
        ]
        for (name, voice) in scenes {
            for dark in [true, false] {
                for width in [CGFloat(720), 420] {
                    let rig = Rig(voice)
                    defer { rig.cleanup() }
                    let screen = await VoiceWindow(rig.model, width: width, dark: dark)
                    defer { screen.close() }
                    if name == "on-none" { rig.model.editInstructions(String(repeating: "길게 말해 줘 ", count: 80)) }
                    await screen.wait { rig.model.voice?.ready != true || rig.model.modelOptionsState == .loaded }
                    #expect(screen.host.fittingSize.width <= width)
                    try screen.capture("\(name)-\(Int(width))-\(dark ? "dark" : "light").png")
                }
            }
        }
    }
}

private final class AnchorRows: @unchecked Sendable {
    var frames: [SettingsAnchor: [CGRect]] = [:]
}

/// 카드를 실제 창(터미널 창과 같은 패널)에 올리고 앱의 정상 경로로 키를 보낸다.
@MainActor
private final class VoiceWindow {
    let window: NSWindow
    let host: NSHostingView<AnyView>
    let board: NSPasteboard
    private let previousMenu: NSMenu?

    init(_ model: VoiceSettingsModel, width: CGFloat = 640, dark: Bool = true) async {
        let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.voice." + UUID().uuidString))
        board.clearContents()
        self.board = board
        NSApplication.shared.finishLaunching()
        previousMenu = NSApp.mainMenu
        MainMenu.install(on: NSApp)
        let palette = TerminalPalette.make(isDark: dark)
        host = NSHostingView(rootView: AnyView(
            VStack(alignment: .leading) { VoiceSettingsView(model: model, pasteboard: board) }
                .padding(16).frame(width: width).frame(maxHeight: .infinity, alignment: .top)
                .foregroundStyle(palette.ink).toggleStyle(.switch).background(palette.background)
                .environment(\.palette, palette).environmentObject(SettingsNavigation())))
        window = TerminalPanel(
            contentRect: NSRect(x: 80, y: 80, width: width, height: 760), styleMask: TerminalWindowPolicy.styleMask,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        await wait { model.state != .idle && model.state != .loading }
    }

    var composer: ComposerNSTextView? {
        func search(_ view: NSView) -> ComposerNSTextView? {
            (view as? ComposerNSTextView) ?? view.subviews.lazy.compactMap { search($0) }.first
        }
        return search(host)
    }

    func focus() { window.makeFirstResponder(composer) }

    func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        if NSApp.keyWindow !== window { window.makeKeyAndOrderFront(nil) }
        guard NSApp.keyWindow === window else { Issue.record("시험 창이 키 창이 아니다"); return }
        let shown = modifiers.contains(.shift) ? characters.uppercased() : characters
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: shown, charactersIgnoringModifiers: shown,
            isARepeat: false, keyCode: code)!
        expectGeneralPasteboardUnchanged { NSApp.sendEvent(event) }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
    }

    /// 조건이 맞을 때까지(조건이 없으면 잠깐) 화면을 그리며 기다린다.
    func wait(_ condition: (() -> Bool)? = nil) async {
        for _ in 0..<(condition == nil ? 10 : 300) {
            host.layoutSubtreeIfNeeded()
            if condition?() == true { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        host.layoutSubtreeIfNeeded()
    }

    func capture(_ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["HEJO_VOICE_EVIDENCE"] else { return }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        NSApp.mainMenu = previousMenu
        board.releaseGlobally()
    }
}

private actor VoiceTransport: HTTPTransport {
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
