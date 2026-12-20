// 설정 > 관제실 '먼저 말 걸기'(REQ-B6DB-07 AC-03·04, 계약 V7.8). 모의 서버로 나간 요청과 화면 값을 단정한다.
import Combine
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
@Suite(.serialized) struct ProactiveSettingsTests {
    private func fixture() -> (FakeSettingsAPI, ControlRoomSettingsModel) {
        let api = FakeSettingsAPI()
        return (api, ControlRoomSettingsModel(api: api, confirmation: MockConfirmation()))
    }

    private func puts(_ api: FakeSettingsAPI) -> [String] { api.requests(containing: "PUT /head/proactive") }

    // MARK: 읽기

    @Test func loadShowsServerValues() async {
        let (api, model) = fixture()
        api.proactiveState = HeadProactive(
            revision: 4, enabled: false, dailyLimit: 0, quietStart: "23:30", quietEnd: "07:05", sentToday: 2)
        #expect(model.proactive == nil)
        await model.loadProactive()
        #expect(model.proactive == api.proactiveState)
        #expect(model.proactiveMessage == nil && !model.proactiveBusy)
        #expect(api.requests == ["GET /head/proactive"])
    }

    @Test func loadFailureShowsNotice() async {
        let (api, model) = fixture()
        api.proactiveReadFailure = .failed(message: "서버에 연결되어 있지 않아요.")
        await model.loadProactive()
        #expect(model.proactive == nil)
        #expect(model.proactiveMessage == "서버에 연결되어 있지 않아요.")
    }

    // MARK: 저장(바꾼 값 하나 + 지금 판)

    @Test func toggleSendsOnlyEnabledWithCurrentRevisionAndShowsServerResult() async {
        let (api, model) = fixture()
        await model.loadProactive()
        await model.setProactiveEnabled(true)
        #expect(puts(api).isEmpty, "같은 값이면 보내지 않는다")
        await model.setProactiveEnabled(false)
        #expect(puts(api) == ["PUT /head/proactive {revision=0, enabled=false}"])
        #expect(model.proactive?.enabled == false && model.proactive?.revision == 1)
        #expect(model.proactive == api.proactiveState)
        await model.setProactiveEnabled(true)
        #expect(puts(api).last == "PUT /head/proactive {revision=1, enabled=true}")
        #expect(model.proactive?.enabled == true && model.proactive?.revision == 2)
        #expect(model.proactiveMessage == nil && !model.proactiveBusy)
    }

    @Test func dailyLimitSendsOnlyLimitWithinRange() async {
        let (api, model) = fixture()
        await model.loadProactive()
        await model.setProactiveDailyLimit(0)
        #expect(puts(api) == ["PUT /head/proactive {revision=0, daily_limit=0}"])
        #expect(model.proactive?.dailyLimit == 0 && model.proactive?.revision == 1)
        await model.setProactiveDailyLimit(20)
        #expect(puts(api).last == "PUT /head/proactive {revision=1, daily_limit=20}")
        #expect(model.proactive?.dailyLimit == 20)
        // 범위 밖은 보내지 않는다.
        await model.setProactiveDailyLimit(21)
        await model.setProactiveDailyLimit(-1)
        #expect(puts(api).count == 2)
        #expect(model.proactive?.dailyLimit == 20)
    }

