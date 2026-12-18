// head-delegation(앱, V7.7): 위임 줄, 원래 주제에 보이는 대기 카드, 대신 쓴 지시의 환승 띠.
// 기대값 원본은 docs/changes/head-delegation/handoff.md 2절 REQ-HDG-05와 8절 T-DG-13~15다.
// 모의 서버(`MockHejoServer`)에 실제로 나간 요청과 모델 값·뷰의 순수 함수만 본다. 실제 키체인·`~/.hermes`·서버를 쓰지 않는다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

/// 위임 장면: 프로젝트 B(proj_b)의 유일한 구성원은 Kite(kite)라서 프로젝트 A(처음 선택)의 구성원에는 없다.
/// 헤드가 topic_a에서 넘긴 글로 Kite가 topic_z(HJ003)에서 허락을 묻는다(`origin.topic_id == topic_a`).
enum DelegationScene {
    static let originJSON = #"{"topic_id":"topic_a","project_id":"proj_a","message_id":"msg_u1"}"#

    static func approval(_ id: String = "pnd_o", origin: Bool = true) -> String {
        let originText = origin ? #","origin":\#(originJSON)"# : ""
        return #"{"id":"\#(id)","kind":"approval","state":"pending","project_id":"proj_b","topic_id":"topic_z","flight_code":"HJ003","profile":"kite","delivery_id":"dlv_z","tool_name":"terminal","command":"ls","description":"목록 보기","pattern_key":null,"choices":["allow_once","allow_always_topic","deny"],"created_at":"\#(Fixture.ts)"\#(originText)}"#
    }

