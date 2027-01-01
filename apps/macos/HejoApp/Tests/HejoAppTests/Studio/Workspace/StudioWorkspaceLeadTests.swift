import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 주의 알림 기록용 대역. 실제 알림 센터를 쓰지 않는다.
@MainActor
final class RecordingAttentionNotifier: StudioAttentionNotifier {
    private(set) var notices: [StudioAttentionNotice] = []
    func notify(_ notice: StudioAttentionNotice) { notices.append(notice) }
}

/// 개발팀장 작업(mode lead): 만들기 경로, 받는 쪽 칩, 제안, 부여 시트, 팀장 안내, 합친 기록, 주의 알림, 일반 채팅 초안.
@MainActor
struct StudioWorkspaceLeadTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem
    static let ready = F.readiness("ready", message: "준비됐어요.", guide: nil)

    private func make(_ fake: FakeStudioSessionClient, jobs: [StudioDevJob], lead: StudioDevLead? = F.leadPerson,
                      readiness: StudioDevReadiness? = ready, notifier: RecordingAttentionNotifier? = nil,
                      inbox: StudioDevRoomInbox? = nil) async -> StudioWorkspaceModel {
        await fake.setJobs(jobs)
        await fake.setLead(lead)
        await fake.setReadiness(readiness)
        await fake.setListModels([F.modelA])
        let ids = StudioIDs()
        let model = StudioWorkspaceModel(client: fake, makeID: { ids.next() }, notifier: notifier,
                                         inbox: inbox ?? StudioDevRoomInbox())
        model.agents = F.agents
        await model.configure(developer: "dev", server: "server-1")
        return model
    }

    @Test func statusFailureKeepsConversationAndRecoversOnTick() async {
        let fake = FakeStudioSessionClient()
        let job = F.leadJob("L")
        let status = F.status(job, timeline: [(1, "lead_message", "user", "지시")])
        await fake.scriptStatus("L", .failure(F.lost))
        await fake.scriptStatus("L", .success(status))
        await fake.scriptStatus("L", .failure(F.lost))
        await fake.scriptStatus("L", .success(status))
        let model = await make(fake, jobs: [job])
        #expect(model.error == nil)
        #expect(model.changes == nil && model.statusError != nil)
        await model.tick()
        #expect(model.timeline == status.timeline && model.statusError == nil)
        await model.tick()
        #expect(model.timeline == status.timeline && model.statusError != nil)
        await model.tick()
        #expect(model.timeline == status.timeline && model.statusError == nil)
    }

    @Test func reselectAfterFailureOnlyRestoresThatJobsMessages() async {
        let fake = FakeStudioSessionClient()
        let job = F.leadJob("L")
        let status = F.status(job, timeline: [(1, "lead_message", "user", "지시")])
        await fake.scriptStatus("L", .success(status))
        await fake.scriptStatus("L", .failure(HejoError.decoding("test")))
        let model = await make(fake, jobs: [job, F.leadJob("M")])
        await model.select("L")
        await model.select("M")
        #expect(model.timeline.isEmpty && model.statusError == nil)
        await model.select("L")
        #expect(model.timeline == status.timeline)
        #expect(model.statusError?.contains("형식") == true)
    }

    @Test func forbiddenClearsOpenAndRememberedConversation() async {
        let fake = FakeStudioSessionClient()
        let job = F.leadJob("L")
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(1, "lead_message", "user", "이전 글")])))
        await fake.scriptStatus("L", .failure(HejoError.forbidden(ServerMessage())))
        await fake.scriptStatus("L", .failure(F.lost))
        let model = await make(fake, jobs: [job, F.leadJob("M")])
        await model.select("L")
        #expect(model.timeline.count == 1)
        await model.refreshStatus()
        #expect(model.timeline.isEmpty && model.changes == nil && model.statusError != nil)
        await model.select("M")
        await model.select("L")
        #expect(model.timeline.isEmpty && model.statusError != nil)
    }

    @Test(arguments: [HejoError.forbidden(ServerMessage()), .unauthorized(ServerMessage()),
                      .notAMember(profiles: [], ServerMessage()), .notFound(.topic, ServerMessage())])
    func deniedWhileViewingOtherJob(_ denial: HejoError) async {
        let fake = FakeStudioSessionClient()
        let l = F.leadJob("L"), m = F.leadJob("M")
        await fake.scriptStatus("L", .success(F.status(l, timeline: [(1, "lead_message", "user", "이전 글")])))
        await fake.scriptStatus("L", .failure(denial))
        await fake.scriptStatus("L", .failure(F.lost))
        let other = F.status(m, timeline: [(1, "lead_message", "lead", "다른 주제")])
        await fake.scriptStatus("M", .success(other))
        let model = await make(fake, jobs: [l, m])
        await model.select("L")
        let gate = StudioGate()
        await fake.hold("status:L", gate)
        let calls = await fake.count("status")
        let read = Task { await model.refreshStatus() }
        while await fake.count("status") == calls { await Task.yield() }
        await model.select("M")
        await gate.open()
        await read.value
        #expect(model.timeline == other.timeline && model.statusError == nil)
        await model.select("L")
        #expect(model.timeline.isEmpty && model.statusError != nil)
    }

    @Test(arguments: ["server", "developer", "connection"], [true, false])
    func staleReadCannotChangeNewHistory(change: String, denied: Bool) async {
        let fake = FakeStudioSessionClient(), next = FakeStudioSessionClient()
        let job = F.leadJob("L")
        let old = F.status(job, timeline: [(1, "lead_message", "lead", "옛 글")])
        let fresh = F.status(job, timeline: [(2, "lead_message", "lead", "새 글")])
        await fake.scriptStatus("L", .success(old))
        await fake.scriptStatus("L", denied ? .failure(HejoError.forbidden(ServerMessage())) : .success(old))
        let model = await make(fake, jobs: [job])
        let gate = StudioGate()
        await fake.hold("status:L", gate)
        let calls = await fake.count("status")
        let read = Task { await model.refreshStatus() }
        while await fake.count("status") == calls { await Task.yield() }
        let developer = change == "developer" ? "helper" : "dev"
        await next.setJobs([job, F.leadJob("M")], developer: developer)
        await next.setLead(F.leadPerson)
        await next.scriptStatus("L", .success(fresh))
        await next.scriptStatus("L", .failure(F.lost))
        await model.configure(developer: developer, server: change == "server" ? "server-2" : "server-1", client: next)
        await model.select("L")
        #expect(model.timeline == fresh.timeline)
        await gate.open()
        await read.value
        #expect(model.timeline == fresh.timeline)
        await model.select("M")
        await model.select("L")
        #expect(model.timeline == fresh.timeline && model.statusError != nil)
    }

    @Test(arguments: [true, false])
    func reconnectCannotRestorePreviousReader(replaceClient: Bool) async {
        let fake = FakeStudioSessionClient()
        let job = F.leadJob("L"), other = F.leadJob("M")
        await fake.scriptStatus("L", .success(F.status(job, timeline: [(1, "lead_message", "lead", "이전 사용자")])))
        await fake.scriptStatus("L", .failure(F.lost))
        let model = await make(fake, jobs: [job, other])
        await model.select("L")
        #expect(model.timeline.count == 1)
        let next = replaceClient ? FakeStudioSessionClient() : fake
        await next.setJobs([job, other])
        await next.setLead(F.leadPerson)
        await next.reconnect()
        await next.scriptStatus("L", .failure(F.lost))
        if replaceClient {
            await model.configure(developer: "dev", server: "server-1", client: next)
        } else {
            await model.tick()
        }
        #expect(model.timeline.isEmpty)
        await model.select("M")
        await model.select("L")
        #expect(model.timeline.isEmpty)
    }

    // MARK: 만들기 경로와 팀장 안내

    @Test func leadDeveloperCreatesLeadJobThroughNormalCreate() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [])
        #expect(model.lead == F.leadPerson && model.talksToLead)
        #expect(model.leadSetup == .hidden)
        model.newProject()
        model.setBeneficiary("helper")
        model.text = "엑셀 분석 도구를 만들어 줘"
        await fake.script("create", .success(F.leadJob("L")))
        await model.send()
        let call = try #require(await fake.calls.first { $0.command == "create" })
        #expect(call.developer == "dev" && call.beneficiary == "helper")    // 서버가 developer == lead로 lead 작업을 만든다
        #expect(model.leadJob?.jobID == "L")
        #expect(model.selectedRecipient == "lead")
    }

    @Test func setupNoticeFollowsLeadAndReadiness() async {
        let fake = FakeStudioSessionClient()
        let none = await make(fake, jobs: [F.paseo("p")], lead: nil)
        #expect(none.leadSetup == .offer)
        #expect(none.paseoJob?.jobID == "p" && none.leadJob == nil)          // 팀장이 없으면 v8 Paseo 직접 그대로
        none.leadSetupDismissed = true
        #expect(none.leadSetup == .hidden)

        let old = await make(FakeStudioSessionClient(), jobs: [], lead: nil, readiness: nil)
        #expect(old.leadSetup == .hidden)                                    // 이전 서버(준비 상태 모름)는 안내 없음
        let other = StudioDevLead(profile: "other", displayName: "다른 직원")
        for state in ["paseo_missing", "paseo_denied"] {                     // 준비되지 않아도 팀장은 정할 수 있다
            let notReady = await make(FakeStudioSessionClient(), jobs: [], lead: nil, readiness: F.readiness(state))
            #expect(notReady.leadSetup == .offer, "\(state)")
            let away = await make(FakeStudioSessionClient(), jobs: [], lead: other, readiness: F.readiness(state))
            #expect(away.leadSetup == .elsewhere(other), "\(state)")
        }

        let elsewhere = await make(FakeStudioSessionClient(), jobs: [], lead: other)
        #expect(elsewhere.leadSetup == .elsewhere(other))
        #expect(!elsewhere.talksToLead)
    }

    @Test func designateLeadSendsLeadSetAndReloads() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [], lead: nil)
        #expect(await model.designateLead("nobody") == nil)                  // 없는 직원은 보내지 않는다
        #expect(await fake.count("lead_set") == 0)

        await fake.scriptLead(.failure(F.lost))
        #expect(await model.designateLead("other") == nil)
        #expect(model.error != nil)
        let chosen = StudioDevLead(profile: "other", displayName: "다른 직원")
        await fake.scriptLead(.success(chosen))
        let lists = await fake.count("list")
        #expect(await model.designateLead("other") == chosen)
        let calls = await fake.calls.filter { $0.command == "lead_set" }
        #expect(calls.count == 2 && calls[0].requestID == calls[1].requestID)   // 결과 불명은 다시 누를 때 같은 요청
        #expect(calls.allSatisfy { $0.profile == "other" })
        #expect(model.lead == chosen)
        #expect(await fake.count("list") == lists + 1)
        #expect(model.leadSetup == .elsewhere(chosen))
    }

    // MARK: 받는 쪽 칩

    @Test func recipientDefaultsToLeadAndPaseoNeedsSession() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.leadJob("L", models: [])])
        #expect(model.selectedRecipient == "lead")
        #expect(model.recipientBlocker("paseo") == StudioWorkspaceModel.recipientNoSession)
        model.chooseRecipient("paseo")
        #expect(model.selectedRecipient == "lead")
        // 팀장에게는 모델 목록 없이도 보낸다. 모델·추론은 null이다.
        #expect(model.sendBlocker == nil)
        let bindings = model.leadComposerBindings(open: { _ in }, chooseRecipient: {})
        #expect(bindings.permission == "팀장" && bindings.choosePermission != nil && bindings.chooseModel == nil)
        model.text = "진행 상황 알려 줘"
        await fake.script("message", .success(F.leadJob("L", revision: 1, models: [])))
        await model.send()
        let call = try #require(await fake.calls.first { $0.command == "message" })
        #expect(call.to == "lead" && call.model == nil && call.reasoning == nil)
    }

    @Test func paseoRecipientSendsToSessionWithModel() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.leadJob("L", session: "ses-1")])
        #expect(model.recipientBlocker("paseo") == nil)
        model.chooseRecipient("paseo")
        #expect(model.selectedRecipient == "paseo")
        #expect(model.leadComposerBindings(open: { _ in }, chooseRecipient: {}).permission == "Paseo")
        model.text = "테스트도 추가해 줘"
        await fake.script("message", .success(F.leadJob("L", revision: 1, session: "ses-1")))
        await model.send()
        let call = try #require(await fake.calls.first { $0.command == "message" })
        #expect(call.to == "paseo" && call.model == "model-a")
    }

    @Test func nonLeadPaseoSendHasNoRecipient() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.paseo("p")], lead: nil)
        model.text = "이어서 해 줘"
        await fake.script("message", .success(F.paseo("p", revision: 1)))
        await model.send()
        let call = try #require(await fake.calls.first { $0.command == "message" })
        #expect(call.to == nil && call.model == "model-a")
        #expect(model.selectedRecipient == nil)
    }

    // MARK: 제안과 부여 시트

    @Test func proposalSendsRevisionFreshIDAndUpdatesJob() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.leadJob("L", revision: 2, proposals: [F.proposal("g"), F.proposal("t", kind: "trial")])])
        await fake.script("proposal", .success(F.leadJob("L", revision: 3, proposals: [F.proposal("g", state: "accepted"),
                                                                                     F.proposal("t", kind: "trial")])))
        #expect(await model.proposal("g", action: "accept"))
        let call = try #require(await fake.calls.first { $0.command == "proposal" })
        #expect(call.proposalID == "g" && call.action == "accept" && call.revision == 2 && call.jobID == "L")
        #expect(model.selectedJob?.revision == 3)
        #expect(model.selectedJob?.proposals.first?.state == "accepted")
        #expect(await fake.calls.last?.command == "status")

        // 이미 처리된 제안·모르는 동작은 보내지 않는다.
        #expect(await model.proposal("g", action: "dismiss") == false)
        #expect(await model.proposal("t", action: "run") == false)
        #expect(await fake.count("proposal") == 1)

        await fake.script("proposal", .success(F.leadJob("L", revision: 4)))
        #expect(await model.proposal("t", action: "dismiss"))
        let ids = await fake.calls.filter { $0.command == "proposal" }.map(\.requestID)
        #expect(ids.count == 2 && ids[0] != ids[1])
    }

    @Test func proposalFailureShowsErrorAndLostReusesIDOnlyOnPress() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.leadJob("L", proposals: [F.proposal("g")])])
        await fake.script("proposal", .failure(F.lost))
        #expect(await model.proposal("g", action: "accept") == false)
        #expect(model.error != nil && !model.inFlight.contains("L"))
        await model.tick()
        #expect(await fake.count("proposal") == 1)                              // 스스로 다시 보내지 않는다
        await fake.script("proposal", .failure(F.refused))
        #expect(await model.proposal("g", action: "accept") == false)
        #expect(model.error == StudioWorkspaceModel.message(F.refused))
        let ids = await fake.calls.filter { $0.command == "proposal" }.map(\.requestID)
        #expect(ids.count == 2 && ids[0] == ids[1])
    }

    @Test func proposalNeedsCapability() async {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.leadJob("L", capabilities: ["status"], proposals: [F.proposal("g")])])
        #expect(await model.proposal("g", action: "accept") == false)
        #expect(model.error != nil)
        #expect(await fake.count("proposal") == 0)
    }

    @Test func openGrantPresentsSheetOnlyForGrantAndSendsNothing() async throws {
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.leadJob("L", proposals: [F.proposal("g"), F.proposal("t", kind: "trial")])])
        let job = try #require(model.selectedJob)
        model.openGrant(job.proposals[1])
        #expect(model.granting == nil)
        model.openGrant(job.proposals[0])
        #expect(model.granting?.id == "g")
        #expect(await fake.calls.allSatisfy { $0.command == "list" || $0.command == "status" })
    }

    // MARK: 합친 기록

    @Test func contractExampleMergesLeadTimeline() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 { url.deleteLastPathComponent() }
        let data = try Data(contentsOf: url.appendingPathComponent("docs/api-examples/plugin/studio-jobs-post-status-lead.json"))
        struct Example: Decodable { let response: StudioDevStatus }
        let status = try JSONDecoder().decode(Example.self, from: data).response
        #expect(status.job.isLead && status.job.lead?.displayName == "개발팀장")
        let rows = StudioWorkspaceModel.leadRows(status.timeline)
        #expect(rows.count == 8)
        #expect(rows[0] == .lead(seq: 1, actor: "user", text: "엑셀 파일을 분석하는 도구를 만들어 줘"))
        if case .lead(_, "lead", let text) = rows[1] { #expect(text.contains("단독개발을 추천")) } else { Issue.record("\(rows)") }
        #expect(rows[2] == .fromLead(seq: 3, text: "엑셀 분석 도구 요청서"))     // 팀장이 보낸 요청서(origin lead)는 접지 않음
        if case .card(_, let card) = rows[3] { #expect(card.kind == "mode-picker") } else { Issue.record("\(rows)") }
        if case .relay(let item) = rows[4] { #expect(item.summary == "시작 카드가 도착했어요") } else { Issue.record("\(rows)") }
        if case .card(_, let card) = rows[5] { #expect(card.kind == "proposal") } else { Issue.record("\(rows)") }
        #expect(rows[6] == .fromPaseoApp(seq: 7, text: "시트 이름도 같이 보여 줘"))          // Paseo 앱에서 직접 한 지시는 말풍선
        if case .relay(let item) = rows[7] { #expect(item.summary == "Paseo 앱에서 직접 지시했어요") } else { Issue.record("\(rows)") }
        // 같은 기록을 v8 규칙으로 읽으면 팀장 대화·relay는 그리지 않고 Paseo 메시지는 전문 말풍선이다(바뀌지 않음).
        let v8 = StudioWorkspaceModel.paseoRows(status.timeline)
        #expect(v8.count == 4)
        #expect(v8[0] == .fromLead(seq: 3, text: "엑셀 분석 도구 요청서"))
        #expect(v8[3] == .fromPaseoApp(seq: 7, text: "시트 이름도 같이 보여 줘"))
    }

    /// 출처(origin, U13): Paseo 앱 지시는 접지 않은 말풍선, 자동 지시는 접힌 줄, hejo·null과 답은 접힌 Paseo 줄.
    @Test func leadRowsSplitPaseoMessagesByOrigin() {
        let rows = StudioWorkspaceModel.leadRows([
            Item(seq: 1, kind: "user_message", actor: "user", summary: "발주서", text: "발주서 전문", origin: "hejo"),
            Item(seq: 2, kind: "user_message", actor: "user", summary: "직접", text: "버튼 색도 바꿔 줘", origin: "paseo"),
            Item(seq: 3, kind: "user_message", actor: "user", summary: "자동", text: "다음 단계를 진행하세요\n긴 지시", origin: "workflow"),
            Item(seq: 4, kind: "user_message", actor: "user", summary: "이전", text: "이전 서버 요청", origin: nil),
            Item(seq: 5, kind: "assistant_message", actor: "parent", summary: "답", text: "바꿨어요", origin: nil),
            Item(seq: 6, kind: "user_message", actor: "user", summary: "", text: "  ", origin: "paseo")
        ])
        #expect(rows == [
            .paseo(seq: 1, actor: "user", text: "발주서 전문"),
            .fromPaseoApp(seq: 2, text: "버튼 색도 바꿔 줘"),
            .instruction(seq: 3, text: "다음 단계를 진행하세요\n긴 지시"),
            .paseo(seq: 4, actor: "user", text: "이전 서버 요청"),
            .paseo(seq: 5, actor: "parent", text: "바꿨어요")
        ])
        #expect(rows.map(\.id) == [1, 2, 3, 4, 5])
        #expect(rows[1].signature == "2|\("버튼 색도 바꿔 줘".count)")
        #expect(StudioPaseoFolded.instructionHeading == "개발 흐름 자동 지시")
        #expect(StudioPaseoFolded.accessibility(title: StudioPaseoFolded.instructionHeading, expanded: false) == "개발 흐름 자동 지시 펼치기")
        #expect(StudioPaseoFolded.accessibility(title: nil, expanded: true) == "Paseo 메시지 접기")
    }

    /// 독립 검증 지적: 팀장이 Paseo에 보낸 메시지(origin lead)는 사용자가 바로 볼 수 있게 접지 않는다(두 작업 모두).
    @Test func leadOriginMessagesAreShownUnfoldedAsLeadToPaseo() {
        let items = [
            Item(seq: 1, kind: "user_message", actor: "user", summary: "발주", text: "엑셀 도구 요청서", origin: "lead"),
            Item(seq: 2, kind: "user_message", actor: "user", summary: "추가", text: "시험도 넣어 주세요", origin: "lead")
        ]
        let expected: [StudioChatRow] = [.fromLead(seq: 1, text: "엑셀 도구 요청서"), .fromLead(seq: 2, text: "시험도 넣어 주세요")]
        #expect(StudioWorkspaceModel.leadRows(items) == expected)
        #expect(StudioWorkspaceModel.paseoRows(items) == expected)
        #expect(expected[1].id == 2 && expected[1].signature == "2|\("시험도 넣어 주세요".count)")
        #expect(StudioPaseoMessage.leadToPaseoSuffix == " → Paseo")
    }

    @Test func leadRowsKeepToolGroupingAndDropBlankRelays() {
        let rows = StudioWorkspaceModel.leadRows([
            Item(seq: 1, kind: "lead_message", actor: "lead", summary: "맡겼어요", text: "맡겼어요"),
            Item(seq: 2, kind: "tool_call", actor: "parent", summary: "Read", callID: "c1", status: "running"),
            Item(seq: 3, kind: "tool_call", actor: "parent", summary: "Read", callID: "c1", status: "completed"),
            Item(seq: 4, kind: "assistant_message", actor: "parent", summary: "요약", text: "끝났어요\n자세한 내용"),
            Item(seq: 5, kind: "relay", actor: "system", summary: "  "),
            Item(seq: 6, kind: "lead_message", actor: "user", summary: "", text: nil)
        ])
        #expect(rows.count == 3)
        #expect(rows[0] == .lead(seq: 1, actor: "lead", text: "맡겼어요"))
        guard case .tools(_, let lines) = rows[1] else { Issue.record("\(rows)"); return }
        #expect(lines.map(\.statusText) == ["완료"])
        #expect(rows[2] == .paseo(seq: 4, actor: "parent", text: "끝났어요\n자세한 내용"))
        #expect(StudioPaseoFolded.heading("user") == "Paseo · 요청" && StudioPaseoFolded.heading("parent") == "Paseo")
    }

    // MARK: 주의 알림

    @Test func attentionNotifiesOnlyOnTransitionsOutsideViewedTopic() async {
        let fake = FakeStudioSessionClient()
        let notifier = RecordingAttentionNotifier()
        let model = await make(fake, jobs: [F.leadJob("a", attention: "start"), F.leadJob("b")], notifier: notifier)
        #expect(model.selectedID == "a")
        #expect(notifier.notices.isEmpty)                                       // 처음 본 값은 기준일 뿐이다

        await fake.setJobs([F.leadJob("a", attention: "start"), F.leadJob("b", title: "회의록 스킬", attention: "question")])
        await model.reload()
        #expect(notifier.notices == [StudioAttentionNotice(jobID: "b", title: "회의록 스킬", attention: "question",
                                                           label: StudioLeadNames.attention("question") ?? "")])
        await model.reload()
        #expect(notifier.notices.count == 1)                                    // 같은 값은 다시 알리지 않는다

        // 목록 표시: 결정이 필요한 주제는 진행 표시와 미리보기 앞 글이 붙는다.
        let row = model.rows.first { $0.id == "b" }
        #expect(row?.busy == true && row?.preview.hasPrefix(StudioLeadNames.attention("question") ?? "?") == true)

        // 보고 있는 주제는 알리지 않고, 화면이 안 보이면 알린다.
        await fake.setJobs([F.leadJob("a", attention: "review"), F.leadJob("b", attention: "question")])
        await model.reload()
        #expect(notifier.notices.count == 1)
        model.visible = false
        await fake.setJobs([F.leadJob("a", attention: "push"), F.leadJob("b", attention: "question")])
        await model.reload()
        #expect(notifier.notices.last?.jobID == "a" && notifier.notices.last?.attention == "push")

        // 없어졌다가 다시 생기면 새 전이다.
        await fake.setJobs([F.leadJob("a", attention: "push"), F.leadJob("b")])
        await model.reload()
        await fake.setJobs([F.leadJob("a", attention: "push"), F.leadJob("b", attention: "question")])
        await model.reload()
        #expect(notifier.notices.count == 3 && notifier.notices.last?.jobID == "b")
    }

    @Test func leadJobsArePolledUntilCompleted() {
        #expect(StudioWorkspaceModel.needsPolling(F.leadJob("L")))
        #expect(!StudioWorkspaceModel.needsPolling(F.leadJob("L", completed: true)))
    }

    // MARK: 푸시할 것 없이 끝난 작업

    /// 서버가 끝남(`finished`)을 실은 팀장 작업. `state`와 `completed`는 진행 중일 때와 같다.
    private static func finished(_ job: StudioDevJob) throws -> StudioDevJob {
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        object["finished"] = true
        return try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test("T-2.1b 끝난 작업은 목록에 완료로 보이고 완료 거르기에 나온다")
    func finishedJobIsListedAsCompleted() async throws {
        let fake = FakeStudioSessionClient()
        let capabilities = F.leadCapabilities + ["complete"]
        let done = try Self.finished(F.leadJob("L", capabilities: capabilities, session: "ses-1"))
        let model = await make(fake, jobs: [done, F.leadJob("M", session: "ses-2")])
        let row = try #require(model.rows.first { $0.id == "L" })
        let card = TopicCard(row: row, selected: false, compact: false, narrow: false)
        #expect(card.statusText == "완료" && card.statusAccessibilityLabel == "완료" && !card.working)
        #expect(TopicResults(model.rows, search: "").rows(.completed).map(\.id) == ["L"])
        #expect(TopicResults(model.rows, search: "").rows(.active).map(\.id) == ["M"])

        // 서버에서는 아직 진행 중인 작업이라 이어서 보내고, 다시 열기가 아니라 완료 처리를 하며, 다시 움직이는지 계속 확인한다.
        #expect(model.selectedID == "L" && model.sendBlocker == nil && model.completionBlocker == nil)
        #expect(StudioWorkspaceModel.needsPolling(done))

        await fake.setJobs([F.leadJob("L", capabilities: capabilities, session: "ses-1"), F.leadJob("M", session: "ses-2")])
        await model.reload()
        #expect(TopicResults(model.rows, search: "").rows(.completed).isEmpty)
        #expect(TopicResults(model.rows, search: "").rows(.active).map(\.id) == ["L", "M"])
    }

    /// 발주가 작업 사본을 맞추는 동안의 409(AC-2.5)는 서버 문장을, 그 밖의 409는 지금의 안내를 보인다.
    @Test func syncingConflictShowsServerSentence() async {
        let sentence = "작업 사본을 최신으로 맞추는 중입니다. 잠시 뒤 다시 하세요."
        let fake = FakeStudioSessionClient()
        let model = await make(fake, jobs: [F.leadJob("L", session: "ses-1")])
        await fake.script("flow", .failure(HejoError.conflict(.other, ServerMessage(code: "conflict", message: sentence))))
        #expect(await model.flow("begin_development", input: ["method": .string("solo")]) == nil)
        #expect(model.error == sentence)
        await fake.script("flow", .failure(HejoError.conflict(.other, ServerMessage(code: "conflict", message: "개발실 목록을 다시 확인하세요."))))
        #expect(await model.flow("begin_development", input: ["method": .string("solo")]) == nil)
        #expect(model.error == "작업 상태가 바뀌었어요. 최신 상태를 확인해 주세요.")
    }

    // MARK: 일반 채팅 초안

    @Test func changingAddressClearsHiddenWorkspaceAndPendingQuote() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        let agents = context.agents
        await agents.loadAgents()
        #expect(!agents.agents.isEmpty)
        let model = agents.studioWorkspace(client: FakeStudioSessionClient(), runner: nil)
        await model.configure(developer: "dev", server: agents.studioServerGeneration.uuidString)
        model.newProject()
        model.text = "아직 안 보낸 글"
        model.visible = false
        agents.studioInbox.put(quote: "이전 대화", from: "도우미", dbEpoch: "epoch-1")
        #expect(model.hasUnsentWork && model.inbox.draft != nil)
        await context.connection.switchTo("https://example.com")
        #expect(!model.hasUnsentWork && model.inbox.draft == nil)
        #expect(agents.agents.isEmpty && agents.profile == nil && agents.config == nil)
        #expect(agents.confirmedAgents.isEmpty && model.agents.isEmpty && agents.studioAssignment.profile == nil)
    }

    @Test func pendingQuoteCannotCrossServers() async {
        let fake = FakeStudioSessionClient()
        let inbox = StudioDevRoomInbox()
        let model = StudioWorkspaceModel(client: fake, inbox: inbox)
        await model.configure(developer: nil, server: "server-1")
        inbox.put(quote: "이전 대화", from: "도우미", dbEpoch: "epoch-1")
        #expect(model.receiveInbox() == nil && inbox.draft != nil)
        await fake.reconnect()
        await fake.setEpoch(.success("epoch-2"))
        await model.configure(developer: "dev", server: "server-2")
        #expect(model.receiveInbox() == nil)
        #expect(model.selectedDraft == nil && model.text.isEmpty)
        #expect(inbox.draft == nil)
    }

    @Test func inboxDraftFillsNewProjectWithoutSending() async {
        let fake = FakeStudioSessionClient()
        let inbox = StudioDevRoomInbox()
        let model = await make(fake, jobs: [F.leadJob("L")], inbox: inbox)
        #expect(model.receiveInbox() == nil)                                    // 초안이 없으면 아무것도 안 한다
        #expect(model.selectedID == "L")
        inbox.put(quote: "엑셀 합계를 자주 내요", from: "도우미", dbEpoch: "epoch-1")
        #expect(model.receiveInbox() == nil)
        #expect(inbox.draft == nil)
        #expect(model.selectedDraft != nil)
        #expect(model.text.contains("> 엑셀 합계를 자주 내요"))
        let sent = await fake.calls.map(\.command).filter { ["create", "message"].contains($0) }
        #expect(sent.isEmpty)
    }

    @Test func inboxAsksToSwitchToLeadFirst() async {
        let fake = FakeStudioSessionClient()
        let inbox = StudioDevRoomInbox()
        let other = StudioDevLead(profile: "other", displayName: "다른 직원")
        let model = await make(fake, jobs: [], lead: other, inbox: inbox)
        inbox.put(quote: "메일 분류", from: "도우미", dbEpoch: "epoch-1")
        #expect(model.receiveInbox() == "other")                               // 담당을 팀장으로 바꾼 뒤 다시 받는다
        #expect(inbox.draft != nil && model.selectedDraft == nil)
        #expect(model.receiveInbox(allowSwitch: false) == nil)                  // 바꿀 수 없으면 지금 담당으로 받는다
        #expect(inbox.draft == nil && model.text.contains("메일 분류"))
    }
}