    @Test func quietTimesSendOnlyTheChangedEnd() async throws {
        let (api, model) = fixture()
        await model.loadProactive()
        await model.setProactiveQuietStart(try #require(ProactiveClockTime(hour: 22, minute: 0)))
        #expect(puts(api).isEmpty, "같은 시각이면 보내지 않는다")
        await model.setProactiveQuietStart(try #require(ProactiveClockTime(hour: 21, minute: 30)))
        #expect(puts(api) == ["PUT /head/proactive {revision=0, quiet_start=21:30}"])
        await model.setProactiveQuietEnd(try #require(ProactiveClockTime(hour: 7, minute: 5)))
        #expect(puts(api).last == "PUT /head/proactive {revision=1, quiet_end=07:05}")
        #expect(model.proactive?.quietStart == "21:30" && model.proactive?.quietEnd == "07:05")
        #expect(model.proactive?.revision == 2)
        // 시작과 끝을 같게 하면 조용한 시간 없음(서버 값 그대로 보인다).
        await model.setProactiveQuietEnd(try #require(ProactiveClockTime(hour: 21, minute: 30)))
        #expect(model.proactive?.quietStart == model.proactive?.quietEnd)
    }

    // MARK: 오류

    @Test func revisionConflictRereadsAndExplains() async {
        let (api, model) = fixture()
        await model.loadProactive()
        api.proactiveChangeBeforeNextPut = HeadProactive(
            revision: 0, enabled: true, dailyLimit: 7, quietStart: "00:00", quietEnd: "00:00", sentToday: 1)
        await model.setProactiveDailyLimit(5)
        #expect(api.requests == [
            "GET /head/proactive", "PUT /head/proactive {revision=0, daily_limit=5}", "GET /head/proactive",
        ])
        #expect(model.proactive?.dailyLimit == 7 && model.proactive?.revision == 1)
        #expect(model.proactive == api.proactiveState)
        #expect(model.proactiveMessage == ControlRoomSettingsText.proactiveConflict)
        #expect(!model.proactiveBusy)
        // 다시 읽은 판으로 다음 저장이 나간다.
        await model.setProactiveDailyLimit(5)
        #expect(puts(api).last == "PUT /head/proactive {revision=1, daily_limit=5}")
        #expect(model.proactive?.dailyLimit == 5 && model.proactiveMessage == nil)
    }

    @Test func otherErrorShowsNoticeAndKeepsLastServerValues() async {
        let (api, model) = fixture()
        await model.loadProactive()
        let before = model.proactive
        var changes = 0
        let watch = model.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }
        api.proactiveWriteFailures = [.failed(message: "daily_limit must be 0..20")]
        await model.setProactiveEnabled(false)
        #expect(puts(api) == ["PUT /head/proactive {revision=0, enabled=false}"])
        #expect(model.proactive == before, "화면 값은 마지막으로 읽은 서버 값")
        #expect(model.proactive?.enabled == true)
        #expect(model.proactiveMessage == "daily_limit must be 0..20")
        #expect(!model.proactiveBusy)
        #expect(changes > 0, "토글이 서버 값으로 돌아가게 다시 그린다")
        // 다시 읽지 않는다(연결이 끊긴 경우에도 마지막 값이 남는다).
        #expect(api.requests(containing: "GET /head/proactive").count == 1)
    }

    // MARK: 늦게 온 응답

    @Test func lateReadDoesNotOverwriteSavedValue() async {
        let (api, model) = fixture()
        await model.loadProactive()
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        api.proactiveReadPause = {
            started.continuation.finish()
            for await _ in release.stream {}
        }
        // 지금 값(판 0)을 잡은 읽기가 멈춘 사이에 저장이 끝난다.
        let old = Task { await model.loadProactive() }
        for await _ in started.stream {}
        api.proactiveReadPause = nil
        await model.setProactiveEnabled(false)
        #expect(model.proactive?.revision == 1 && model.proactive?.enabled == false)
        release.continuation.finish()
        await old.value
        #expect(model.proactive?.revision == 1 && model.proactive?.enabled == false)
        #expect(!model.proactiveBusy)
    }

    // MARK: 문구·시각

    @Test func holdNotices() {
        #expect(ControlRoomSettingsText.proactiveHold(nil) == nil)
        #expect(ControlRoomSettingsText.proactiveHold("guard_unavailable")
            == "이 Hermes에서는 먼저 말 걸기를 쓸 수 없어요. Hermes를 업데이트한 뒤 다시 확인해 주세요.")
        #expect(ControlRoomSettingsText.proactiveHold("retry_wait") == "직전 알림을 보내지 못했어요. 잠시 뒤 다시 시도해요.")
        #expect(ControlRoomSettingsText.proactiveHold("future_reason") == "지금은 먼저 말 걸기가 보류 중이에요.")
        #expect(ControlRoomSettingsText.proactiveSentToday(2) == "오늘 2번 보냄")
    }

