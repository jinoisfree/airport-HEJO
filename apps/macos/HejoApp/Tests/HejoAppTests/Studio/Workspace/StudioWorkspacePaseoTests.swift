import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// Paseo 작업(runtime paseo): 채팅 줄 만들기, 흐름 카드 조작 경계, 격리 UI 숨김, 주기 확인.
@MainActor
struct StudioWorkspacePaseoTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem

    private func make(_ fake: FakeStudioSessionClient, jobs: [StudioDevJob]) async -> (StudioWorkspaceModel, StudioIDs) {
        await fake.setJobs(jobs)
        let ids = StudioIDs()
        let model = StudioWorkspaceModel(client: fake, makeID: { ids.next() })
        model.agents = F.agents
        await model.configure(developer: "dev", server: "server-1")
        return (model, ids)
    }

    // MARK: 채팅 줄

    @Test func messagesUseFullTextAndFallBackToSummary() {
        let rows = StudioWorkspaceModel.paseoRows([
            Item(seq: 1, kind: "user_message", actor: "user", summary: "짧은 요약", text: "전문 **굵게**\n둘째 줄"),
            Item(seq: 2, kind: "assistant_message", actor: "parent", summary: "요약만 있는 답"),
            Item(seq: 3, kind: "assistant_message", actor: "parent", summary: "요약", text: "   "),
            Item(seq: 4, kind: "assistant_message", actor: "child", summary: "", text: nil)
        ])
        #expect(rows == [
            .message(seq: 1, actor: "user", text: "전문 **굵게**\n둘째 줄"),
            .message(seq: 2, actor: "parent", text: "요약만 있는 답"),
            .message(seq: 3, actor: "parent", text: "요약")
        ])
    }

    /// 출처(origin, U13): Paseo 앱 지시는 라벨 단 말풍선, 플러그인 자동 지시는 접힌 줄, hejo·null은 그대로 전문 말풍선.
    @Test func userMessagesSplitByOrigin() {
        let rows = StudioWorkspaceModel.paseoRows([
            Item(seq: 1, kind: "user_message", actor: "user", summary: "요약", text: "엑셀 도구를 만들어 줘", origin: "hejo"),
            Item(seq: 2, kind: "user_message", actor: "user", summary: "요약", text: "자동 지시 첫 줄\n긴 둘째 줄", origin: "workflow"),
            Item(seq: 3, kind: "user_message", actor: "user", summary: "요약", text: "시트 이름도 보여 줘", origin: "paseo"),
            Item(seq: 4, kind: "user_message", actor: "user", summary: "이전 서버", text: nil, origin: nil),
            Item(seq: 5, kind: "assistant_message", actor: "parent", summary: "답", text: "보여 줄게요", origin: nil)
        ])
        #expect(rows == [
            .message(seq: 1, actor: "user", text: "엑셀 도구를 만들어 줘"),
            .instruction(seq: 2, text: "자동 지시 첫 줄\n긴 둘째 줄"),
            .fromPaseoApp(seq: 3, text: "시트 이름도 보여 줘"),
            .message(seq: 4, actor: "user", text: "이전 서버"),
            .message(seq: 5, actor: "parent", text: "보여 줄게요")
        ])
        #expect(rows[1].id == 2 && rows[2].id == 3)
        #expect(rows[1].signature != StudioChatRow.instruction(seq: 2, text: "자동 지시 첫 줄").signature)  // 자라면 자동 내림
        #expect(StudioPaseoMessage.paseoAppLabel == "Paseo 앱에서")
    }

    @Test func toolCallsGroupAndMergeByCallID() {
        let rows = StudioWorkspaceModel.paseoRows([
            Item(seq: 1, kind: "reasoning", actor: "parent", summary: "생각 요약", text: "생각 전문"),
            Item(seq: 2, kind: "tool_call", actor: "parent", summary: "Read", callID: "c1", status: "running"),
            Item(seq: 3, kind: "tool_call", actor: "child", summary: "Bash", callID: "c2", status: "failed"),
            Item(seq: 4, kind: "tool_call", actor: "parent", summary: "Read", callID: "c1", status: "completed"),
            Item(seq: 5, kind: "assistant_message", actor: "parent", summary: "끝", text: "끝"),
            Item(seq: 6, kind: "tool_call", actor: "parent", summary: "Edit", callID: "c3", status: nil)
        ])
        #expect(rows.count == 4)
        #expect(rows[0] == .reasoning(seq: 1, text: "생각 전문"))
        guard case .tools(let seq, let lines) = rows[1] else { Issue.record("도구 묶음 없음"); return }
        #expect(seq == 2)
        #expect(lines.map(\.name) == ["Read", "Bash"])
        #expect(lines.map(\.statusText) == ["완료", "실패"])
        #expect(lines.map(\.child) == [false, true])
        guard case .tools(_, let later) = rows[3] else { Issue.record("뒤 도구 묶음 없음"); return }
        #expect(later.map(\.name) == ["Edit"] && later[0].statusText.isEmpty)
    }

    @Test func cardsAndEventsAreKeptUnknownKindsDropped() {
        let rows = StudioWorkspaceModel.paseoRows([
            Item(seq: 1, kind: "card", actor: "parent", summary: "mode-picker", card: F.card("mode-picker")),
            Item(seq: 2, kind: "card", actor: "parent", summary: "card", card: nil),
            Item(seq: 3, kind: "compaction", actor: "parent", summary: "compaction manual", status: "completed"),
            Item(seq: 4, kind: "error", actor: "parent", summary: "모델 오류"),
            Item(seq: 5, kind: "notification", actor: "parent", summary: "알림"),
            Item(seq: 6, kind: "todo", actor: "parent", summary: "todo 1/3"),
            Item(seq: 7, kind: "mystery", actor: "parent", summary: "mystery")
        ])
        #expect(rows == [
            .card(seq: 1, F.card("mode-picker")),
            .event(seq: 3, kind: "compaction", text: "대화 압축 · 완료"),
            .event(seq: 4, kind: "error", text: "모델 오류"),
            .event(seq: 5, kind: "notification", text: "알림"),
            .event(seq: 6, kind: "todo", text: "할 일 1/3")
        ])
    }

    /// 계약 예시 응답을 그대로 읽어 줄을 만든다(메시지 전문·도구 한 줄·시작 카드).
    @Test func contractExampleMapsToChatRows() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 { url.deleteLastPathComponent() }
        let data = try Data(contentsOf: url.appendingPathComponent("docs/api-examples/plugin/studio-jobs-post-status-flow.json"))
        struct Example: Decodable { let response: StudioDevStatus }
        let status = try JSONDecoder().decode(Example.self, from: data).response
        #expect(status.job.isPaseo && status.job.flow != nil)
        let rows = StudioWorkspaceModel.paseoRows(status.timeline)
        #expect(rows.count == 4)
        if case .message(_, "user", let text) = rows[0] { #expect(text == "엑셀 파일을 분석하는 도구를 만들어 줘") } else { Issue.record("\(rows)") }
        if case .tools(_, let lines) = rows[1] { #expect(lines.map(\.name) == ["Read"]) } else { Issue.record("\(rows)") }
        if case .card(_, let card) = rows[3] { #expect(card.kind == "mode-picker") } else { Issue.record("\(rows)") }
    }

    @Test func pollingFollowsLiveFlowAndQuestions() {
        #expect(StudioWorkspaceModel.needsPolling(F.paseo("p", flow: F.flowObject(status: "active"))))
        #expect(StudioWorkspaceModel.needsPolling(F.paseo("p", flow: F.flowObject(status: "needs_input"))))
        #expect(!StudioWorkspaceModel.needsPolling(F.paseo("p", flow: F.flowObject(status: "completed"))))
        #expect(!StudioWorkspaceModel.needsPolling(F.paseo("p", flow: nil)))
        #expect(StudioWorkspaceModel.needsPolling(F.paseo("p", flow: nil, questions: [F.question()])))
        #expect(StudioWorkspaceModel.needsPolling(F.paseo("p", busy: true, flow: nil)))
        #expect(!StudioWorkspaceModel.needsPolling(F.job("i")))
    }

    // MARK: 격리 UI 숨김

    @Test func paseoHidesScopeAndAccessButIsolatedKeepsThem() async {
        let fake = FakeStudioSessionClient()
        let (model, _) = await make(fake, jobs: [F.paseo("p"), F.job("i", access: "approve", scope: F.proposed())])
        #expect(model.selectedID == "p")
        #expect(model.paseoJob?.jobID == "p")
        #expect(model.scopeDisplay == nil)
        #expect(model.selectedAccess == nil)
        #expect(model.accessBlocker == StudioWorkspaceModel.paseoAccessNote)
        let bindings = model.paseoComposerBindings(open: { _ in })
        #expect(bindings.permission == StudioWorkspaceModel.paseoPermissionLabel)
        #expect(bindings.choosePermission == nil)
        await model.chooseAccess("auto")
        #expect(await fake.count("access") == 0)

        await model.select("i")
        #expect(model.paseoJob == nil)
        #expect(model.scopeDisplay == .proposal(reason: "엑셀 분석 도구와 시험", files: F.proposed().files))
        #expect(model.selectedAccess == "approve")
        #expect(model.accessBlocker == nil)
    }

    // MARK: 흐름 조작

    @Test func flowSendsRevisionAndFreshIDThenUpdatesJob() async throws {
        let fake = FakeStudioSessionClient()
        let (model, _) = await make(fake, jobs: [F.paseo("p", revision: 3)])
        await fake.script("flow", .success(F.paseo("p", revision: 4, flow: F.flowObject(detail: "단독으로 진행 중"))))
        await fake.scriptFlowResult(F.flowResult(ok: true, detail: "시작했습니다."))
        let input: [String: JSONValue] = ["method": .string("solo"), "placement": .string("wait")]
        let result = await model.flow("begin_development", input: input)
        #expect(result?.ok == true && result?.detail == "시작했습니다.")
        let call = try #require(await fake.calls.first { $0.command == "flow" })
        #expect(call.requestID == "rid-1" && call.revision == 3 && call.jobID == "p")
        #expect(call.action == "begin_development" && call.input == input)
        #expect(model.selectedJob?.revision == 4)
        #expect(model.selectedJob?.flow?.detail == "단독으로 진행 중")
        #expect(model.error == nil)
        #expect(await fake.calls.last?.command == "status")      // 응답 뒤 상태를 다시 받는다

        // 다음 조작은 새 request_id와 새 revision이다.
        await fake.script("flow", .success(F.paseo("p", revision: 5)))
        _ = await model.flow("control", input: ["action": .string("pause")])
        let second = try #require(await fake.calls.last { $0.command == "flow" })
        #expect(second.requestID != "rid-1" && second.revision == 4)
    }

    @Test func flowRejectedResultIsShown() async {
        let fake = FakeStudioSessionClient()
        let (model, _) = await make(fake, jobs: [F.paseo("p")])
        await fake.script("flow", .success(F.paseo("p", revision: 1)))
        await fake.scriptFlowResult(F.flowResult(ok: false, detail: "지금은 시작할 수 없습니다."))
        let result = await model.flow("select_mode", input: ["mode": .string("brainstorm")])
        #expect(result?.ok == false)
        #expect(model.error == "지금은 시작할 수 없습니다.")
    }

    @Test func flowFailureSurfacesErrorWithoutRetry() async {
        let fake = FakeStudioSessionClient()
        let (model, _) = await make(fake, jobs: [F.paseo("p")])
        await fake.script("flow", .failure(F.refused))
        let result = await model.flow("select_mode", input: ["mode": .string("brainstorm")])
        #expect(result == nil)
        #expect(model.error == StudioWorkspaceModel.message(F.refused))
        #expect(await fake.count("flow") == 1)
        #expect(!model.inFlight.contains("p"))
    }

    @Test func lostFlowReusesRequestIDOnlyWhenUserPressesAgain() async throws {
        let fake = FakeStudioSessionClient()
        let (model, _) = await make(fake, jobs: [F.paseo("p")])
        await fake.script("flow", .failure(F.lost))
        let input: [String: JSONValue] = ["mode": .string("brainstorm")]
        _ = await model.flow("select_mode", input: input)
        #expect(await fake.count("flow") == 1)                  // 스스로 다시 보내지 않는다
        await model.tick()
        #expect(await fake.count("flow") == 1)
        await fake.script("flow", .success(F.paseo("p", revision: 1)))
        _ = await model.flow("select_mode", input: input)       // 사용자가 다시 누르면 같은 요청으로 확인한다
        let ids = await fake.calls.filter { $0.command == "flow" }.map(\.requestID)
        #expect(ids.count == 2 && ids[0] == ids[1])
    }

    @Test func flowBlockedWithoutCapabilityOrForIsolatedJob() async {
        let fake = FakeStudioSessionClient()
        let (model, _) = await make(fake, jobs: [F.paseo("p", capabilities: ["status", "message"]), F.job("i")])
        #expect(await model.flow("select_mode", input: [:]) == nil)
        #expect(model.error != nil)
        #expect(await model.answer(questionID: "q", answers: nil, actionID: "allow") == false)
        await model.select("i")
        #expect(await model.flow("select_mode", input: [:]) == nil)
        #expect(await model.flowOptions(what: "models", provider: "claude") == nil)
        let sent = await fake.calls.map(\.command).filter { ["flow", "question", "flow_options"].contains($0) }
        #expect(sent.isEmpty)
    }

    @Test func flowOptionsAreReadOnly() async throws {
        let fake = FakeStudioSessionClient()
        let (model, _) = await make(fake, jobs: [F.paseo("p")])
        let options = try JSONDecoder().decode(StudioDevFlowOptions.self, from: Data(#"{"models":[],"error":null}"#.utf8))
        await fake.scriptOptions(.success(options))
        #expect(await model.flowOptions(what: "models", provider: "codex") == options)
        let call = try #require(await fake.calls.first { $0.command == "flow_options" })
        #expect(call.what == "models" && call.provider == "codex" && call.requestID == nil)
        await fake.scriptOptions(.failure(F.refused))
        #expect(await model.flowOptions(what: "review_options", provider: nil) == nil)
        #expect(model.error == StudioWorkspaceModel.message(F.refused))
    }

    /// 기본값을 읽지 못해도 카드로 시작할 수 있으므로 화면 오류로 올리지 않는다.
    @Test func startDefaultsFailureIsNotAScreenError() async {
        let fake = FakeStudioSessionClient()
        let (model, _) = await make(fake, jobs: [F.paseo("p")])
        #expect(await model.startDefaults() == nil && model.error == nil)
        await fake.setDefaults(FlowFixture.defaults("parallel"))
        #expect(await model.startDefaults() == FlowFixture.defaults("parallel"))
    }

    /// 시작 카드는 값만 읽는다. 모델 목록(choices)은 서버가 몇 초 걸려 읽는 것이라 청하지 않는다.
    @Test func startDefaultsAskTheServerForValuesOnly() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let plugin = try #require(h.model.pluginClient)
        let example = try ConsentFixtures.example("studio-defaults-get-ok")
        h.server.plugin("GET", "/studio/defaults", .ok(try ConsentFixtures.text(example.response)))
        let model = StudioWorkspaceModel(client: SettingsStudioSessionClient(resolve: { plugin }))
        #expect(await model.startDefaults() == FlowFixture.defaults("parallel"))
        #expect(h.server.sent("GET", "/studio/defaults").map(\.query) == [[:]])
    }

    @Test func answerSendsOneKindAndUpdatesJob() async throws {
        let fake = FakeStudioSessionClient()
        let (model, _) = await make(fake, jobs: [F.paseo("p", revision: 2, questions: [F.question()])])
        #expect(model.paseoJob?.questions.count == 1)
        // 둘 다 없거나 둘 다 있으면 보내지 않는다.
        #expect(await model.answer(questionID: "q-1", answers: nil, actionID: nil) == false)
        #expect(await model.answer(questionID: "q-1", answers: ["a": "b"], actionID: "allow") == false)
        #expect(await fake.count("question") == 0)

        await fake.script("question", .success(F.paseo("p", revision: 3)))
        let ok = await model.answer(questionID: "q-1", answers: ["어느 시트를 분석할까요?": "첫 시트"], actionID: nil)
        #expect(ok)
        let call = try #require(await fake.calls.first { $0.command == "question" })
        #expect(call.revision == 2 && call.questionID == "q-1" && call.actionID == nil)
        #expect(call.answers == ["어느 시트를 분석할까요?": "첫 시트"])
        #expect(model.selectedJob?.revision == 3)
        #expect(model.paseoJob?.questions.isEmpty == true)

        await fake.script("question", .failure(F.conflict))
        #expect(await model.answer(questionID: "q-2", answers: nil, actionID: "allow") == false)
        #expect(model.error == StudioWorkspaceModel.message(F.conflict))
        #expect(await fake.count("question") == 2)
    }

    @Test func pushCardOpensSameReviewAsTopButton() async {
        let fake = FakeStudioSessionClient()
        let (model, _) = await make(fake, jobs: [F.paseo("p", capabilities: ["status"]), F.paseo("q")])
        model.openPushReview()
        #expect(model.reviewing == nil)
        #expect(model.error == model.pushBlocker && model.error != nil)
        await model.select("q")
        model.openPushReview()
        #expect(model.reviewing?.jobID == "q")
        #expect(await fake.calls.allSatisfy { $0.command == "list" || $0.command == "status" })   // 검토만 열고 보내지 않는다
    }

    /// 보관되지 않은 작업의 capabilities에 archive가 없으면 푸시를 보내는 중이거나 결과를 확인하는 중이다.
    @Test func jobWithoutArchiveShowsPushResultIsBeingChecked() async {
        let note = "푸시 결과를 확인하고 있어요. 1분마다 확인해 알려 드려요"
        let (model, _) = await make(FakeStudioSessionClient(), jobs: [F.workspaceJob("sent", capabilities: ["status"]), F.workspaceJob("ready")])
        #expect(model.selectedID == "sent")
        #expect(model.notice == note && model.pushBlocker == note)
        model.openPushReview()
        #expect(model.reviewing == nil)
        await model.select("ready")
        #expect(model.notice == nil && model.pushBlocker == nil)
        model.openPushReview()
        #expect(model.reviewing?.jobID == "ready")
    }
}
