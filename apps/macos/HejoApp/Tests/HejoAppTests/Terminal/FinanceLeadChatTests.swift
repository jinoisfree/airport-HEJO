// finance-agent-turn T6b·T7·T7b·T10(앱): 금융 창이 일반 채팅 모델(`TerminalModel`)을 내장 금융 공간에 두고 쓰는 경로,
// 변경 기록 화면 값, 화면 맥락 전달. 기대값의 원본은 docs/changes/finance-agent-turn/handoff.md 2절·8.1절과
// docs/api-contract.md 6절(내장 금융 공간, finance_context)·17절(금융 총괄 대화, 변경 기록과 되돌리기)이다.
// 모의 서버(`MockHejoServer`)에 실제로 나간 요청과 모델·화면 값만 본다. 실제 키체인·`~/.hermes`·서버를 쓰지 않는다.
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

/// 모의 서버의 금융 상태(금융 총괄·도구 지원·되돌리기 응답). 시험이 바꾸면 다음 응답부터 반영된다.
final class FinanceSceneState: @unchecked Sendable {
    private let lock = NSLock()
    private var values: (profile: String, tool: String, undo: MockReply) = ("nova", "ready", .ok(#"{"rows":[]}"#))

    init(profile: String = "nova", tool: String = "ready") {
        values.profile = profile
        values.tool = tool
    }

    var profile: String {
        get { lock.withLock { values.profile } }
        set { lock.withLock { values.profile = newValue } }
    }

    var tool: String {
        get { lock.withLock { values.tool } }
        set { lock.withLock { values.tool = newValue } }
    }

    var undo: MockReply {
        get { lock.withLock { values.undo } }
        set { lock.withLock { values.undo = newValue } }
    }
}

/// 내장 금융 공간 장면: `chat_state`가 알리는 금융 공간(`proj_fin`, `kind: finance`)과 그 주제 하나, 변경 기록 세 줄.
enum FinanceScene {
    static let projectID = "proj_fin"
    static let topicID = "topic_fin"
    static let newTopicID = "topic_fin_new"
    static let names = ["nova": "노바", "mira": "Mira"]

    static func project(lead: String?) -> String {
        let members = lead.map { [Fixture.member($0, names[$0] ?? $0, role: "researcher")] } ?? []
        let base = Fixture.project(projectID, "금융", lead: lead, members: members, topics: 1)
        return #"{"kind":"finance","# + base.dropFirst()
    }

    static func topic(_ id: String = topicID, title: String = "이번 달 점검", no: Int = 11, status: String = "DEPARTED") -> String {
        Fixture.topic(id, project: projectID, title: title, no: no, status: status, recipient: "nova")
    }

    static let changes = #"""
    {"rows":[{"type":"change","id":"c3","at":"2026-01-03T10:20:00+09:00","profile":"nova","action":"deposit_transfer","summary":"입금을 내 계좌 간 이체로 처리","status":"undoable"},
    {"type":"change","id":"c2","at":"2026-01-02T09:05:00+09:00","profile":"nova","action":"save","summary":"거래 추가: 카페","status":"undone"},
    {"type":"change","id":"c1","at":"2026-01-01T08:00:00+09:00","profile":"nova","action":"account","summary":"계좌 이름 바꿈","status":"locked"}]}
    """#

    static func install(_ server: MockHejoServer, state: FinanceSceneState = FinanceSceneState()) {
        server.plugin("POST", "/finance") { request in
            guard case .string(let action)? = request.json["action"] else { return .error(400, code: "invalid_request") }
            switch action {
            case "chat_state":
                let profile = state.profile
                return .ok(#"{"rows":[{"type":"chat_state","profile":"\#(profile)","revision":"4","project_id":"\#(projectID)","tool":"\#(state.tool)"},{"type":"chat_agent","profile":"nova","name":"노바"},{"type":"chat_agent","profile":"mira","name":"Mira"}]}"#)
            case "chat_assign":
                if case .string(let profile)? = request.json["profile"] { state.profile = profile }
                return .ok(#"{"rows":[]}"#)
            case "changes": return .ok(changes)
            case "change_undo": return state.undo
            default: return .ok(#"{"rows":[]}"#)
            }
        }
        server.plugin("GET", "/projects/\(projectID)") { _ in
            let profile = state.profile
            return .ok(project(lead: profile.isEmpty ? nil : profile))
        }
        server.plugin("GET", "/projects/\(projectID)/topics", .ok(Fixture.page([topic()], counts: #"{"all":1,"active":0,"done":1}"#)))
        server.plugin("GET", "/topics/\(topicID)", .ok(topic()))
        server.plugin("GET", "/topics/\(topicID)/messages", .ok(Fixture.page([
            Fixture.message("msg_fin_u1", topic: topicID, seq: 1, user: true, text: "이번 달 지출 알려줘"),
            Fixture.message("msg_fin_a1", topic: topicID, seq: 2, profile: "nova", text: "정리했어요"),
        ])))
        let userMessage = Fixture.message("msg_fin_u2", topic: topicID, seq: 3, user: true, text: "보냄")
        server.plugin("POST", "/topics/\(topicID)/messages", .created(Fixture.sendResult(
            message: userMessage, deliveries: [Fixture.delivery("dlv_fin_2", message: "msg_fin_u2", profile: "nova", state: "queued")])))
        let general = Fixture.message("msg_u9", seq: 9, user: true, text: "보냄")
        server.plugin("POST", "/topics/topic_a/messages", .created(Fixture.sendResult(
            message: general, deliveries: [Fixture.delivery("dlv_a9", message: "msg_u9", state: "queued")])))
        let started = topic(newTopicID, title: "지출 점검", no: 12, status: "BOARDING")
        let first = Fixture.message("msg_fin_n1", topic: newTopicID, seq: 1, user: true, text: "이번 달 지출 점검해 줘")
        server.plugin("POST", "/projects/\(projectID)/topics/start", .created(
            #"{"topic":\#(started),"message":\#(first),"deliveries":[\#(Fixture.delivery("dlv_fin_n1", message: "msg_fin_n1", profile: "nova", state: "queued"))],"recipient_rule":"lead"}"#))
        server.plugin("GET", "/topics/\(newTopicID)", .ok(started))
        server.plugin("GET", "/topics/\(newTopicID)/messages", .ok(Fixture.page([first])))
    }
}

@Suite @MainActor struct FinanceLeadChatTests {
    private struct Opened {
        let harness: TerminalHarness
        let desk: FinanceDesk
        var model: TerminalModel { harness.model }
        var server: MockHejoServer { harness.server }
    }

    /// 금융 창을 연다(화면의 `FinancePanel`이 하는 일: 장부 읽기 + `open`). 금융 주제가 골라지고 대화가 읽힐 때까지 기다린다.
    private func open(
        _ state: FinanceSceneState = FinanceSceneState(), before: (TerminalModel) async -> Void = { _ in }
    ) async throws -> Opened {
        let harness = await TerminalHarness.make { FinanceScene.install($0, state: state) }
        await before(harness.model)
        let client = try #require(harness.model.pluginClient)
        let desk = FinanceDesk(ledger: FinanceModel(client: client, profiles: ["nova"]), terminal: harness.model)
        await desk.ledger.run()
        await desk.open()
        let model = harness.model
        #expect(await waitUntil { model.selectedTopicID == FinanceScene.topicID && model.messages.hasLoadedInitialPage })
        return Opened(harness: harness, desk: desk)
    }

    @Test(arguments: ["직접 쓴 글", ""])
    func reportProtectsParkedNewTopic(_ text: String) async throws {
        let h = await TerminalHarness.make {
            FinanceScene.install($0)
            $0.plugin("GET", "/projects/proj_fin/topics", .ok(Fixture.page([])))
        }
        defer { h.cleanup() }
        let m = h.model
        let client = try #require(m.pluginClient)
        let desk = FinanceDesk(ledger: FinanceModel(client: client, profiles: ["nova"]), terminal: m)
        await desk.ledger.run()
        await desk.open()
        try #require(await waitUntil { m.isFinanceSelected && m.topics.hasLoadedInitialPage && m.selectedTopic == nil })
        desk.newTopic()
        m.setTopicStartText(text)
        m.attachToTopicStart([PendingFile(name: "영수증.txt", mime: "text/plain", data: Data([65]))])
        m.tapOverlayBackground()
        desk.draft("월간 보고 질문")
        #expect(m.overlay == nil && m.hasNewTopicDraft)
        #expect(desk.pendingReport?.text == "월간 보고 질문")
        desk.pendingReport = nil
        desk.newTopic()
        #expect(m.topicStart?.text == text && m.topicStart?.attachments.map(\.name) == ["영수증.txt"])
        m.tapOverlayBackground()
        desk.draft("월간 보고 질문")
        let report = try #require(desk.pendingReport)
        desk.applyReport(report)
        #expect(m.topicStart?.text == "월간 보고 질문" && m.topicStart?.attachments.isEmpty == true)
        #expect(desk.pendingReport == nil)
    }

    @Test func reportProtectsChat() async throws {
        let o = try await open()
        defer { o.harness.cleanup() }
        o.model.setDraftText("직접 쓴 글")
        o.desk.draft("월간 보고 질문")
        #expect(o.model.draft.text == "직접 쓴 글")
        let report = try #require(o.desk.pendingReport)
        o.desk.applyReport(report)
        #expect(o.model.draft.text == "월간 보고 질문" && o.desk.pendingReport == nil)
        o.model.setDraftText("")
        o.desk.draft("새 질문")
        #expect(o.model.draft.text == "새 질문" && o.desk.pendingReport == nil)
    }

    private func financeRequests(_ server: MockHejoServer, _ action: String) -> [MockRequest] {
        server.sent("POST", "/finance").filter { $0.json["action"] == .string(action) }
    }

    /// 요청 기록 안에서 그 요청이 몇 번째인지(순서 비교용).
    private func position(_ server: MockHejoServer, after index: Int, where match: (MockRequest) -> Bool) -> Int? {
        let all = server.requests
        return all.indices.first { $0 > index && match(all[$0]) }
    }

    // MARK: T7 — 금융 진입·복원, 목록 숨김, 턴 완료 다시 읽기, 안내

    @Test func financeFirstConversationFollowsFlightPageEvenWithHigherPriorityRows() async throws {
        let scene = try await open()
        defer { scene.desk.close(); scene.model.shutdown(); scene.harness.cleanup() }
        let rows = [FinanceScene.topic(), FinanceScene.topic("other", title: "수입", no: 9, status: "BOARDING")]
        scene.server.plugin("GET", "/projects/proj_fin/topics", .ok(Fixture.page(rows)))
        await scene.desk.refreshLead()
        try #require(await waitUntil { scene.desk.topicRows.count == 2 })
        _ = scene.desk.topicSelection(search: .constant(""), filter: .constant(.all))
        #expect(scene.desk.topicRows.first?.id == "other")
        #expect(scene.model.financeWindow?.firstVisibleTopic?() == FinanceScene.topicID)
    }

    // 서버의 새 글 목록은 금융 공간을 뺀다(계약 6절). 금융 창을 열기 전에 온 답도 주기 조회가 읽음으로 바꾸지 않는다.
    @Test func financeReplyStaysUnreadThroughThePeriodicCheck() async throws {
        let other = FinanceScene.topic("other", title: "수입", no: 9)
        let h = await TerminalHarness.make(ready: false) {
            FinanceScene.install($0)
            $0.plugin("GET", "/projects/proj_fin/topics", .ok(Fixture.page([FinanceScene.topic(), other])))
            $0.plugin("GET", "/unread-topics", .ok(#"{"items":[]}"#))
        }
        let model = h.model
        defer { model.shutdown(); h.cleanup() }
        model.unreadRefreshInterval = .milliseconds(50)
        await h.waitReady()
        func checkAgain() async throws {
            let count = h.server.sent("GET", "/unread-topics").count
            try #require(await waitUntil { h.server.sent("GET", "/unread-topics").count >= count + 3 })
        }
        h.server.emit("topic.updated", id: "other-status", data:
            #"{"topic":\#(other),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
        for (topic, id) in [("other", "fin"), ("topic_a", "general")] {
            h.server.emit("message.completed", id: id, data: EventJSON.completed(
                topic: topic, message: Fixture.message("msg_\(id)", topic: topic, seq: 7, text: "답", delivery: "dlv_\(id)"),
                delivery: Fixture.delivery("dlv_\(id)", message: "msg_q", state: "done", reply: "msg_\(id)")))
        }
        try #require(await waitUntil { model.hasUnreadReply("other") })
        try await checkAgain()
        #expect(model.hasUnreadReply("other"))
        #expect(!model.hasUnreadReply("topic_a"), "금융이 아닌 주제는 다른 기기에서 읽은 것이다")

        let desk = FinanceDesk(ledger: FinanceModel(client: try #require(model.pluginClient), profiles: ["nova"]), terminal: model)
        defer { desk.close() }
        await desk.open()
        try #require(await waitUntil { desk.topicRows.count == 2 && desk.selectedTopicID == FinanceScene.topicID })
        try await checkAgain()
        #expect(desk.topicRows.map(\.id) == ["other", FinanceScene.topicID])
        desk.selectTopic("other")
        model.replyDisplayed(Message(id: "msg_fin", topicID: "other", seq: 7, authorKind: .agent,
                                     deliveryID: "dlv_fin", text: "답", state: .completed, createdAt: Fixture.ts))
        #expect(!model.hasUnreadReply("other"))
    }

    @Test func deletingFinanceTopicRespectsSearchAndCompletionFilter() async throws {
        let scene = try await open()
        defer { scene.desk.close(); scene.model.shutdown(); scene.harness.cleanup() }
        let rows = [
            FinanceScene.topic("other", title: "수입", no: 12),
            FinanceScene.topic("busy", title: "점검", no: 13, status: "BOARDING"),
            FinanceScene.topic("visible", title: "점검 결과", no: 14),
        ]
        scene.server.plugin("GET", "/projects/proj_fin/topics", .ok(Fixture.page([FinanceScene.topic()] + rows)))
        scene.server.plugin("GET", "/topics/visible/messages", .ok(Fixture.page([])))
        scene.server.plugin("DELETE", "/topics/topic_fin", .ok(#"{"id":"topic_fin","deleted":true}"#))
        await scene.desk.refreshLead()
        #expect(await waitUntil { scene.desk.topicRows.count == 4 })
        let selection = scene.desk.topicSelection(search: .constant("점검"), filter: .constant(.completed))
        let target = try #require(selection.deletionTarget?("topic_fin"))
        scene.server.plugin("GET", "/projects/proj_fin/topics", .ok(Fixture.page(rows)))
        target.confirm()
        #expect(await waitUntil { scene.desk.selectedTopicID == "visible" })
        #expect(scene.desk.topicRows.map(\.id) == ["busy", "other", "visible"])
        scene.server.plugin("DELETE", "/topics/visible", .ok(#"{"id":"visible","deleted":true}"#))
        scene.server.plugin("GET", "/projects/proj_fin/topics", .ok(Fixture.page(Array(rows.prefix(2)))))
        #expect(await scene.model.perform(.deleteTopic(id: "visible")) == nil)
        #expect(await waitUntil { scene.desk.topicRows.count == 2 && scene.desk.selectedTopicID == nil })
        #expect(scene.model.isFinanceSelected && scene.model.messages.items.isEmpty)
        #expect(selection.search.wrappedValue == "점검" && selection.filter.wrappedValue == .completed)
    }

    @Test func financeReloadChecksMissingSelectionBeforeDroppingDraft() async throws {
        let scene = try await open()
        defer { scene.desk.close(); scene.model.shutdown(); scene.harness.cleanup() }
        scene.model.setDraftText("확인 전까지 유지")
        let path = "/topics/topic_fin"
        scene.server.plugin("GET", "/projects/proj_fin/topics", .ok(Fixture.page([])))
        scene.server.plugin("GET", path, .failure(.timedOut))
        let before = scene.server.sent("GET", path).count
        await scene.desk.refreshLead()
        #expect(await waitUntil { scene.server.sent("GET", path).count > before && scene.model.selectedTopic != nil })
        #expect(scene.model.draft.text == "확인 전까지 유지")
        scene.server.plugin("GET", path, .error(404, code: "topic_not_found"))
        await scene.desk.refreshLead()
        #expect(await waitUntil { scene.model.selectedTopicID == nil })
        #expect(scene.model.drafts["topic_fin"] == nil && scene.model.messages.items.isEmpty)
        #expect(scene.server.sent("DELETE", path).isEmpty)
    }

    // AC-3.4: 금융 창에 들어가면 chat_state의 project_id인 금융 공간이 골라지고, 나가면 들어가기 전에 보던 프로젝트·주제로 돌아간다.
    @Test func enteringSelectsTheFinanceSpaceAndLeavingRestoresTheGeneralSelection() async throws {
        let opened = try await open { model in
            model.selectTopic("topic_b")
            _ = await waitUntil { model.selectedTopicID == "topic_b" }
        }
        defer { opened.harness.cleanup() }
        let model = opened.model
        #expect(opened.desk.chatReady)
        #expect(model.isFinanceSelected)
        #expect(model.selectedProjectID == FinanceScene.projectID)
        #expect(model.selectedProject?.kind == .finance)
        #expect(opened.server.sent("GET", "/projects/\(FinanceScene.projectID)").count >= 1)
        #expect(opened.desk.topicRows.map(\.id) == [FinanceScene.topicID])
        #expect(!model.visibleProjects.contains { $0.id == FinanceScene.projectID })

        opened.desk.close()
        #expect(model.financeWindow == nil)
        #expect(!model.isFinanceSelected)
        #expect(model.selectedProjectID == "proj_a")
        #expect(await waitUntil { model.selectedTopicID == "topic_b" })
    }

    // AC-3.2: 금융 공간이 앱 상태(프로젝트 목록)에 들어와도 일반 채팅의 프로젝트 목록에 보이지 않고 처음 고르는 프로젝트도 아니다.
    @Test func financeSpaceIsHiddenFromTheGeneralProjectList() async {
        let harness = await TerminalHarness.make { server in
            FinanceScene.install(server)
            server.plugin("GET", "/projects", .ok(Fixture.page([FinanceScene.project(lead: "nova"), Fixture.project("proj_a", "랜딩 페이지")])))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(model.projects.items.map(\.id) == [FinanceScene.projectID, "proj_a"])
        #expect(model.projects.items.first?.kind == .finance)
        #expect(model.visibleProjects.map(\.id) == ["proj_a"])
        #expect(model.selectedProjectID == "proj_a")
    }

    // AC-3.5: 금융 주제의 직원 답이 끝나면 금융 자료(snapshot)와 변경 기록(changes)을 다시 읽는다. 일반 주제의 답은 그러지 않는다.
    @Test func turnCompletionInAFinanceTopicRereadsLedgerAndChanges() async throws {
        let opened = try await open()
        defer { opened.harness.cleanup() }
        let server = opened.server
        let snapshots = financeRequests(server, "snapshot").count
        let changes = financeRequests(server, "changes").count

        let reply = Fixture.message("msg_fin_a3", topic: FinanceScene.topicID, seq: 4, profile: "nova", text: "처리했어요")
        server.emit("message.completed", id: "fin-done", data: EventJSON.completed(
            topic: FinanceScene.topicID, message: reply,
            delivery: Fixture.delivery("dlv_fin_3", message: "msg_fin_u2", profile: "nova", state: "done", reply: "msg_fin_a3")))
        #expect(await waitUntil {
            financeRequests(server, "snapshot").count > snapshots && financeRequests(server, "changes").count > changes
        })

        let afterFinance = (financeRequests(server, "snapshot").count, financeRequests(server, "changes").count)
        server.emit("message.completed", id: "general-done", data: EventJSON.completed(
            topic: "topic_b", message: Fixture.message("reply_b", topic: "topic_b", seq: 2, text: "확인했어요"),
            delivery: Fixture.delivery("dlv_b", message: "request_b", state: "done", reply: "reply_b")))
        try? await Task.sleep(for: .milliseconds(300))
        #expect(financeRequests(server, "snapshot").count == afterFinance.0)
        #expect(financeRequests(server, "changes").count == afterFinance.1)
    }

    // AC-3.3: 미지정이면 입력을 막는 안내가 "금융 총괄을 지정하세요"이고, 지정하면 막지 않는다.
    @Test func unassignedLeadLocksTheComposer() async throws {
        let state = FinanceSceneState(profile: "")
        let opened = try await open(state)
        defer { opened.harness.cleanup() }
        let desk = opened.desk
        #expect(!desk.assigned)
        #expect(desk.leadName == nil)
        #expect(desk.composerLock == "금융 총괄을 지정하세요")
        #expect(desk.chatReady)

        await desk.assign("nova")
        let assign = try #require(financeRequests(opened.server, "chat_assign").last)
        #expect(assign.json == ["action": .string("chat_assign"), "revision": .string("4"), "profile": .string("nova")])
        #expect(desk.assigned)
        #expect(desk.composerLock == nil)
    }

    // AC-4.7: tool이 unsupported면 "이 Hermes에서는 금융 자료 도구를 쓸 수 없어요"를 보이고 대화는 연다. ready면 안내가 없다.
    @Test func unsupportedToolShowsNoticeButKeepsTheConversation() async throws {
        let opened = try await open(FinanceSceneState(tool: "unsupported"))
        defer { opened.harness.cleanup() }
        #expect(opened.desk.toolNotice == "이 Hermes에서는 금융 자료 도구를 쓸 수 없어요")
        #expect(opened.desk.chatReady)
        #expect(opened.desk.composerLock == nil)

        let ready = try await open()
        defer { ready.harness.cleanup() }
        #expect(ready.desk.toolNotice == nil)
    }

    // AC-2.1: 지정 목록·대화 머리말·입력창 안내문의 이름이 서버가 준 같은 이름이다.
    @Test func leadNameIsTheServerNameEverywhere() async throws {
        let opened = try await open()
        defer { opened.harness.cleanup() }
        let desk = opened.desk
        #expect(desk.lead?.agents.map(\.name) == ["노바", "Mira"])
        #expect(desk.leadName == "노바")
        #expect(opened.model.composerRecipient.title == "노바")
        #expect(opened.model.composerRecipient.placeholder.hasPrefix("노바에게"))
    }

    // MARK: T7b — New Topic

    // AC-3.4: 금융 창의 만들기 단추는 "＋ New Topic"이고 문구를 정하지 않은 TopicSelection은 "＋ New Project" 그대로다.
    // 금융 창에서 새 주제를 만들면 금융 공간 id로 주제 시작 요청이 나가고 그 주제가 골라진다.
    @Test func newTopicInTheFinanceWindowStartsATopicInTheFinanceSpace() async throws {
        let opened = try await open()
        defer { opened.harness.cleanup() }
        let model = opened.model
        let selection = opened.desk.topicSelection(search: .constant(""), filter: .constant(.all))
        #expect(selection.createTitle == "＋ New Topic")
        let other = TopicSelection(rows: [], selectedID: nil, search: .constant(""), filter: .constant(.all),
                                   select: { _ in }, create: {}, toggleCompletion: {})
        #expect(other.createTitle == "＋ New Project")

        selection.create()
        #expect(model.overlay == .newTopic)
        model.setTopicStartText("이번 달 지출 점검해 줘")
        #expect(await model.sendTopicStart() == nil)
        let request = try #require(opened.server.sent("POST", "/projects/\(FinanceScene.projectID)/topics/start").last)
        #expect(request.json["text"] == .string("이번 달 지출 점검해 줘"))
        #expect(request.json["finance_context"] == .object([
            "month": .string(opened.desk.ledger.month), "page": .string("home"),
        ]))
        #expect(await waitUntil { model.selectedTopicID == FinanceScene.newTopicID })
        #expect(model.isFinanceSelected)
    }

    // MARK: T10 — 화면 맥락

    // AC-7.1·7.2: 보낼 때 선택한 달·열린 탭·붙인 항목이 finance_context로 실리고, 보낸 뒤 항목 표시가 지워진다.
    @Test func sendingFromTheFinanceWindowCarriesMonthPageAndFocusThenClearsTheFocus() async throws {
        let opened = try await open()
        defer { opened.harness.cleanup() }
        let model = opened.model
        let desk = opened.desk
        let server = opened.server
        let month = desk.ledger.month
        let path = "/topics/\(FinanceScene.topicID)/messages"

        desk.ledger.page = .ledger
        desk.ask(FinanceFocus(kind: .movement, id: "mv-1", label: "자금 이동 · 2026-01-02"))
        desk.ask(FinanceFocus(kind: .transaction, id: "tx-1", label: "거래 · 2026-01-03 · 카페"))
        #expect(desk.focus?.id == "tx-1")
        model.settingsStore.supportsSplitReplies = true
        #expect(model.chatPreferences.defaultSendMode == .queue)
        model.setDraftText("이거 분류 맞아?")
        #expect(await model.sendDraft())
        let first = try #require(server.sent("POST", path).last)
        #expect(first.json["mode"] == nil)
        #expect(first.json["text"] == .string("이거 분류 맞아?"))
        #expect(first.json["finance_context"] == .object([
            "month": .string(month), "page": .string("ledger"),
            "focus": .object(["kind": .string("transaction"), "id": .string("tx-1")]),
        ]))
        #expect(desk.focus == nil)

        desk.ledger.page = .changes
        model.setDraftText("방금 거 되돌려")
        #expect(await model.sendDraft())
        let second = try #require(server.sent("POST", path).last)
        #expect(second.json["finance_context"] == .object(["month": .string(month), "page": .string("changes")]))

        desk.ask(FinanceFocus(kind: .inbox, id: "in-1", label: "받은편지함 · 2026-01-04"))
        desk.clearFocus()
        #expect(desk.focus == nil)
        model.setDraftText("이번 달 어때?")
        #expect(await model.sendDraft())
        let third = try #require(server.sent("POST", path).last)
        #expect(third.json["finance_context"] == .object(["month": .string(month), "page": .string("changes")]))
    }

    // 보내는 사이 금융의 다른 주제로 옮겨 가도, 보내지 못하면 붙였던 항목 표시를 되돌린다.
    @Test func failedMessageReturnsTheFocusEvenFromAnotherTopic() async throws {
        let opened = try await open()
        defer { opened.harness.cleanup() }
        let (model, server) = (opened.model, opened.server)
        let path = "/topics/\(FinanceScene.topicID)/messages"
        server.plugin("POST", path, .error(500, code: "internal_error"))
        let gate = server.gate("POST", path)
        opened.desk.ask(FinanceFocus(kind: .transaction, id: "tx-1", label: "거래"))
        model.setDraftText("이거 식비로 바꿔")
        let send = Task { await model.sendDraft() }
        try #require(await waitUntil { server.sent("POST", path).count == 1 })
        #expect(model.financeFocus == nil)
        model.submit(.selectTopic(FinanceScene.newTopicID))
        try #require(await waitUntil { model.selectedTopicID == FinanceScene.newTopicID })
        gate.open()
        #expect(await send.value == false)
        #expect(model.financeFocus?.id == "tx-1")
    }

    // AC-7.3: 일반 프로젝트 주제로 보내는 글에는 finance_context 키 자체가 없다.
    @Test func generalTopicMessagesNeverCarryFinanceContext() async throws {
        let opened = try await open()
        defer { opened.harness.cleanup() }
        let model = opened.model
        opened.desk.ask(FinanceFocus(kind: .transaction, id: "tx-1", label: "거래"))
        opened.desk.close()
        #expect(model.financeFocus == nil)
        #expect(await waitUntil { model.selectedTopicID == "topic_a" && model.messages.hasLoadedInitialPage })
        model.setDraftText("헤드라인 다시")
        #expect(await model.sendDraft())
        let request = try #require(opened.server.sent("POST", "/topics/topic_a/messages").last)
        #expect(request.json["finance_context"] == nil)
        #expect(request.json["text"] == .string("헤드라인 다시"))
    }

    // MARK: T6b — 변경 기록

    // AC-6.2: 변경 기록 화면 값은 서버 순서 그대로이고 상태 문구 세 가지, 되돌리기 단추는 undoable 줄에만 있다.
    @Test func changeLinesKeepServerOrderAndStatusWording() async throws {
        let opened = try await open()
        defer { opened.harness.cleanup() }
        let lines = opened.desk.changes.map(FinanceChangeLine.init)
        #expect(lines.map(\.id) == ["c3", "c2", "c1"])
        #expect(lines.map(\.status) == ["되돌릴 수 있음", "되돌림", "되돌릴 수 없음"])
        #expect(lines.map(\.canUndo) == [true, false, false])
        #expect(lines.first?.summary == "입금을 내 계좌 간 이체로 처리")
        #expect(lines.first?.stamp == "2026-01-03 10:20")
    }

    // AC-6.3: 되돌리기 성공 뒤 changes와 snapshot을 다시 요청한다. 되돌릴 수 없는 줄로는 요청이 나가지 않는다.
    @Test func undoSuccessRereadsChangesAndLedger() async throws {
        let opened = try await open()
        defer { opened.harness.cleanup() }
        let server = opened.server
        let desk = opened.desk

        await desk.undo("c2")
        #expect(financeRequests(server, "change_undo").isEmpty)

        let start = server.requests.count - 1
        await desk.undo("c3")
        let undo = try #require(position(server, after: start) { $0.json["action"] == .string("change_undo") })
        #expect(server.requests[undo].json == ["action": .string("change_undo"), "id": .string("c3")])
        #expect(position(server, after: undo) { $0.json["action"] == .string("changes") } != nil)
        #expect(position(server, after: undo) { $0.json["action"] == .string("snapshot") } != nil)
        #expect(desk.changesNotice == nil)
    }

    // AC-6.4: 되돌리기가 400이면 "그 뒤에 바뀐 내용이 있어 자동으로 되돌릴 수 없어요"를 보이고 changes를 다시 요청한다.
    @Test func undoRejectionShowsTheNoticeAndRereadsChanges() async throws {
        let state = FinanceSceneState()
        state.undo = .error(400, code: "invalid_request", message: "가계부 입력값과 거래 상태를 확인해 주세요.")
        let opened = try await open(state)
        defer { opened.harness.cleanup() }
        let server = opened.server
        let start = server.requests.count - 1
        await opened.desk.undo("c3")
        let undo = try #require(position(server, after: start) { $0.json["action"] == .string("change_undo") })
        #expect(opened.desk.changesNotice == "그 뒤에 바뀐 내용이 있어 자동으로 되돌릴 수 없어요")
        #expect(position(server, after: undo) { $0.json["action"] == .string("changes") } != nil)
    }

    // AC-5.3: 금융 브리핑은 금융 홈 화면의 구성에 있고 대화 칸의 구성에는 없다.
    @Test func briefingBelongsToTheHomeScreenNotTheConversation() {
        #expect(FinanceComposition.home.contains(.briefing))
        #expect(!FinanceComposition.chat.contains(.briefing))
        #expect(FinanceComposition.chat.contains(.conversation))
    }
}