    @Test func clockTimeParsesAndFormatsTwoDigitWallClock() {
        #expect(ProactiveClockTime(text: "00:00") == ProactiveClockTime(hour: 0, minute: 0))
        #expect(ProactiveClockTime(text: "23:59") == ProactiveClockTime(hour: 23, minute: 59))
        #expect(ProactiveClockTime(text: "08:05")?.text == "08:05")
        #expect(ProactiveClockTime(hour: 7, minute: 5)?.text == "07:05")
        for bad in ["24:00", "12:60", "9:00", "09:5", "0900", "09:00:00", "", "aa:bb", "-1:00", "+1:00", "١٢:٠٠", " 9:00"] {
            #expect(ProactiveClockTime(text: bad) == nil, "\(bad)")
        }
        #expect(ProactiveClockTime(hour: 24, minute: 0) == nil)
        #expect(ProactiveClockTime(hour: 0, minute: -1) == nil)
        #expect(ProactiveClockTime.minuteChoices(including: 0).count == 12)
        #expect(ProactiveClockTime.minuteChoices(including: 7) == [0, 5, 7, 10, 15, 20, 25, 30, 35, 40, 45, 50, 55])
    }

    // MARK: 오래된 대역·실제 어댑터

    @Test func legacyAPIUsesDefaultImplementation() async {
        let model = ControlRoomSettingsModel(api: LegacyProactiveAPI(), confirmation: MockConfirmation())
        await model.loadProactive()
        #expect(model.proactive == nil)
        #expect(model.proactiveMessage == "이 앱은 아직 관제실 설정을 서버에 연결하지 않았어요.")
        await model.setProactiveEnabled(false)
        #expect(model.proactive == nil && !model.proactiveBusy)
    }

    @Test func adapterSendsChangedKeyAndMapsConflict() async throws {
        let initial = #"{"revision":2,"enabled":true,"daily_limit":3,"quiet_start":"22:00","quiet_end":"08:00","sent_today":1,"hold":"retry_wait"}"#
        let saved = #"{"revision":3,"enabled":true,"daily_limit":5,"quiet_start":"22:00","quiet_end":"08:00","sent_today":1,"hold":null}"#
        let conflict = #"{"error":{"code":"revision_conflict","message":"변경됨","details":{"revision":5}}}"#
        let current = #"{"revision":5,"enabled":false,"daily_limit":5,"quiet_start":"21:00","quiet_end":"08:00","sent_today":1,"hold":null}"#
        let transport = ProactiveTransport([(200, initial), (200, saved), (409, conflict), (200, current)])
        let client = PluginClient(baseURL: PetScriptedServer.baseURL,
            credential: .sessionCookie("hermes_session_at=\(PetScriptedServer.token)"), transport: transport)
        let model = ControlRoomSettingsModel(
            api: PluginSettingsAPI(plugin: { client }, hermesStatus: { nil }), confirmation: MockConfirmation())

        await model.loadProactive()
        #expect(model.proactive?.hold == "retry_wait" && model.proactive?.sentToday == 1)
        await model.setProactiveDailyLimit(5)
        #expect(model.proactive?.revision == 3 && model.proactive?.hold == nil)
        await model.setProactiveQuietStart(try #require(ProactiveClockTime(hour: 21, minute: 0)))
        #expect(model.proactive?.revision == 5 && model.proactive?.enabled == false && model.proactive?.quietStart == "21:00")
        #expect(model.proactiveMessage == ControlRoomSettingsText.proactiveConflict)

        let requests = await transport.requests
        #expect(requests.map(\.httpMethod) == ["GET", "PUT", "PUT", "GET"])
        #expect(requests.allSatisfy { $0.url?.path.hasSuffix("/head/proactive") == true })
        let expected = [#"{"revision":2,"daily_limit":5}"#, #"{"revision":3,"quiet_start":"21:00"}"#]
        for (request, body) in zip(requests.dropFirst(), expected) {
            let actual = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? NSDictionary
            let wanted = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? NSDictionary
            #expect(actual == wanted)
        }
    }
}

private actor ProactiveTransport: HTTPTransport {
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

/// 먼저 말 걸기를 모르는 오래된 대역. 필수 함수만 두고 관제실·먼저 말 걸기는 기본 구현에 기댄다.
private struct LegacyProactiveAPI: SettingsServerAPI {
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
        ServerStatusInfo(hermesVersion: "1", contractVersion: "1", loginMode: "gate")
    }
}
