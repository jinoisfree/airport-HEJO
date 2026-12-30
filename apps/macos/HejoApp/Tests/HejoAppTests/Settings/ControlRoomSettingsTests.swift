// 설정 > 관제실, 직원 탭 '관제탑 관리'·'고용 템플릿', 펫 탭 '관제실 칸'. 모의 서버(FakeSettingsAPI)로 나간 요청과 화면 값을 단정한다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
@Suite(.serialized) struct ControlRoomSettingsTests {
    private func fixture() -> (FakeSettingsAPI, MockConfirmation, ControlRoomSettingsModel) {
        let api = FakeSettingsAPI(configs: [
            "default": FakeSettingsAPI.sampleConfig(), "writer": FakeSettingsAPI.sampleConfig(),
            "blank": FakeSettingsAPI.sampleConfig(), "keeper": FakeSettingsAPI.sampleConfig(),
        ])
        let confirmation = MockConfirmation()
        let model = ControlRoomSettingsModel(api: api, confirmation: confirmation)
        model.makeRequestID = { "req-1" }
        return (api, confirmation, model)
    }

    @Test func macPreviewSettingUsesServerAndFailsClosed() async {
        let (api, _, model) = fixture()
        await model.updateMacPreview()
        #expect(model.macPreviewEnabled == true)
        await model.updateMacPreview(false)
        let reopened = ControlRoomSettingsModel(api: api, confirmation: MockConfirmation())
        await reopened.updateMacPreview()
        #expect(reopened.macPreviewEnabled == false)
        api.macPreviewFailure = .failed(message: "저장 실패")
        await reopened.updateMacPreview(true)
        #expect(reopened.macPreviewEnabled == nil && reopened.macPreviewMessage != nil)
        #expect(!reopened.macPreviewBusy)
        #expect(api.requests(containing: "/head/mac-preview") == [
            "get /head/mac-preview", "set /head/mac-preview false", "get /head/mac-preview", "set /head/mac-preview true"
        ])
        #expect(SettingsSearch.results(for: "미니 모니터").first == .macPreview)
    }

    @Test func ratingFeedbackIsGlobalAndUsesTheServerValue() async {
        let (api, _, model) = fixture()
        await model.loadRatingFeedback()
        #expect(model.ratingFeedback == true)
        await model.setRatingFeedback(enabled: false)
        #expect(model.ratingFeedback == false)
        let reopened = ControlRoomSettingsModel(api: api, confirmation: MockConfirmation())
        await reopened.loadRatingFeedback()
        #expect(reopened.ratingFeedback == false)
        await reopened.setRatingFeedback(enabled: false)
        await reopened.setRatingFeedback(enabled: true)
        #expect(reopened.ratingFeedback == true)
        #expect(api.requests(containing: "/ratings/feedback") == [
            "GET /ratings/feedback", "PUT /ratings/feedback {enabled=false}",
            "GET /ratings/feedback", "PUT /ratings/feedback {enabled=true}"
        ])
    }

    @Test func ratingFeedbackFailureDoesNotInventAServerValue() async {
        let (api, _, model) = fixture()
        api.ratingFeedbackFailure = .failed(message: "연결 실패")
        await model.loadRatingFeedback()
        #expect(model.ratingFeedback == nil)
        #expect(model.ratingFeedbackMessage == "연결 실패")
        api.ratingFeedbackFailure = nil
        api.ratingFeedbackState = false
        await model.loadRatingFeedback()
        #expect(model.ratingFeedbackMessage == nil)
        api.ratingFeedbackFailure = .failed(message: "저장 실패")
        await model.setRatingFeedback(enabled: true)
        #expect(model.ratingFeedback == false)
        #expect(model.ratingFeedbackMessage == "저장 실패")
        #expect(!model.ratingFeedbackBusy)
    }

    // MARK: 헤드 지정·해제

    @Test func assignAndReleaseHeadSendsRevisionAndKeepsMemoryNote() async throws {
        let (api, confirmation, model) = fixture()
        await model.load()
        #expect(model.head?.isAssigned == false)
        #expect(model.headCandidates.first?.profile == "", "미지정이면 맨 앞에 '지정 안 함'")
        #expect(model.headCandidates.map(\.profile).contains("default"))

        await model.assignHead("default")
        #expect(api.requests(containing: "PUT /head {").last == "PUT /head {profile=default, revision=0}")
        #expect(model.head?.profile == "default" && model.head?.revision == 1)
        #expect(model.headMessage == nil)
        // 지정 뒤 관리 범위를 다시 읽어 헤드 표시가 바뀐다.
        #expect(model.scopeRow("default")?.head == true)
        #expect(!model.headCandidates.contains { $0.profile.isEmpty })

        // 해제는 확인을 거친다. 거절하면 아무것도 보내지 않는다.
        confirmation.answers = [false]
        await model.releaseHead()
        #expect(confirmation.asked.last?.title == ControlRoomSettingsText.releaseTitle)
        #expect(confirmation.asked.last?.message == ControlRoomSettingsText.releaseNote)
        #expect(ControlRoomSettingsText.releaseNote.contains("기억") && ControlRoomSettingsText.releaseNote.contains("관제실"))
        #expect(api.requests(containing: "PUT /head {").count == 1)
        #expect(model.head?.profile == "default")

        confirmation.answers = [true]
        await model.releaseHead()
        #expect(api.requests(containing: "PUT /head {").last == "PUT /head {profile=, revision=1}")
        #expect(model.head?.isAssigned == false && model.head?.revision == 2)
        // 해제해도 관제실 id는 남는다(서버 값 그대로).
        #expect(model.head?.projectID == "p_head")
    }

    @Test func failedAssignmentKeepsErrorAfterRefreshingHead() async {
        let (api, _, model) = fixture()
        await model.loadHead()
        api.headWriteFailure = .failed(message: "지정 실패")
        api.headState.profile = "default"
        await model.assignHead("writer")
        #expect(model.head?.profile == "default")
        #expect(model.headMessage == "지정 실패")
        #expect(!model.busy)

        api.headWriteFailure = nil
        await model.assignHead("writer")
        #expect(model.head?.profile == "writer" && model.headMessage == nil)
    }

    @Test func revisionConflictRereadsHeadAndExplains() async throws {
        let (api, _, model) = fixture()
        await model.load()
        api.bumpRevisionBeforeNextPut = true
        await model.assignHead("writer")
        #expect(api.requests(containing: "PUT /head {").last == "PUT /head {profile=writer, revision=0}")
        // 409 뒤 다시 읽어 지금 값(다른 곳이 바꾼 값)을 보이고 안내한다. 지정은 그대로.
        #expect(api.requests(containing: "GET /head").filter { $0 == "GET /head" }.count == 2)
        #expect(model.head?.profile == "elsewhere" && model.head?.revision == 1)
        #expect(model.headMessage == ControlRoomSettingsText.revisionConflict)
        // 다시 고르면 새 판으로 보낸다.
        await model.assignHead("writer")
        #expect(api.requests(containing: "PUT /head {").last == "PUT /head {profile=writer, revision=1}")
        #expect(model.head?.profile == "writer" && model.headMessage == nil)
    }

    @Test func headStatusTextsAndUnknownValues() throws {
        #expect(ControlRoomSettingsText.tool("ready").contains("켜짐"))
        #expect(ControlRoomSettingsText.tool("unsupported").contains("헤드 도구가 없어요"))
        #expect(ControlRoomSettingsText.tool("odd") == "헤드 도구: odd")
        #expect(ControlRoomSettingsText.pauseReason("rate_limit").contains("요율 제한"))
        #expect(ControlRoomSettingsText.pauseReason("memory_profile_missing").contains("정리 담당"))
        #expect(ControlRoomSettingsText.pauseReason("hermes_unavailable").contains("Hermes에 연결되지 않아"))
        #expect(ControlRoomSettingsText.pauseReason("new_code") == "new_code")
        #expect(ControlRoomSettingsText.time(nil) == "아직 없어요")
        #expect(ControlRoomSettingsText.time("어제") == "어제")
        let seoul = try #require(TimeZone(identifier: "Asia/Seoul"))
        #expect(ControlRoomSettingsText.time("2026-12-16T01:02:03Z", timeZone: seoul) == "12월 16일 10:02")
        #expect(ControlRoomSettingsText.time("2026-12-16T01:02:03.250Z", timeZone: seoul) == "12월 16일 10:02")

        let memory = HeadMemoryStatus(items: 129, queued: 2, failed: 1, gen: 3, paused: true, pauseReason: "rate_limit")
        let rows = ControlRoomSettingsText.statusRows(memory)
        #expect(rows.map(\.label) == ["기억", "대기", "실패", "마지막 정리", "마지막 정리 시간", "정리 방식 세대", "일시 정지"])
        #expect(rows.map(\.value).prefix(3) == ["129건", "2건", "1건"])
        #expect(rows[5].value == "3")
        #expect(rows[6].value == ControlRoomSettingsText.pauseReason("rate_limit"))
        let running = ControlRoomSettingsText.statusRows(HeadMemoryStatus(items: 0, queued: 0, failed: 0, gen: 1, paused: false))
        #expect(running.last?.value == "아니요")
        let fallback = HeadMemoryStatus(items: 0, queued: 0, failed: 0, gen: 1, paused: false,
                                        fallbackReason: "internal_profile_unavailable")
        #expect(ControlRoomSettingsText.statusRows(fallback).last?.value.contains("헤드가 별도 세션") == true)
    }

    // MARK: 정리 담당

    @Test func memoryProfileConfirmsAndExplainsRoleConflict() async throws {
        let (api, confirmation, model) = fixture()
        api.headState.profile = "default"
        api.members = ["writer"]
        await model.load()
        #expect(model.memoryProfileCandidates.first == ControlRoomCandidate(profile: "", title: "자동 (hejo-memory)"))
        #expect(!model.memoryProfileCandidates.contains { $0.profile == "default" }, "헤드는 정리 담당 후보가 아니다")

        // 프로젝트 구성원을 고르면 409 role_conflict → 한국어 안내, 지정은 그대로.
        confirmation.answers = [true]
        await model.setMemoryProfile("writer")
        #expect(api.requests(containing: "PUT /head {").last == "PUT /head {profile=default, revision=0, memory_profile=writer}")
        #expect(model.memoryProfileMessage == ControlRoomSettingsText.roleConflict("member", target: "기억 정리 담당으로"))
        #expect(model.memoryProfileMessage?.contains("프로젝트 구성원") == true)
        #expect(model.head?.memoryProfile == "")

        // 거절하면 보내지 않는다.
        confirmation.answers = [false]
        await model.setMemoryProfile("keeper")
        #expect(api.requests(containing: "memory_profile=keeper").isEmpty)

        confirmation.answers = [true]
        await model.setMemoryProfile("keeper")
        #expect(model.head?.memoryProfile == "keeper" && model.memoryProfileMessage == nil)
        // 정리 담당은 내부 프로필이라 직원 목록에서 빠지지만 후보에는 지금 값으로 남는다.
        #expect(!model.agents.contains { $0.profile == "keeper" })
        #expect(model.memoryProfileCandidates.contains { $0.profile == "keeper" })

        // 자동으로 돌리기는 확인 없이 빈 값으로 보낸다.
        let asked = confirmation.asked.count
        await model.setMemoryProfile("")
        #expect(confirmation.asked.count == asked)
        #expect(api.requests(containing: "PUT /head {").last?.hasSuffix("memory_profile=}") == true)
        #expect(model.head?.memoryProfile == "")
    }

    @Test func roleConflictWhenAssigningHireTemplateAsHead() async throws {
        let (api, _, model) = fixture()
        api.hireTemplateState = "blank"
        await model.load()
        // 고용 템플릿은 목록에 없지만, 다른 곳에서 이름을 넘겼다고 치고 보낸다.
        await model.assignHead("blank")
        #expect(model.headMessage == ControlRoomSettingsText.roleConflict("hire_template", target: "헤드로"))
        #expect(model.headMessage?.contains("고용 템플릿") == true)
        #expect(model.head?.isAssigned == false)
        #expect(ControlRoomSettingsText.roleName("someday_role") == "someday_role")
    }

    // MARK: 직원별 헤드 관리

    @Test func scopeHintDoesNotPromiseACardForHeadSettings() {
        let hint = ControlRoomSettingsText.scopeChatHint
        #expect(hint.contains("헤드가 지정"))
        #expect(hint.contains("헤드에게"))
        #expect(!hint.contains("확인 카드"))
    }

    @Test func turningManagementOffAsksFirstAndHeadCannotBeTurnedOff() async throws {
        let (api, confirmation, model) = fixture()
        api.headState.profile = "default"
        await model.load()
        #expect(model.scope.allSatisfy { $0.managed })

        // 헤드 자신은 끌 수 없다: 확인도 요청도 없다.
        #expect(!(await model.setManaged("default", managed: false)))
        #expect(confirmation.asked.isEmpty)
        #expect(api.requests(containing: "PUT /head/scope").isEmpty)
        #expect(model.scopeMessage == ControlRoomSettingsText.headSelfLocked)

        // 끌 때는 확인을 거친다. 거절하면 보내지 않는다.
        confirmation.answers = [false]
        #expect(!(await model.setManaged("writer", managed: false)))
        #expect(confirmation.asked.last?.title == ControlRoomSettingsText.managedOffTitle("Writer"))
        #expect(confirmation.asked.last?.message
            == "이 직원에게서만 나온 기억이 지워지고 섞인 주제는 다시 정리돼요. 관제탑이 이 직원에게 연결하지 않아요.")
        #expect(api.requests(containing: "PUT /head/scope").isEmpty)
        #expect(model.scopeRow("writer")?.managed == true)

        confirmation.answers = [true]
        #expect(await model.setManaged("writer", managed: false))
        #expect(api.requests(containing: "PUT /head/scope/writer").last == "PUT /head/scope/writer {managed=false}")
        #expect(model.scopeRow("writer")?.managed == false && model.scopeMessage == nil)

        // 다시 켤 때는 묻지 않는다.
        let asked = confirmation.asked.count
        #expect(await model.setManaged("writer", managed: true))
        #expect(confirmation.asked.count == asked)
        #expect(model.scopeRow("writer")?.managed == true)
    }

    @Test func serverHeadScopeConflictIsExplained() async throws {
        let (api, confirmation, model) = fixture()
        await model.load()
        // 화면은 아직 옛 값(헤드 아님)을 보는데, 그 사이 서버(채팅 등)에서 이 직원이 헤드가 됐다.
        api.headState.profile = "writer"
        confirmation.answers = [true]
        #expect(!(await model.setManaged("writer", managed: false)))
        #expect(api.requests(containing: "PUT /head/scope/writer").count == 1)
        #expect(model.scopeMessage == ControlRoomSettingsText.headSelfLocked)
        // 실패 뒤 관리 범위를 다시 읽어 서버 값(헤드, 켬)을 보인다.
        #expect(model.scopeRow("writer")?.head == true && model.scopeRow("writer")?.managed == true)
    }

    // MARK: 기억 다시 만들기

    @Test func rebuildNeedsHeadAndConfirmation() async throws {
        let (api, confirmation, model) = fixture()
        await model.load()
        #expect(!(await model.rebuildMemory()))
        #expect(model.memoryMessage == ControlRoomSettingsText.headNotAssigned)
        #expect(api.requests(containing: "POST /head/memory/rebuild").isEmpty)

        api.headState.profile = "default"
        await model.loadHead()
        confirmation.answers = [false]
        #expect(!(await model.rebuildMemory()))
        #expect(confirmation.asked.last?.title == ControlRoomSettingsText.rebuildTitle)
        #expect(api.requests(containing: "POST /head/memory/rebuild").isEmpty)

        confirmation.answers = [true]
        #expect(await model.rebuildMemory())
        #expect(api.requests(containing: "POST /head/memory/rebuild").last == "POST /head/memory/rebuild {scope=all, request_id=req-1}")
        #expect(model.memoryMessage == ControlRoomSettingsText.rebuildStarted)
        #expect(model.head?.memory.queued == 1)
    }

    // 연결이 끊겨 결과를 모르면 다음 누름에 같은 request_id를 다시 보내고(서버가 같은 작업을 돌려줌), 분명한 답 뒤에는 새 번호.
    @Test func rebuildRetryAfterUnknownOutcomeReusesRequestID() async throws {
        let (api, confirmation, model) = fixture()
        var next = 0
        model.makeRequestID = { next += 1; return "req-\(next)" }
        api.headState.profile = "default"
        await model.loadHead()
        api.rebuildFailures = [.failed(message: "연결이 끊겼어요.")]
        confirmation.answers = [true, true, true]
        #expect(!(await model.rebuildMemory()))
        #expect(await model.rebuildMemory())
        #expect(await model.rebuildMemory())
        #expect(api.requests(containing: "POST /head/memory/rebuild") == [
            "POST /head/memory/rebuild {scope=all, request_id=req-1}",
            "POST /head/memory/rebuild {scope=all, request_id=req-1}",
            "POST /head/memory/rebuild {scope=all, request_id=req-2}",
        ])
        // 서버의 분명한 거절(409) 뒤에는 번호를 버린다.
        api.rebuildFailures = [.conflict(code: "head_not_assigned", message: "헤드가 없습니다.")]
        confirmation.answers = [true, true]
        #expect(!(await model.rebuildMemory()))
        #expect(await model.rebuildMemory())
        #expect(api.requests(containing: "POST /head/memory/rebuild").suffix(2) == [
            "POST /head/memory/rebuild {scope=all, request_id=req-3}",
            "POST /head/memory/rebuild {scope=all, request_id=req-4}",
        ])
    }

    @Test func openHeadMemoryGoesThroughNavigationCallback() {
        let navigation = SettingsNavigation()
        var opened = 0
        navigation.openHeadMemory = { opened += 1 }
        navigation.openHeadMemory()
        #expect(opened == 1)
        // 고용 템플릿 링크는 직원 탭의 그 항목으로 간다.
        navigation.select(.agents, target: .hireTemplate)
        #expect(navigation.selected == .agents && navigation.target == .hireTemplate)
    }

    // MARK: 고용 템플릿

    @Test func hireTemplateSetClearAndErrors() async throws {
        let (api, confirmation, model) = fixture()
        api.headState.profile = "default"
        api.members = ["writer"]
        await model.load()
        await model.loadHireTemplate()
        #expect(model.hireTemplate == "")
        let candidates = model.hireTemplateCandidates(agents: model.agents)
        #expect(candidates.first == ControlRoomCandidate(profile: "", title: "자동 (hejo-hire)"))
        #expect(!candidates.contains { $0.profile == "default" }, "헤드는 고용 템플릿 후보가 아니다")

        // 구성원 → 409 role_conflict 안내, 값은 그대로.
        confirmation.answers = [true]
        #expect(!(await model.setHireTemplate("writer")))
        #expect(api.requests(containing: "PUT /hire-template").last == "PUT /hire-template {profile=writer}")
        #expect(model.hireTemplateMessage == ControlRoomSettingsText.roleConflict("member", target: "고용 템플릿으로"))
        #expect(model.hireTemplate == "")

        // 없는 프로필 → 404 안내.
        confirmation.answers = [true]
        #expect(!(await model.setHireTemplate("ghost")))
        #expect(model.hireTemplateMessage == ControlRoomSettingsText.profileMissing)

        // 확인 거절 → 보내지 않음.
        confirmation.answers = [false]
        #expect(!(await model.setHireTemplate("blank")))
        #expect(api.requests(containing: "{profile=blank}").isEmpty)
        #expect(confirmation.asked.last?.message.contains("직원 목록") == true)

        confirmation.answers = [true]
        #expect(await model.setHireTemplate("blank", displayName: "Blank"))
        #expect(model.hireTemplate == "blank" && model.hireTemplateMessage == nil)
        // 내부 프로필이 되어 직원 목록에서 빠지고, 후보에는 지금 값으로 남는다.
        #expect(!model.agents.contains { $0.profile == "blank" })
        #expect(model.hireTemplateCandidates(agents: model.agents).contains { $0.profile == "blank" })

        // 비우기는 확인 없이 빈 값을 보낸다.
        let asked = confirmation.asked.count
        #expect(await model.setHireTemplate(""))
        #expect(confirmation.asked.count == asked)
        #expect(api.requests(containing: "PUT /hire-template").last == "PUT /hire-template {profile=}")
        #expect(model.hireTemplate == "")
    }

    @Test func adapterMapsHeadConflictCodesWithRole() {
        let role = HejoError.conflict(.other, ServerMessage(
            code: "role_conflict", message: "겹침", details: ["profile": .string("atlas"), "role": .string("member")]))
        #expect(PluginSettingsAPI.map(role) == .conflict(code: "role_conflict", message: "겹침", role: "member"))
        let revision = HejoError.conflict(.other, ServerMessage(code: "revision_conflict", message: "판", details: ["revision": .number(4)]))
        #expect(PluginSettingsAPI.map(revision) == .conflict(code: "revision_conflict", message: "판", role: nil))
        let missing = HejoError.notFound(.profile, ServerMessage(code: "profile_not_found"))
        #expect(PluginSettingsAPI.map(missing) == .profileNotFound)
        // 모르는 409는 예전처럼 글로만.
        let other = HejoError.conflict(.other, ServerMessage(code: "something_else", message: "x"))
        #expect(PluginSettingsAPI.map(other) == .failed(message: other.description))
    }

    // MARK: 관제실 칸(펫 탭)

    @Test func controlRoomBoxPreferencesAreSavedAndAnnounced() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let center = NotificationCenter()
        let store = SettingsStore(defaults: defaults, center: center)
        let log = AnnouncedKeys()
        let token = center.addObserver(forName: .hejoSettingsDidChange, object: nil, queue: nil) { note in
            if let key = note.userInfo?["key"] as? String { log.append(key) }
        }
        defer { center.removeObserver(token) }
        let model = ControlRoomBoxSettingsModel(store: store)
        #expect(model.visible && model.clickTarget == .chat, "기본은 보이고 누르면 관제실 대화")

        model.setVisible(false)
        model.setClickTarget(.memory)
        let saved = ControlRoomPreferences(defaults: defaults)
        #expect(!saved.visible && saved.clickTarget == .memory)
        #expect(log.keys == [ControlRoomPreferences.visibleKey, ControlRoomPreferences.clickTargetKey])
        // 다시 열어도 같은 값.
        let reopened = ControlRoomBoxSettingsModel(store: store)
        #expect(!reopened.visible && reopened.clickTarget == .memory)
        // 인증 정보 같은 값은 두지 않는다(키 두 개만).
        let stored = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("hejo.controlRoom.") }
        #expect(Set(stored) == [ControlRoomPreferences.visibleKey, ControlRoomPreferences.clickTargetKey])
    }

    @Test func contextWiresControlRoomModels() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        await context.controlRoom.load()
        #expect(context.controlRoom.head?.isAssigned == false)
        #expect(context.controlRoom.scope.map(\.profile) == ["writer"])
        context.controlRoomBox.setVisible(false)
        #expect(!ControlRoomPreferences(defaults: defaults).visible)
    }

    /// 관제실 경로를 모르는 서버 어댑터(옛 모의 서버 등)는 기본 안전판의 안내를 보인다.
    @Test func apiWithoutHeadSupportShowsNotice() async {
        let model = ControlRoomSettingsModel(api: LegacySettingsAPI(), confirmation: MockConfirmation())
        await model.load()
        await model.loadHireTemplate()
        #expect(model.head == nil)
        #expect(model.headMessage == "이 앱은 아직 관제실 설정을 서버에 연결하지 않았어요.")
        #expect(model.hireTemplate == nil && model.hireTemplateMessage != nil)
    }
}

private final class AnnouncedKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var keys: [String] { lock.withLock { stored } }
    func append(_ key: String) { lock.withLock { stored.append(key) } }
}

private struct LegacySettingsAPI: SettingsServerAPI {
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