    static func install(_ server: MockHejoServer, pending: [String] = [approval()]) {
        server.plugin("GET", "/projects") { request in
            if request.query["after"] == "cur_p2" {
                return .ok(Fixture.page([Fixture.project("proj_c", "블로그 연재", lead: nil, members: [Fixture.member("mira", "Mira", role: "writer")])]))
            }
            return .ok(Fixture.page([
                Fixture.project("proj_a", "랜딩 페이지"),
                Fixture.project("proj_b", "가계부 자동화", lead: nil, members: [Fixture.member("kite", "Kite", role: "researcher")]),
            ], after: "cur_p2"))
        }
        server.plugin("GET", "/projects/proj_b/topics", .ok(Fixture.page(
            [Fixture.topic("topic_z", project: "proj_b", title: "월 지출", no: 3, recipient: "kite")], counts: Fixture.counts)))
        server.plugin("GET", "/topics/topic_z", .ok(Fixture.topic("topic_z", project: "proj_b", title: "월 지출", no: 3, recipient: "kite")))
        server.plugin("GET", "/topics/topic_a", .ok(Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING")))
        server.plugin("GET", "/pending", .ok(Fixture.pendingList(pending)))
    }

    static func link(role: String, title: String = "월 지출", profile: String = "kite") -> DelegationLink {
        DelegationLink(id: "dlg_1", role: role, profile: profile, projectID: "proj_b", topicID: "topic_z", flightCode: "HJ003", title: title)
    }
}

@MainActor
@Suite("헤드 위임 채팅 화면(head-delegation, REQ-HDG-05)")
struct HeadDelegationChatTests {
    // MARK: T-DG-13 위임 줄(AC-01·04)

    @Test("T-DG-13 줄 문구: 넘김은 '넘긴 작업', 보고는 '자세히 보기', 제목이 비면 편명만")
    func delegationLabels() {
        #expect(DelegationLinksView.label(for: DelegationScene.link(role: "sent"), displayName: "Kite") == "넘긴 작업 · Kite의 HJ003 월 지출")
        #expect(DelegationLinksView.label(for: DelegationScene.link(role: "report"), displayName: "Kite") == "자세히 보기 · Kite의 HJ003 월 지출")
        #expect(DelegationLinksView.label(for: DelegationScene.link(role: "sent", title: ""), displayName: "Kite") == "넘긴 작업 · Kite의 HJ003")
        #expect(DelegationLinksView.label(for: DelegationScene.link(role: "report", title: "  "), displayName: "Kite") == "자세히 보기 · Kite의 HJ003")
        // 모르는 role은 보고가 아니므로 넘김 문구.
        #expect(DelegationLinksView.label(for: DelegationScene.link(role: "forwarded"), displayName: "Kite") == "넘긴 작업 · Kite의 HJ003 월 지출")
        #expect(DelegationLinksView.accessibilityID == "chat.delegation.link")
    }

    @Test("T-DG-13 직원 이름: 선택한 프로젝트 밖 직원도 모델이 아는 목록에서 찾고, 모르면 프로필 그대로")
    func delegationNamesUseKnownMembers() async {
        let harness = await TerminalHarness.make { DelegationScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(model.selectedProjectID == "proj_a")
        #expect(!model.crew.contains { $0.profile == "kite" }, "Kite는 선택한 프로젝트 구성원이 아니다")
        #expect(StaffNames.displayName(of: "kite", model: model) == "Kite")
        #expect(StaffNames.displayName(of: "atlas", model: model) == "Atlas")
        #expect(StaffNames.displayName(of: "ghost", model: model) == "ghost")
        let name = StaffNames.displayName(of: "kite", model: model)
        #expect(DelegationLinksView.label(for: DelegationScene.link(role: "report"), displayName: name) == "자세히 보기 · Kite의 HJ003 월 지출")
        // 위임 줄 뷰가 그려진다(줄 둘).
        let links = [DelegationScene.link(role: "sent"), DelegationLink(id: "dlg_2", role: "report", profile: "ghost", projectID: "proj_b", topicID: "topic_z", flightCode: "HJ004", title: "")]
        #expect(ViewProbe.fittingHeight(of: DelegationLinksView(links: links, model: model), width: 360) > 20)
    }

    @Test("T-DG-13 줄 누르기(openTopic): 그 프로젝트의 그 주제로 간다")
    func pressingLinkOpensTopic() async {
        let harness = await TerminalHarness.make { DelegationScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        let link = DelegationScene.link(role: "sent")
        #expect(await model.openTopic(id: link.topicID))
        #expect(model.selectedProjectID == "proj_b")
        #expect(await waitUntil { model.selectedTopicID == "topic_z" })
        #expect(harness.server.sent("GET", "/topics/topic_z").count >= 1)
    }

    @Test("T-DG-13 주제를 읽지 못하면 안내를 띄우고 선택은 그대로다(AC-04)")
    func failedOpenKeepsSelection() async {
        let harness = await TerminalHarness.make {
            DelegationScene.install($0)
            $0.plugin("GET", "/topics/topic_gone", .error(404, code: "topic_not_found", message: "없는 주제"))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(model.notice == nil)
        #expect(await model.openTopic(id: "topic_gone") == false)
        #expect(harness.server.sent("GET", "/topics/topic_gone").count == 1)
        #expect(model.notice != nil)
        #expect(model.selectedProjectID == "proj_a" && model.selectedTopicID == "topic_a")
    }

    // MARK: T-DG-14 원래 주제에 보이는 대기 카드(AC-02)

    @Test("T-DG-14 다른 주제의 대기가 원래 주제에 보이고, 답하면 요청 1건으로 두 주제에서 모두 사라진다")
    func originPendingShowsAndResolvesOnce() async throws {
        let harness = await TerminalHarness.make {
            DelegationScene.install($0)
            $0.plugin("POST", "/pending/pnd_o/respond", .ok(#"{"id":"pnd_o","kind":"approval","state":"resolved","choice":"allow_once","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        defer { harness.cleanup() }
        let model = harness.model
        // 원래 주제(topic_a)에서: 카드가 보이고 "에서 요청" 줄이 붙는다.
        #expect(await waitUntil { model.pendingForSelectedTopic.map(\.id) == ["pnd_o"] })
        let item = try #require(model.pendingForSelectedTopic.first)
        #expect(item.topicID == "topic_z" && item.origin?.topicID == "topic_a")
        #expect(PendingCard.showsOrigin(item, selectedTopicID: model.selectedTopicID))
        let name = StaffNames.displayName(of: item.profile, model: model)
        #expect(PendingCard.originText(item, displayName: name) == "Kite · HJ003에서 요청")
        #expect(PendingCard.responseHint(item) == "아래 작업을 여기서 허락하거나 거절할 수 있어요.")
        #expect(PendingCard.title(.allowAlwaysTopic, item: item, selectedTopicID: model.selectedTopicID) == "HJ003에서 항상")
        #expect(!PendingCard.showsOrigin(item, selectedTopicID: "topic_other"))
        #expect(PendingCard.originButtonTitle == "그 대화 보기")
        // 머리의 직원은 이 주제의 직원 그대로다(넘긴 일의 대기를 낸 다른 프로젝트 직원을 쓰지 않아 비지 않는다).
        let topic = try #require(model.selectedTopic)
        let expected = model.selectedProject?.members.first { $0.profile == (topic.defaultRecipient?.profile ?? topic.agents.first) }
        #expect(expected != nil)
        #expect(ChatBoardingPass.recipient(topic: topic, project: model.selectedProject, model: model) == expected)

        // 대기의 주제(topic_z)에서: 카드는 보이지만 그 줄은 없다.
        #expect(await model.openTopic(id: "topic_z"))
        #expect(await waitUntil { model.selectedTopicID == "topic_z" })
        #expect(model.pendingForSelectedTopic.map(\.id) == ["pnd_o"])
        #expect(!PendingCard.showsOrigin(item, selectedTopicID: model.selectedTopicID))
        #expect(PendingCard.title(.allowAlwaysTopic, item: item, selectedTopicID: model.selectedTopicID) == "이 주제에서 항상")

        // 원래 주제로 돌아와 기존 응답 경로로 답한다.
        #expect(await model.openTopic(id: "topic_a"))
        #expect(await waitUntil { model.selectedTopicID == "topic_a" })
        #expect(model.pendingForSelectedTopic.map(\.id) == ["pnd_o"])
        await model.perform(.respondApproval(item, .allowOnce))
        let posts = harness.server.sent("POST", "/pending/pnd_o/respond")
        #expect(posts.count == 1)
        #expect(posts.first?.json["choice"] == .string("allow_once"))
        #expect(model.pendingForSelectedTopic.isEmpty)
        #expect(model.pending.items(forTopic: "topic_a").isEmpty)
        #expect(model.pending.items(forTopic: "topic_z").isEmpty)
    }

    @Test("헤드에서 메일 발송 방향별로 한 번만 응답하고, 처리 중이거나 닫힌 카드의 중복 선택을 무시한다")
    func mailDecisionsFromOrigin() async throws {
        func mail(_ id: String, _ direction: String) -> String {
            #"{"id":"\#(id)","kind":"approval","state":"pending","project_id":"proj_b","topic_id":"topic_z","flight_code":"HJ003","profile":"kite","delivery_id":"dlv_z","tool_name":"mail","command":"\#(direction)","description":"메일 발송","pattern_key":null,"choices":["allow_once","deny"],"created_at":"\#(Fixture.ts)","origin":\#(DelegationScene.originJSON)}"#
        }
        let outgoing = "/pending/pnd_work/respond"
        let incoming = "/pending/pnd_personal/respond"
        let harness = await TerminalHarness.make {
            DelegationScene.install($0, pending: [mail("pnd_work", "회사 → 개인"), mail("pnd_personal", "개인 → 회사")])
            $0.plugin("POST", outgoing, .ok(#"{"id":"pnd_work","kind":"approval","state":"resolved","choice":"allow_once","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
            $0.plugin("POST", incoming, .ok(#"{"id":"pnd_personal","kind":"approval","state":"resolved","choice":"deny","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        defer { harness.cleanup() }
        let model = harness.model
        let server = harness.server
        #expect(await waitUntil { model.pendingForSelectedTopic.map(\.id) == ["pnd_work", "pnd_personal"] })
        let work = try #require(model.pendingForSelectedTopic.first)
        let personal = try #require(model.pendingForSelectedTopic.last)
        #expect(model.selectedTopicID == "topic_a")
        #expect(model.pending.items(forTopic: "topic_z") == [work, personal])
        #expect(server.writes.isEmpty)

        let gate = server.gate("POST", outgoing)
        let first = Task { await model.perform(.respondApproval(work, .allowOnce)) }
        #expect(await waitUntil { server.sent("POST", outgoing).count == 1 })
        let duplicate = Task { await model.perform(.respondApproval(work, .deny)) }
        await model.perform(.respondApproval(personal, .deny))
        #expect(model.pendingForSelectedTopic == [work])
        #expect(model.pending.items(forTopic: "topic_z") == [work])
        await model.perform(.respondApproval(personal, .allowOnce))
        gate.open()
        _ = await first.value
        _ = await duplicate.value
        #expect(server.sent("POST", outgoing).map(\.json) == [["choice": .string("allow_once")]])
        #expect(server.sent("POST", incoming).map(\.json) == [["choice": .string("deny")]])
        #expect(model.pendingForSelectedTopic.isEmpty)
        #expect(model.pending.items(forTopic: "topic_z").isEmpty)
    }

    @Test("응답 전송이 실패하면 두 주제의 카드를 유지하고 사용자가 다시 선택할 수 있다")
    func retryOriginDecisionAfterFailure() async throws {
        let path = "/pending/pnd_o/respond"
        let harness = await TerminalHarness.make {
            DelegationScene.install($0)
            $0.plugin("POST", path, .failure(.notConnectedToInternet))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.pendingForSelectedTopic.count == 1 })
        let item = try #require(model.pendingForSelectedTopic.first)
        await model.perform(.respondApproval(item, .allowOnce))
        #expect(model.pendingForSelectedTopic == [item])
        #expect(model.pending.items(forTopic: "topic_z") == [item])
        #expect(model.notice != nil)
        harness.server.plugin("POST", path, .ok(#"{"id":"pnd_o","kind":"approval","state":"resolved","choice":"deny","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        await model.perform(.respondApproval(item, .deny))
        #expect(harness.server.sent("POST", path).map { $0.json["choice"] } == [.string("allow_once"), .string("deny")])
        #expect(model.pending.items.isEmpty)
    }

    @Test("헤드에서 문서 구조 질문 전송 실패 후 재연결하면 미해결 질문만 다시 답할 수 있다")
    func retryQuestionFromOrigin() async throws {
        let question = #"{"id":"pnd_q","kind":"question","state":"pending","project_id":"proj_b","topic_id":"topic_z","flight_code":"HJ003","profile":"kite","delivery_id":"dlv_z","questions":[{"qid":"column","question":"비고 열을 추가할까요?","choices":["추가","유지"],"multi_select":false}],"created_at":"\#(Fixture.ts)","origin":\#(DelegationScene.originJSON)}"#
        let path = "/pending/pnd_q/respond"
        let approval = "/pending/pnd_o/respond"
        let harness = await TerminalHarness.make {
            DelegationScene.install($0, pending: [question, DelegationScene.approval()])
            $0.plugin("POST", path, .failure(.notConnectedToInternet))
            $0.plugin("POST", approval, .ok(#"{"id":"pnd_o","kind":"approval","state":"resolved","choice":"deny","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        defer { harness.cleanup() }
        let model = harness.model
        let server = harness.server
        #expect(await waitUntil { model.pendingForSelectedTopic.count == 2 })
        let item = try #require(model.pendingForSelectedTopic.first { $0.id == "pnd_q" })
        let other = try #require(model.pendingForSelectedTopic.first { $0.id == "pnd_o" })
        #expect(PendingCard.showsOrigin(item, selectedTopicID: model.selectedTopicID))
        #expect(PendingCard.responseHint(item) == "작업에 필요한 질문에 여기서 답할 수 있어요.")
        await model.perform(.respondApproval(other, .deny))
        await model.perform(.respondQuestion(item, answers: ["column": "추가"]))
        #expect(model.notice != nil)
        #expect(model.pendingForSelectedTopic == [item])
        #expect(model.pending.items(forTopic: "topic_z") == [item])
        let reads = server.sent("GET", "/pending").count
        server.plugin("GET", "/pending", .ok(Fixture.pendingList([question])))
        server.plugin("POST", path, .ok(#"{"id":"pnd_q","kind":"question","state":"resolved","answers":{"column":"유지"},"resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        await model.perform(.reconnect)
        #expect(await waitUntil { server.sent("GET", "/pending").count > reads && model.pendingForSelectedTopic == [item] })
        #expect(model.selectedTopicID == "topic_a")
        #expect(server.sent("POST", path).count == 1)
        await model.perform(.respondApproval(other, .allowOnce))
        await model.perform(.respondQuestion(item, answers: ["column": "유지"]))
        await model.perform(.respondQuestion(item, answers: ["column": "추가"]))
        #expect(server.sent("POST", approval).map(\.json) == [["choice": .string("deny")]])
        #expect(server.sent("POST", path).map { $0.json["answers"] } == [
            .object(["column": .string("추가")]), .object(["column": .string("유지")]),
        ])
        #expect(model.pending.items.isEmpty)
    }

    @Test("헤드에서 보고 실패를 다시 시도하면 직원 작업을 다시 보내지 않고 보고 전달만 요청한다")
    func retryReportFromOrigin() async throws {
        let request = Fixture.message("msg_u1", seq: 1, user: true, text: "중복 행을 정리해 줘")
        let link = #","delegations":[{"id":"dlg_1","role":"report","profile":"kite","project_id":"proj_b","topic_id":"topic_z","flight_code":"HJ003","title":"월 지출"}]}"#
        let failed = Fixture.message("msg_f", seq: 2, text: "", state: "failed", delivery: "dlv_report")
        let harness = await TerminalHarness.make {
            DelegationScene.install($0, pending: [])
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([request, String(failed.dropLast()) + link])))
            $0.plugin("POST", "/deliveries/dlv_report/retry", .created(Fixture.sendResult(
                message: request, deliveries: [Fixture.delivery("dlv_next", message: "msg_u1", state: "queued")], rule: "retry")))
        }
        defer { harness.cleanup() }
        let model = harness.model
        let report = try #require(model.messages.items.first { $0.state == .failed })
        #expect(report.delegations?.first?.role == "report")
        let id = try #require(report.deliveryID)
        #expect(await model.perform(.retryDelivery(deliveryID: id)) == nil)
        _ = await model.perform(.retryDelivery(deliveryID: id))
        #expect(harness.server.sent("POST", "/deliveries/dlv_report/retry").count == 1)
        #expect(harness.server.writes.count == 1)
        #expect(model.draft.deliveries.map(\.id) == ["dlv_next"])
        #expect(model.selectedTopicID == "topic_a")
    }

    @Test("T-DG-14 origin이 없는 대기는 그 주제에만 보이고 '에서 요청' 줄이 없다")
    func plainPendingHasNoOriginLine() async throws {
        let harness = await TerminalHarness.make { DelegationScene.install($0, pending: [DelegationScene.approval("pnd_p", origin: false)]) }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.pending.count == 1 })
        #expect(model.pendingForSelectedTopic.isEmpty, "topic_a에는 보이지 않는다")
        let item = try #require(model.pending.items.first)
        #expect(!PendingCard.showsOrigin(item, selectedTopicID: "topic_a"))
        #expect(!PendingCard.showsOrigin(item, selectedTopicID: "topic_z"))
    }

    // MARK: T-DG-15 환승 띠·모르는 직원(AC-03·05)

    @Test("T-DG-15 띠 문구: 대신 쓴 지시와 연결한 글")
    func ribbonCaptions() throws {
        let authored = MessageRoute(headProfile: "default", originTopicID: "topic_twr", originMessageID: "msg_1", authored: "head")
        let plain = MessageRoute(headProfile: "default", originTopicID: "topic_twr", originMessageID: "msg_1")
        #expect(RouteRibbon.text(for: authored) == "↘ TWR · 관제탑이 대신 쓴 지시")
        #expect(RouteRibbon.text(for: plain) == "↘ TWR · 관제탑이 연결한 글")
        #expect(RouteRibbon.caption(for: plain) == "관제탑이 연결한 글")
        // 띠를 붙이는 조건은 그대로: route가 있는 사용자 글에만.
        let route = #","route":{"head_profile":"default","origin_topic_id":"topic_twr","origin_message_id":"msg_1","authored":"head"}}"#
        let user = try JSONDecoder().decode(Message.self, from: Data((String(Fixture.message("msg_r", seq: 1, user: true, text: "지시").dropLast()) + route).utf8))
        let agent = try JSONDecoder().decode(Message.self, from: Data((String(Fixture.message("msg_a", seq: 2, text: "답").dropLast()) + route).utf8))
        #expect(RouteRibbon.route(for: user)?.isHeadAuthored == true)
        #expect(RouteRibbon.route(for: agent) == nil)
    }

    @Test("T-DG-15 모르는 직원은 프로필 그대로 보이고, 새 필드 없는 옛 답은 위임 줄이 없다")
    func unknownStaffAndOldReplies() async throws {
        let harness = await TerminalHarness.make {
            DelegationScene.install($0)
            let delegations = #","delegations":[{"id":"dlg_1","role":"sent","profile":"ghost","project_id":"proj_x","topic_id":"topic_x","flight_code":"HJ009","title":"외부 일"}]}"#
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
                Fixture.message("msg_u1", seq: 1, user: true, text: "처음 질문"),
                String(Fixture.message("msg_h", seq: 2, profile: "atlas", text: "넘겼어요").dropLast()) + delegations,
                Fixture.message("msg_old", seq: 3, text: "옛 답"),
            ])))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.messages.items.count == 3 })
        let head = try #require(model.messages.items.first { $0.id == "msg_h" })
        let link = try #require(head.delegations?.first)
        #expect(DelegationLinksView.label(for: link, displayName: StaffNames.displayName(of: link.profile, model: model)) == "넘긴 작업 · ghost의 HJ009 외부 일")
        #expect(model.messages.items.first { $0.id == "msg_old" }?.delegations == nil)
        // 모르는 직원의 대기도 프로필 그대로.
        #expect(StaffNames.displayName(of: "ghost", among: model.crew) == "ghost")
    }
}
