// controls.md H1–H8(채팅)·M1(메뉴 막대) 동작 시험. 모의 서버에 나간 요청과 화면 모델 상태를 단정한다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

enum EventJSON {
    static func activity(topic: String = "topic_a", message: String, delivery: String = "dlv_run", _ activity: String) -> String {
        #"{"topic_id":"\#(topic)","message_id":"\#(message)","delivery_id":"\#(delivery)","author_profile":"atlas","activity":\#(activity)}"#
    }

    static func completed(topic: String = "topic_a", message: String, delivery: String = "dlv_run") -> String {
        #"{"topic_id":"\#(topic)","message":\#(message),"delivery":\#(delivery),"context":null}"#
    }
}

/// 진행 중인 직원 답(스트리밍) 하나를 대화에 더하는 장면.
func runningScene(_ server: MockHejoServer, secondsAgo: Int = 12) {
    let created = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(secondsAgo)))
    server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
        Fixture.message("msg_u1", seq: 1, user: true, text: "처음 질문"),
        Fixture.message("msg_run", seq: 2, text: "", state: "streaming", delivery: "dlv_run", created: created),
    ])))
}

// 각 시험이 메인 액터에서 터미널 전체를 열고 이벤트를 소비한다. 같은 묶음의 창 준비가
// 활동 51건을 처리하는 시험과 경쟁하지 않게 한다. 이벤트 수와 대기 한도는 그대로 둔다.
@Suite(.serialized) @MainActor struct ControlInventoryMessageTests {
    // H1: 허락 카드 한 번 허락·이 주제에서 항상·거절 → POST /pending/{id}/respond {choice}, 카드가 닫히고 허락이면 그 답에 CLEARED. 409면 '이미 응답됨'.
    @Test func h1_approvalChoicesPostRespondClosesCardAndStampsCleared() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([
                Fixture.approval("pnd_1", topic: "topic_a"), Fixture.approval("pnd_2", topic: "topic_a"), Fixture.approval("pnd_3", topic: "topic_a"),
            ])))
            for (id, choice) in [("pnd_1", "allow_once"), ("pnd_2", "deny")] {
                $0.plugin("POST", "/pending/\(id)/respond", .ok(#"{"id":"\#(id)","kind":"approval","state":"resolved","choice":"\#(choice)","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
            }
            $0.plugin("POST", "/pending/pnd_3/respond", .error(409, code: "already_resolved", message: "이미 응답됨"))
        }
        let m = h.model
        #expect(await waitUntil { m.pendingForSelectedTopic.count == 3 })
        let items = m.pendingForSelectedTopic
        await m.perform(.respondApproval(items[0], .allowOnce))
        #expect(h.server.sent("POST", "/pending/pnd_1/respond").first?.json["choice"] == .string("allow_once"))
        #expect(m.pendingForSelectedTopic.map(\.id) == ["pnd_2", "pnd_3"])

        await m.perform(.respondApproval(items[1], .deny))
        #expect(h.server.sent("POST", "/pending/pnd_2/respond").first?.json["choice"] == .string("deny"))

        await m.perform(.respondApproval(items[2], .allowAlwaysTopic))
        #expect(h.server.sent("POST", "/pending/pnd_3/respond").first?.json["choice"] == .string("allow_always_topic"))
        #expect(m.notice == "이미 응답된 요청이에요.")
        #expect(m.pendingForSelectedTopic.isEmpty)

        // 허락한 일의 답에는 CLEARED 도장이 붙는다(message.completed의 cleared).
        h.server.emit("message.completed", id: "e-1", data: EventJSON.completed(
            message: Fixture.message("msg_a1", seq: 2, text: "표로 정리했어요", cleared: true),
            delivery: Fixture.delivery("dlv_msg_a1", message: "msg_u1", state: "done")))
        #expect(await waitUntil { m.messages.items.first { $0.id == "msg_a1" }?.cleared == true })
    }

    // H1: '이 직원은 항상' → {choice: allow_always_topic, scope: agent}. 직원 단위로 허용할 수 없는 요청(`agent_grant` 없음)에는 요청이 나가지 않는다.
    // 다른 버튼의 본문에는 `scope`가 없다(d7a1a6d8 REQ-01, 계약 6절 **직원 단위 허용**).
    @Test func h1_agentScopeIsSentOnlyForGrantableTools() async throws {
        let grant = #","agent_grant":{"server":"example-notes","tool":"delete_page"}}"#
        func grantable(_ id: String) -> String { String(Fixture.approval(id, topic: "topic_a").dropLast()) + grant }
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([
                grantable("pnd_1"), grantable("pnd_2"), Fixture.approval("pnd_3", topic: "topic_a"),
            ])))
            $0.plugin("POST", "/pending/pnd_1/respond", .ok(#"{"id":"pnd_1","kind":"approval","state":"resolved","choice":"allow_always_topic","scope":"agent","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
            $0.plugin("POST", "/pending/pnd_2/respond", .ok(#"{"id":"pnd_2","kind":"approval","state":"resolved","choice":"allow_always_topic","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        defer { h.cleanup() }
        let m = h.model
        try #require(await waitUntil { m.pendingForSelectedTopic.count == 3 })
        let items = m.pendingForSelectedTopic
        await m.perform(.respondApproval(items[0], .allowAlwaysTopic, scope: .agent))
        #expect(h.server.sent("POST", "/pending/pnd_1/respond").map(\.json) == [["choice": .string("allow_always_topic"), "scope": .string("agent")]])
        await m.perform(.respondApproval(items[1], .allowOnce, scope: .agent))
        #expect(h.server.sent("POST", "/pending/pnd_2/respond").isEmpty)
        await m.perform(.respondApproval(items[1], .allowAlwaysTopic))
        #expect(h.server.sent("POST", "/pending/pnd_2/respond").map(\.json) == [["choice": .string("allow_always_topic")]])
        await m.perform(.respondApproval(items[2], .allowAlwaysTopic, scope: .agent))
        #expect(h.server.sent("POST", "/pending/pnd_3/respond").isEmpty)
        #expect(m.pendingForSelectedTopic.map(\.id) == ["pnd_3"])
    }

    // H1: 버튼은 `agent_grant`가 있고 `choices`에 주제 허용이 있을 때만 하나 늘고, 나머지 버튼의 순서와 이름은 그대로다. 설명은 직원·도구·범위·취소하는 곳을 말한다.
    @Test func h1_agentButtonAppearsOnlyWhenOffered() async {
        func approval(_ choices: [ApprovalChoice], grant: Bool, tool: String? = nil) -> ApprovalPending {
            var item = ApprovalPending(
                id: "pnd", projectID: "proj_a", topicID: "topic_a", flightCode: "HJ001", profile: "atlas", deliveryID: "dlv",
                toolName: tool, command: "cmd", description: "설명", choices: choices, createdAt: Fixture.ts)
            if grant { item.agentGrant = AgentGrantOffer(server: "example-notes", tool: "delete_page") }
            return item
        }
        func titles(_ item: ApprovalPending) -> [String] {
            PendingCard.options(for: item).map { PendingCard.title($0.choice, scope: $0.scope, item: .approval(item), selectedTopicID: "topic_a") }
        }
        let all: [ApprovalChoice] = [.allowOnce, .allowAlwaysTopic, .deny]
        #expect(titles(approval(all, grant: true)) == ["한 번 허락", "이 주제에서 항상", "이 직원은 항상", "거절"])
        #expect(titles(approval(all, grant: false)) == ["한 번 허락", "이 주제에서 항상", "거절"])
        #expect(titles(approval([.allowOnce, .deny], grant: true)) == ["한 번 허락", "거절"])
        #expect(titles(approval(all, grant: true, tool: "browser_vault")) == ["거절"], "결제로 막힌 요청")

        let help = PendingCard.agentGrantHelp(AgentGrantOffer(server: "example-notes", tool: "delete_page"), name: "Atlas")
        for part in ["Atlas", "example-notes", "delete_page", "다른 대화에서도", "작업 승인", "취소"] { #expect(help.contains(part), "\(part)") }

        // 버튼이 넷이어도 카드의 가장 좁은 폭을 넘지 않는다.
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let card = PendingCard(item: .approval(approval(all, grant: true)), members: [], model: h.model)
        for width in [316, BubbleMetrics.minimumCardWidth] {
            #expect(ViewProbe.reportedSize(of: card, proposedWidth: width).width <= width)
        }
    }

    // H2: 질문 카드 → 모든 qid를 담은 answers 전송, multi_select는 `, `로 결합, 답하지 않은 칸은 null.
    @Test func h2_questionAnswersCoverEveryQidAndJoinMultiSelect() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([Fixture.question("pnd_q", project: "proj_a", topic: "topic_a")])))
            $0.plugin("POST", "/pending/pnd_q/respond", .ok(#"{"id":"pnd_q","kind":"question","state":"resolved","answers":{"q1":"월별, 카테고리별","q2":null},"resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        let m = h.model
        #expect(await waitUntil { m.pendingForSelectedTopic.count == 1 })
        guard case .question(let question) = m.pendingForSelectedTopic[0] else { Issue.record("질문이 아니다"); return }
        var answer = QuestionAnswers.toggled(current: nil, choice: "월별", multiSelect: true)
        answer = QuestionAnswers.toggled(current: answer, choice: "카테고리별", multiSelect: true)
        let payload = QuestionAnswers.payload(for: question, answers: ["q1": answer])
        #expect(payload["q1"] == "월별, 카테고리별")
        await m.perform(.respondQuestion(m.pendingForSelectedTopic[0], answers: payload))
        let post = h.server.sent("POST", "/pending/pnd_q/respond")
        #expect(post.count == 1)
        #expect(post[0].json["answers"] == .object(["q1": .string("월별, 카테고리별"), "q2": .null]))
        #expect(m.pendingForSelectedTopic.isEmpty)
    }

    @Test func h2_singleChoiceWithCommaIsOneOption() {
        let answer = QuestionAnswers.toggled(current: nil, choice: "서울, 부산", multiSelect: false)
        #expect(QuestionAnswers.isSelected(current: answer, choice: "서울, 부산"))
        #expect(!QuestionAnswers.isSelected(current: answer, choice: "서울"))
        #expect(QuestionAnswers.toggled(current: answer, choice: "대전", multiSelect: false) == ["대전"])
    }

    @Test func h2_multiChoiceWithCommaSurvivesTopicSwitchAndDeselectsAsOne() async throws {
        let h = await TerminalHarness.make { server in
            let card = Fixture.question("pnd_q", topic: "topic_a")
                .replacingOccurrences(of: #""월별","카테고리별""#, with: #""서울, 부산","서울","대전""#)
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([card])))
            server.plugin("POST", "/pending/pnd_q/respond", .ok(#"{"id":"pnd_q","kind":"question","state":"resolved","answers":{"q1":"대전","q2":"메모, 그대로"},"resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        defer { h.cleanup() }
        let model = h.model
        try #require(await waitUntil { model.pendingForSelectedTopic.count == 1 })
        let item = try #require(model.pendingForSelectedTopic.first)
        guard case .question(let question) = item else { Issue.record("질문이 아니다"); return }
        let first = QuestionAnswers.toggled(current: nil, choice: "서울, 부산", multiSelect: true)
        let cleared = QuestionAnswers.toggled(current: first, choice: "서울, 부산", multiSelect: true)
        #expect(QuestionAnswers.payload(for: question, answers: ["q1": cleared, "q2": [""]]) == ["q1": nil, "q2": nil])
        let both = QuestionAnswers.toggled(current: first, choice: "대전", multiSelect: true)
        model.updateAnswers(["q1": both, "q2": ["메모, 그대로"]], for: item)
        await model.perform(.selectTopic("topic_b"))
        #expect(model.pendingForSelectedTopic.isEmpty)
        await model.perform(.selectTopic("topic_a"))
        try #require(await waitUntil { model.pendingForSelectedTopic == [item] })
        var answers = model.answers(for: item)
        #expect(QuestionAnswers.isSelected(current: answers["q1"], choice: "서울, 부산"))
        #expect(!QuestionAnswers.isSelected(current: answers["q1"], choice: "서울"))
        answers["q1"] = QuestionAnswers.toggled(current: answers["q1"], choice: "서울, 부산", multiSelect: true)
        await model.perform(.respondQuestion(item, answers: QuestionAnswers.payload(for: question, answers: answers)))
        let posts = h.server.sent("POST", "/pending/pnd_q/respond")
        #expect(posts.map(\.json) == [["answers": .object(["q1": .string("대전"), "q2": .string("메모, 그대로")])]])
        #expect(model.pendingForSelectedTopic.isEmpty)
    }

    // H2: 카드가 열린 채 대화창에 직접 답하면 글을 끼워 넣고 그 글을 카드의 답으로 보내 카드를 닫는다.
    @Test func h2_directReplyAnswersAndClosesOpenQuestion() async {
        let h = await directReplyHarness(asker: "atlas", state: "running")
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.pendingForSelectedTopic.count == 1 })
        m.setDraftText("둘 다 말고 분기별로")
        #expect(await m.sendDraft(mode: .queue) == true)
        let sent = h.server.sent("POST", "/topics/topic_a/messages")
        #expect(sent.count == 1)
        #expect(sent.first?.json["mode"] == .string("steer"))
        let reply = JSONValue.string(QuestionAnswers.directReply("둘 다 말고 분기별로"))
        #expect(h.server.sent("POST", "/pending/pnd_q/respond").map(\.json) == [["answers": .object(["q1": reply, "q2": reply])]])
        #expect(m.pendingForSelectedTopic.isEmpty)
    }

    // H2: 다른 직원의 질문이거나 글이 진행 중인 답에 들어가지 않았으면 카드를 건드리지 않는다.
    @Test(arguments: [("nova", "running"), ("atlas", "queued")])
    func h2_directReplyLeavesUnrelatedQuestionOpen(asker: String, state: String) async {
        let h = await directReplyHarness(asker: asker, state: state)
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.pendingForSelectedTopic.count == 1 })
        m.setDraftText("다른 이야기")
        #expect(await m.sendDraft() == true)
        #expect(h.server.sent("POST", "/pending/pnd_q/respond").isEmpty)
        #expect(m.pendingForSelectedTopic.count == 1)
    }

    private func directReplyHarness(asker: String, state: String) async -> TerminalHarness {
        await TerminalHarness.make {
            let question = Fixture.question("pnd_q", topic: "topic_a").replacingOccurrences(of: "\"profile\":\"nova\"", with: "\"profile\":\"\(asker)\"")
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([question])))
            $0.plugin("POST", "/topics/topic_a/messages", .created(Fixture.sendResult(
                message: Fixture.message("msg_u9", seq: 9, user: true, text: "답"),
                deliveries: [Fixture.delivery("dlv_9", message: "msg_u9", state: state)])))
            $0.plugin("POST", "/pending/pnd_q/respond", .ok(#"{"id":"pnd_q","kind":"question","state":"resolved","answers":{"q1":"답","q2":"답"},"resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
    }

    // H3: 위로 스크롤 → 더 오래된 페이지를 한 번만 요청하고 앞에 붙인다(보이던 내용 유지).
    @Test func h3_scrollUpRequestsOlderPageOnceAndPrepends() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages") { request in
                request.query["before"] == "cur_m1"
                    ? .ok(Fixture.page([Fixture.message("msg_old", seq: 0, user: true, text: "아주 예전 질문")]))
                    : .ok(Fixture.page([Fixture.message("msg_u1", seq: 1, user: true, text: "처음 질문"), Fixture.message("msg_a1", seq: 2, text: "답")], before: "cur_m1"))
            }
        }
        let m = h.model
        await m.perform(.selectTopic("topic_b"))
        await m.perform(.selectTopic("topic_a"))
        #expect(await waitUntil { m.messages.hasMoreAbove })
        for _ in 0..<3 { await m.perform(.messageRowAppeared("msg_u1")) }
        #expect(await waitUntil { m.messages.items.count == 3 })
        #expect(h.server.sent("GET", "/topics/topic_a/messages").filter { $0.query["before"] == "cur_m1" }.count == 1)
        #expect(m.messages.items.map(\.id) == ["msg_old", "msg_u1", "msg_a1"])
    }

    // H3: 위쪽 불러오기가 실패하면 보이던 대화는 그대로 두고, 재시도는 실패한 쪽만 다시 요청한다.
    @Test func h3_retryMessagesRefetchesOnlyTheFailedOlderPage() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages") { request in
                request.query["before"] == "cur_m1"
                    ? .error(500, code: "internal_error", message: "잠시 오류")
                    : .ok(Fixture.page([Fixture.message("msg_u1", seq: 1, user: true, text: "처음 질문")], before: "cur_m1"))
            }
        }
        let m = h.model
        await m.perform(.messageRowAppeared("msg_u1"))
        #expect(await waitUntil { m.messages.failure != nil })
        #expect(m.messages.items.map(\.id) == ["msg_u1"])
        h.server.plugin("GET", "/topics/topic_a/messages") { request in
            request.query["before"] == "cur_m1"
                ? .ok(Fixture.page([Fixture.message("msg_old", seq: 0, user: true, text: "예전")])) : .ok(Fixture.page([]))
        }
        await m.perform(.retryMessages)
        #expect(await waitUntil { m.messages.items.map(\.id) == ["msg_old", "msg_u1"] })
    }

    // H4: 작업 줄 → message.activity 이벤트로 최신 활동 문구가 바뀐다(같은 id는 합침). 중지 버튼은 없고(아래 h4_workLineHasNoStopButton) 중지는 I4가 한다.
    @Test func h4_workLineFollowsActivityEvents() async {
        let h = await TerminalHarness.make {
            runningScene($0)
            $0.plugin("POST", "/topics/topic_a/interrupt", .ok(#"{"interrupted":["dlv_run"]}"#))
        }
        let m = h.model
        let running = { m.messages.items.first { $0.id == "msg_run" } }
        #expect(m.isRunning && m.runningProfiles == ["atlas"])
        #expect(ActivityText.workLine(activities: running()?.activities ?? [], hasText: false) == "답변을 준비하고 있습니다")
        #expect(ActivityText.elapsedSeconds(since: running()?.createdAt ?? "", now: Date()) ?? 0 >= 12)

        h.server.emit("message.activity", id: "e-1", data: EventJSON.activity(message: "msg_run", Fixture.activity("act_1", name: "web_search", context: "레퍼런스 검색", state: "running", ended: nil)))
        #expect(await waitUntil { running()?.activities.count == 1 })
        #expect(ActivityText.workLine(activities: running()?.activities ?? [], hasText: false) == "도구 사용 중 · web_search · 레퍼런스 검색")

        // 같은 id는 같은 활동의 갱신이라 늘지 않고, 다음 활동(스킬)이 시작하면 문구가 바뀐다.
        h.server.emit("message.activity", id: "e-2", data: EventJSON.activity(message: "msg_run", Fixture.activity("act_1", name: "web_search", context: "레퍼런스 검색", state: "done")))
        h.server.emit("message.activity", id: "e-3", data: EventJSON.activity(message: "msg_run", Fixture.activity("act_2", kind: "skill", name: "skill_view", state: "running", ended: nil)))
        #expect(await waitUntil { running()?.activities.count == 2 })
        #expect(running()?.activities.first?.state == .done)
        #expect(ActivityText.workLine(activities: running()?.activities ?? [], hasText: false) == "스킬 읽는 중")   // context가 없으면 도구 이름을 스킬 이름처럼 보이지 않는다

        // 활동 이벤트만으로는 중지 요청이 나가지 않는다(작업 줄에는 중지 동작이 없다).
        #expect(!m.isStopRequested("atlas"))
        #expect(h.server.sent("POST", "/topics/topic_a/interrupt").isEmpty)
        #expect(ActivityText.stopRequestedText == "중지를 요청했어요")
    }

    // H4: 작업 줄에는 중지 버튼이 없다. 작업 줄은 보여 주기만 하고(중지 콜백 없이 만들어진다), 소스에 중지 버튼 이름표(`workline.stop`·`… 중지`)가 없으며,
    // 중지 동작은 대응표에서 H4가 아니라 I4(`stopAll`)가 맡는다. 실제 화면의 AX 확인은 scripts/ui-smoke(작업 줄에 정지 버튼 없음).
    @Test func h4_workLineHasNoStopButton() async throws {
        let h = await TerminalHarness.make { runningScene($0) }
        defer { h.cleanup() }
        let m = h.model
        guard let running = m.messages.items.first(where: { $0.id == "msg_run" }) else { Issue.record("진행 중 답이 없다"); return }
        // 중지 콜백 없이 만들 수 있고 그려진다(콜백이 필요하면 이 줄이 컴파일되지 않는다).
        for stopRequested in [false, true] {
            let height = ViewProbe.fittingHeight(of: WorkLine(message: running, name: "Atlas", stopRequested: stopRequested), width: 360)
            #expect(height > 0 && height < 30, "작업 줄은 한 줄 높이다: \(height)")
        }
        let activity = try SourceFiles.terminalView("ActivityViews.swift")
        let chat = try SourceFiles.terminalView("ChatView.swift")
        let gate = try SourceFiles.terminalView("FlightGate.swift")
        let runway = try SourceFiles.terminalView("FlightRunway.swift")
        for source in [activity, chat, gate, runway] {
            #expect(!source.contains("workline.stop"))
            #expect(!source.contains("stop.fill"))
            #expect(!source.contains(".stopAgent"))
            #expect(!source.contains(" 중지\""))
        }
        // H4는 동작이 없고, 중지는 I4(stopAll)만 부른다.
        #expect(TerminalControlMap.actions["H4"]?.isEmpty == true)
        #expect(TerminalControlMap.actions["I4"] == [.stopAll])
        #expect(!TerminalAction.Name.allCases.map(\.rawValue).contains("stopAgent"))
        h.server.plugin("POST", "/topics/topic_a/interrupt", .ok(#"{"interrupted":["dlv_run"]}"#))
        await m.perform(.stopAll)
        #expect(h.server.sent("POST", "/topics/topic_a/interrupt").count == 1)
        #expect(m.isStopRequested("atlas"))
    }

    // H4: 활동은 최대 50개이고 넘치면 오래된 것부터 버린다(이벤트로 합친다).
    @Test func h4_activitiesAreCappedAtFiftyOldestDropped() async {
        let h = await TerminalHarness.make { runningScene($0) }
        let m = h.model
        for index in 1...51 {
            h.server.emit("message.activity", id: "e-\(index)", data: EventJSON.activity(message: "msg_run", Fixture.activity("act_\(index)", name: "tool_\(index)", state: "done")))
        }
        #expect(await waitUntil { m.messages.items.first { $0.id == "msg_run" }?.activitiesTruncated == true })
        let activities = m.messages.items.first { $0.id == "msg_run" }?.activities ?? []
        #expect(activities.count == 50 && activities.first?.id == "act_2" && activities.last?.id == "act_51")
    }

    // H5: 끝난 답 아래 '도구 N개 · 스킬 M개 사용' → 펼치면 순서대로 이름·요약·상태·걸린 시간, 다른 주제에 다녀와 다시 열어도 같다(저장된 활동).
    @Test func h5_usageListSummarizesExpandsAndSurvivesReopen() async {
        let h = await TerminalHarness.make()
        let m = h.model
        func answer() -> Message? { m.messages.items.first { $0.id == "msg_a1" } }
        #expect(ActivityText.usageSummary(answer()?.activities ?? []) == "도구 1개 · 스킬 1개 사용")
        #expect(!m.expandedActivities.contains("msg_a1"))
        await m.perform(.toggleActivityList(messageID: "msg_a1"))
        #expect(m.expandedActivities.contains("msg_a1"))
        let rows = (answer()?.activities ?? []).map { ($0.label, $0.context ?? "", ActivityText.stateLabel($0.state), ActivityText.duration(of: $0) ?? "") }
        #expect(rows.count == 2)
        #expect(rows[0] == ("web_search", "경쟁 사이트 비교", "완료", "2초"))
        #expect(rows[1] == ("skill_view", "screenshot-compare", "완료", "5초"))

        await m.perform(.selectTopic("topic_b"))
        await m.perform(.selectTopic("topic_a"))
        #expect(await waitUntil { h.server.sent("GET", "/topics/topic_a/messages").count == 2 && answer() != nil })
        #expect(answer()?.activities.map(\.id) == ["act_1", "act_2"])
        await m.perform(.toggleActivityList(messageID: "msg_a1"))
        #expect(!m.expandedActivities.contains("msg_a1"))
    }

    // H6: 메시지 문맥 메뉴 '복사' → 본문이 클립보드에 들어가고 서버 요청은 없다.
    @Test func h6_copyMessagePutsTextOnClipboardWithoutRequests() async {
        let h = await TerminalHarness.make()
        let m = h.model
        let clipboard = RecordingClipboard()
        m.clipboard = clipboard
        let before = h.server.requests.count
        await m.perform(.copyMessage(messageID: "msg_a1"))
        await m.perform(.copyMessage(messageID: "msg_u1"))
        await m.perform(.copyMessage(messageID: "msg_없음"))
        #expect(clipboard.copied == ["표로 정리했어요", "처음 질문"])
        #expect(h.server.requests.count == before)
    }

    // H7: 실패한 직원 답 아래 '다시 시도' → POST /deliveries/{id}/retry, 새 전달이 대기로 보이고 이전 실패 답은 그대로 남는다. 두 번 눌러도 한 번만.
    @Test func h7_retryFailedDeliveryPostsRetryOnceAndKeepsOldReply() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
                Fixture.message("msg_u1", seq: 1, user: true, text: "처음 질문"),
                Fixture.message("msg_f", seq: 2, text: "", state: "failed", delivery: "dlv_f"),
            ])))
            $0.plugin("POST", "/deliveries/dlv_f/retry", .created(Fixture.sendResult(
                message: Fixture.message("msg_u1", seq: 1, user: true, text: "처음 질문"),
                deliveries: [Fixture.delivery("dlv_new", message: "msg_u1", state: "queued")], rule: "retry")))
        }
        let m = h.model
        #expect(m.messages.items.last?.state == .failed)
        #expect(await m.perform(.retryDelivery(deliveryID: "dlv_f")) == nil)
        #expect(h.server.sent("POST", "/deliveries/dlv_f/retry").count == 1)
        #expect(m.retriedDeliveries.contains("dlv_f"))
        #expect(m.draft.deliveries.map(\.id) == ["dlv_new"])
        #expect(DeliveryStatusText.lines(deliveries: m.draft.deliveries, mode: .queue, members: m.crew).first?.contains("대기") == true)
        #expect(m.messages.items.last?.id == "msg_f" && m.messages.items.last?.state == .failed)
        _ = await m.perform(.retryDelivery(deliveryID: "dlv_f"))
        #expect(h.server.sent("POST", "/deliveries/dlv_f/retry").count == 1)

        // 다시 시도할 수 없는 전달은 409 문구.
        h.server.plugin("POST", "/deliveries/dlv_x/retry", .error(409, code: "delivery_not_retryable", message: "안 됨"))
        let busy = await m.perform(.retryDelivery(deliveryID: "dlv_x"))
        #expect(busy?.contains("실패한 전달만") == true)
    }

    // H8: 중지된 답 아래 '되돌리기 요청' → 지정 문구를 to:[그 직원]으로 POST /messages. 한 번만.
    @Test func h8_undoRequestSendsFixedTextToThatAgent() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
                Fixture.message("msg_u1", seq: 1, user: true, text: "처음 질문"),
                Fixture.message("msg_c", seq: 2, text: "여기까지 하다가", state: "cancelled", delivery: "dlv_c"),
            ])))
            $0.plugin("POST", "/topics/topic_a/messages", .created(Fixture.sendResult(
                message: Fixture.message("msg_u2", seq: 3, user: true, text: UndoRequest.text),
                deliveries: [Fixture.delivery("dlv_u", message: "msg_u2", state: "running")], rule: "mention")))
        }
        let m = h.model
        #expect(UndoRequest.text == "이미 바꾼 것을 먼저 목록으로 보여 주고, 확인 뒤 되돌려 줘")
        #expect(await m.perform(.requestUndo(messageID: "msg_c")) == nil)
        let post = h.server.sent("POST", "/topics/topic_a/messages")
        #expect(post.count == 1)
        #expect(post[0].json["text"] == .string(UndoRequest.text))
        #expect(post[0].json["to"] == .array([.string("atlas")]))
        if case .string(let id)? = post[0].json["client_message_id"] { #expect(UUID(uuidString: id) != nil) } else { Issue.record("client_message_id 없음") }
        #expect(m.undoRequested.contains("msg_c"))
        _ = await m.perform(.requestUndo(messageID: "msg_c"))
        #expect(h.server.sent("POST", "/topics/topic_a/messages").count == 1)
        // 끝난(중지되지 않은) 답에는 되돌리기를 보내지 않는다.
        _ = await m.perform(.requestUndo(messageID: "msg_u1"))
        #expect(h.server.sent("POST", "/topics/topic_a/messages").count == 1)
    }
}

// MARK: M1 메뉴 막대

@Suite @MainActor struct ControlInventoryMenuBarTests {
    // M1: 터미널 열기/닫기 · 펫 설정… · 종료 → 메뉴 항목이 눌리면 각자의 동작만 정확히 한 번 부르고, 토글은 맨 앞이면 숨기고 아니면 앞에 보인다.
    @Test func m1_menuBarItemsRouteToTheirActionsAndToggleFlips() {
        var calls: [MenuBarCommand] = []
        let router = MenuBarRouter(
            toggleTerminal: { calls.append(.toggleTerminal) }, showPetSettings: { calls.append(.showPetSettings) }, quit: { calls.append(.quit) })
        for command in MenuBarCommand.allCases { router.perform(command) }
        #expect(calls == [.toggleTerminal, .showPetSettings, .quit])
        #expect(MenuBarCommand.allCases.map(\.title) == ["터미널 열기/닫기", "펫 설정…", "HEJO 종료"])
        #expect(MenuBarCommand.showPetSettings.keyEquivalent == "," && MenuBarCommand.quit.keyEquivalent == "q")
        #expect(TerminalToggle.next(.front) == .hide)
        #expect([.closed, .minimized, .covered].allSatisfy { TerminalToggle.next($0) == .show })
        #expect(TerminalControlMap.menuBar["M1"] == MenuBarCommand.allCases)
    }
}
