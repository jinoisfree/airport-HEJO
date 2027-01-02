// HEJO v1 10단계(갈래 D) 고객 채널 화면 시험. 시험 이름은 `cust_`로 시작한다.
// 논리(카드 요소 목록·버튼 규칙·출처 글·폼 검증)는 순수 함수로, 동작(버튼 → 요청, 켜기·끄기, 오류 안내)은 모의 서버에 나간 요청으로 단정한다.
// 고객 이름·글은 `고객 A`뿐이고, 실제 `~/.hermes`·키체인·네트워크를 쓰지 않는다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

// MARK: 장면 조립

extension Fixture {
    /// 카드가 붙은 직원 메시지(고객 채널에서 가져온 메시지 모양: 전달 없음).
    static func cardMessage(_ id: String, seq: Int, card: String, text: String = "승인 대기 · 고객 A") -> String {
        var json = message(id, seq: seq, text: text)
        json.removeLast()
        return json + #","card":\#(card)}"#
    }

    /// 출처가 붙은 고객 주제.
    static func customerTopic(_ id: String, title: String, no: Int, source: String, project: String = "proj_a") -> String {
        var json = topic(id, project: project, title: title, no: no)
        json.removeLast()
        return json + #","origin":{"kind":"customer","source":"\#(source)","hermes_session_id":"\#(source)_0000a00\#(no)"}}"#
    }

    /// 고객 채널이 연결된(또는 끊긴) 프로젝트 응답.
    static func projectWithChannel(_ id: String, _ name: String, profile: String?, sources: [String] = []) -> String {
        var json = project(id, name)
        json.removeLast()
        let channel = profile.map { #"{"profile":"\#($0)","sources":[\#(sources.map { "\"\($0)\"" }.joined(separator: ","))]}"# } ?? "null"
        return json + #","customer_channel":\#(channel)}"#
    }
}

/// 답장 초안 카드(승인·거절·의견·종결 버튼).
private let draftCard = #"""
{"cards":[{"type":"composed","sections":[
{"layout":"row","items":[{"kind":"badge","text":"승인 대기","tone":"warning"},{"kind":"text","role":"caption","text":"인스타그램 DM · 고객 A"}]},
{"items":[{"kind":"text","role":"heading","text":"답장 초안","tone":"accent"},{"kind":"divider"},{"kind":"text","role":"body","text":"안녕하세요, 고객 A님."}]}
]}],"next":["승인","거절","의견","종결"],"markdown":"승인 대기 · 고객 A"}
"""#

private let sendReply = Fixture.sendResult(
    message: Fixture.message("msg_u_button", seq: 4, user: true, text: "승인"),
    deliveries: [Fixture.delivery("dlv_button", message: "msg_u_button", state: "queued")], rule: "last_responder")

/// 마지막 메시지가 카드인 주제 A.
private func cardScene(_ server: MockHejoServer) {
    server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
        Fixture.message("msg_u1", seq: 1, user: true, text: "처음 질문"),
        Fixture.message("msg_a1", seq: 2, text: "표로 정리했어요"),
        Fixture.cardMessage("msg_card", seq: 3, card: draftCard),
    ])))
    server.plugin("POST", "/topics/topic_a/messages", .created(sendReply))
}

private func card(_ json: String) -> CustomerCard {
    (try? JSONDecoder().decode(CustomerCard.self, from: Data(json.utf8))) ?? CustomerCard(cards: [])
}

private func message(seq: Int, user: Bool = false, card json: String? = nil, id: String? = nil) -> Message {
    let raw = json.map { Fixture.cardMessage(id ?? "m\(seq)", seq: seq, card: $0) } ?? Fixture.message(id ?? "m\(seq)", seq: seq, user: user, text: "글")
    return (try? JSONDecoder().decode(Message.self, from: Data(raw.utf8)))!
}

// MARK: 논리(순수 함수)

@Suite struct CustomerCardLogicTests {
    // 카드 있는 메시지 → 요소 목록이 위에서 아래로 만들어진다(텍스트 role·배지 tone·구분선·가로 구획).
    @Test func cust_cardMessageBecomesElementListTopToBottom() throws {
        let layout = try #require(CustomerCardRules.layout(for: message(seq: 1, card: draftCard)))
        #expect(layout.sections.count == 2)
        #expect(layout.sections[0].isRow)
        #expect(layout.sections[0].elements == [
            .badge(text: "승인 대기", tone: .warning), .text(role: .caption, text: "인스타그램 DM · 고객 A", tone: nil),
        ])
        #expect(!layout.sections[1].isRow)
        #expect(layout.sections[1].elements == [
            .text(role: .heading, text: "답장 초안", tone: .accent), .divider, .text(role: .body, text: "안녕하세요, 고객 A님.", tone: nil),
        ])
        #expect(layout.title == "답장 초안")
    }

    // 모르는 항목·role·tone은 무시하고 알려진 것만 그린다(role이 모르는 값이면 본문).
    @Test func cust_unknownItemsAreSkippedAndUnknownRoleIsBody() throws {
        let json = #"{"cards":[{"type":"composed","sections":[{"items":[{"kind":"image","url":"x"},{"kind":"text","role":"giant","text":"크게","tone":"rainbow"},{"kind":"badge"}]}]}],"next":[],"markdown":"크게"}"#
        let layout = try #require(CustomerCardRules.layout(for: message(seq: 1, card: json)))
        #expect(layout.elements == [.text(role: .body, text: "크게", tone: nil)])
    }

    // 그릴 수 없는 모양(isDrawable 거짓)이거나 card가 없으면 카드로 그리지 않고 글(text=markdown)로 보인다.
    @Test func cust_undrawableOrMissingCardFallsBackToText() {
        let unknownOnly = #"{"cards":[{"type":"gallery","sections":[]}],"next":["승인"],"markdown":"고객 A 문의"}"#
        let undrawable = message(seq: 1, card: unknownOnly)
        #expect(undrawable.card != nil && undrawable.card?.isDrawable == false)
        #expect(CustomerCardRules.layout(for: undrawable) == nil)
        #expect(CustomerCardRules.fallbackText(for: undrawable) == "승인 대기 · 고객 A")   // 메시지 text(= markdown)

        let plain = message(seq: 2)
        #expect(plain.card == nil)
        #expect(CustomerCardRules.layout(for: plain) == nil)
        #expect(CustomerCardRules.fallbackText(for: plain) == "글")

        // text가 비어 있어도 card.markdown이 있으면 그것을 보인다.
        var emptyText = undrawable
        emptyText.text = ""
        #expect(CustomerCardRules.fallbackText(for: emptyText) == "고객 A 문의")
    }

    // 계약 예시(docs/api-examples)의 실제 카드·읽지 못한 카드가 같은 규칙으로 처리된다.
    @Test func cust_contractExampleCardsFollowTheSameRules() throws {
        func items(_ name: String) throws -> [Message] {
            let url = RepositoryFiles.root.appendingPathComponent("docs/api-examples/plugin/\(name)")
            let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let response = try #require(root["response"] as? [String: Any])
            let raw = try #require(response["items"] as? [Any])
            return try raw.map { try JSONDecoder().decode(Message.self, from: JSONSerialization.data(withJSONObject: $0)) }
        }
        let withCard = try items("messages-list-card.json")
        let drawn = try #require(withCard.first { $0.card != nil })
        #expect(CustomerCardRules.layout(for: drawn) != nil)
        #expect(CustomerCardRules.layout(for: try #require(withCard.first { $0.card == nil })) == nil)
        #expect(drawn.card?.next == ["승인", "거절", "의견", "종결"])
        #expect(CustomerCardRules.buttons(for: drawn, in: withCard).isEmpty)          // 뒤에 메시지가 더 있어 꺼져 있다
        #expect(CustomerCardRules.buttons(for: drawn, in: [drawn]) == drawn.card?.next)   // 마지막이면 그 글자 그대로

        let unreadable = try items("messages-list-card-unreadable.json")
        for item in unreadable {
            #expect(CustomerCardRules.layout(for: item) == nil)
            #expect(!CustomerCardRules.fallbackText(for: item).isEmpty)
        }
    }

    // 긴 카드는 접을 수 있고(더 보기/접기), 짧은 카드는 접기 버튼이 없다.
    @Test func cust_longCardNeedsFoldingShortDoesNot() throws {
        let shortLayout = try #require(CustomerCardRules.layout(for: message(seq: 1, card: draftCard)))
        #expect(!shortLayout.needsFolding)
        let long = String(repeating: "긴 문장입니다. ", count: 40)
        let json = #"{"cards":[{"type":"composed","sections":[{"items":[{"kind":"text","role":"body","text":"\#(long)"}]}]}],"next":[],"markdown":"긴 카드"}"#
        let longLayout = try #require(CustomerCardRules.layout(for: message(seq: 2, card: json)))
        #expect(longLayout.needsFolding)
        #expect(CustomerCardRules.foldTitle(expanded: false) == "더 보기" && CustomerCardRules.foldTitle(expanded: true) == "접기")
        #expect(CustomerCardRules.foldAccessibilityName(expanded: false) == "고객 카드 더 보기")
        #expect(CustomerCardRules.foldAccessibilityName(expanded: true) == "고객 카드 접기")
    }

    // 접근성: 카드 전체 라벨은 첫 제목과 항목 요약, 값은 전체 글.
    @Test func cust_cardAccessibilitySummaryNamesTitleAndItems() throws {
        let layout = try #require(CustomerCardRules.layout(for: message(seq: 1, card: draftCard)))
        #expect(layout.accessibilitySummary == "고객 카드, 답장 초안, 승인 대기, 인스타그램 DM · 고객 A, 안녕하세요, 고객 A님.")
        #expect(layout.plainText.contains("안녕하세요, 고객 A님."))
        #expect(layout.plainText.contains("승인 대기 · 인스타그램 DM · 고객 A"))
    }

    // next 버튼: 마지막 메시지가 카드일 때만, 그 카드 아래에만 보인다. 뒤에 메시지가 오면 사라진다.
    @Test func cust_nextButtonsShowOnlyOnTheLastCard() {
        let first = message(seq: 1, card: draftCard, id: "card1")
        let second = message(seq: 3, card: draftCard, id: "card2")
        let reply = message(seq: 2, user: true, id: "user1")

        // 마지막이 카드: 그 카드만 버튼을 가진다(글자·순서 그대로).
        let onLast = [first, reply, second]
        #expect(CustomerCardRules.activeButtons(in: onLast)?.messageID == "card2")
        #expect(CustomerCardRules.buttons(for: second, in: onLast) == ["승인", "거절", "의견", "종결"])
        #expect(CustomerCardRules.buttons(for: first, in: onLast).isEmpty)

        // 뒤에 메시지가 생기면 모든 카드의 버튼이 사라진다.
        let after = onLast + [message(seq: 4, user: true, id: "user2")]
        #expect(CustomerCardRules.activeButtons(in: after) == nil)
        #expect(CustomerCardRules.buttons(for: second, in: after).isEmpty)

        // 뒤에 새 직원 답(카드 아님)이 와도 마찬가지.
        #expect(CustomerCardRules.activeButtons(in: onLast + [message(seq: 4, id: "agent2")]) == nil)
    }

    // 아래쪽에 더 불러올 메시지가 있으면 마지막을 알 수 없어 버튼이 없다. 빈 글자·중복은 걸러지고, next가 비면 버튼이 없다.
    @Test func cust_buttonRulesIgnoreUnknownTailBlankAndDuplicates() {
        let item = message(seq: 1, card: draftCard, id: "c")
        #expect(CustomerCardRules.activeButtons(in: [item], hasMoreBelow: true) == nil)

        let odd = #"{"cards":[{"type":"composed","sections":[{"items":[{"kind":"text","text":"고객 A"}]}]}],"next":["종결"," ","종결","의견"],"markdown":""}"#
        #expect(CustomerCardRules.activeButtons(in: [message(seq: 1, card: odd, id: "odd")])?.labels == ["종결", "의견"])

        let none = #"{"cards":[{"type":"composed","sections":[{"items":[{"kind":"text","text":"고객 A"}]}]}],"next":[],"markdown":""}"#
        #expect(CustomerCardRules.activeButtons(in: [message(seq: 1, card: none, id: "none")]) == nil)
        #expect(CustomerCardRules.buttonAccessibilityName("승인") == "고객 카드 버튼 승인")
    }

    // 출처 표시: 인스타·톡톡 뱃지, 고객 주제가 아니면 없음, 접근성 라벨은 기존 형식 뒤에 덧붙인다.
    @Test func cust_originBadgeTextAndAccessibilitySuffix() throws {
        func topic(_ json: String) throws -> Topic { try JSONDecoder().decode(Topic.self, from: Data(json.utf8)) }
        let insta = try topic(Fixture.customerTopic("t1", title: "고객 A 문의", no: 5, source: "instagram"))
        let talk = try topic(Fixture.customerTopic("t2", title: "고객 B 문의", no: 6, source: "naver_talk"))
        let plain = try topic(Fixture.topic("t3", title: "일반 주제", no: 7))
        #expect(insta.isCustomer && CustomerOriginText.badge(for: insta) == "인스타")
        #expect(CustomerOriginText.badge(for: talk) == "톡톡")
        #expect(CustomerOriginText.badge(for: plain) == nil)
        #expect(CustomerOriginText.accessibilityLabel("HJ005 고객 A 문의 DEPARTED", topic: insta) == "HJ005 고객 A 문의 DEPARTED, 인스타")
        #expect(CustomerOriginText.accessibilityLabel("탑승권 HJ006, 고객 B 문의, DEPARTED", topic: talk) == "탑승권 HJ006, 고객 B 문의, DEPARTED, 톡톡")
        #expect(CustomerOriginText.accessibilityLabel("HJ007 일반 주제 DEPARTED", topic: plain) == "HJ007 일반 주제 DEPARTED")

        // 모르는 출처는 글자 그대로, 모르는 kind는 일반 주제.
        let strange = try topic(Fixture.customerTopic("t4", title: "고객 A", no: 8, source: "kakao"))
        #expect(CustomerOriginText.badge(for: strange) == "kakao")
        let otherKind = try topic(Fixture.customerTopic("t5", title: "고객 A", no: 9, source: "instagram").replacingOccurrences(of: #""kind":"customer""#, with: #""kind":"partner""#))
        #expect(!otherKind.isCustomer && CustomerOriginText.badge(for: otherKind) == nil)
    }

    // 고객 채널 상태 글과 폼 규칙: 연결됨(담당 이름·출처), 연결 안 됨, 출처 하나 이상 필수.
    @Test func cust_channelStatusTextAndFormRules() throws {
        func project(_ json: String) throws -> Project { try JSONDecoder().decode(Project.self, from: Data(json.utf8)) }
        let off = try project(Fixture.project("proj_a", "랜딩 페이지"))
        #expect(CustomerChannelText.status(of: off) == "연결 안 됨")
        #expect(CustomerChannelText.chipTitle(for: off) == "고객 채널")
        #expect(CustomerChannelText.chipAccessibilityName(for: off) == "고객 채널, 연결 안 됨")

        let on = try project(Fixture.projectWithChannel("proj_a", "랜딩 페이지", profile: "mira", sources: ["naver_talk", "instagram"]))
        #expect(CustomerChannelText.status(of: on) == "연결됨 · Mira · 인스타·톡톡")
        #expect(CustomerChannelText.chipTitle(for: on) == "고객 채널 · 연결됨")
        #expect(CustomerChannelText.chipAccessibilityName(for: on) == "고객 채널, 연결됨, Mira, 인스타·톡톡")

        // 처음 값: 담당(atlas)과 모든 출처. 연결돼 있으면 그 값.
        let fresh = CustomerChannelForm.initial(for: off)
        #expect(fresh.profile == "atlas" && fresh.orderedSources == ["instagram", "naver_talk"] && fresh.canSubmit)
        let current = CustomerChannelForm.initial(for: on)
        #expect(current.profile == "mira")

        var form = fresh
        form.toggle("instagram"); form.toggle("naver_talk")
        #expect(form.sources.isEmpty && !form.canSubmit && form.validationText == CustomerChannelText.sourcesRequired)
        form.toggle("naver_talk")
        #expect(form.orderedSources == ["naver_talk"] && form.canSubmit && form.validationText == nil)
        form.profile = nil
        #expect(!form.canSubmit && form.validationText == CustomerChannelText.profileRequired)

        #expect(CustomerChannelText.disconnectedNotice.contains("그대로 남아"))
        #expect(CustomerChannelText.errorText(HejoError.conflict(.customerChannelInUse, ServerMessage())) == "이 직원은 다른 프로젝트에 이미 연결돼 있어요")
    }

    // 고객 채널 컨트롤 CU1–CU4(controls.md 정식 표)의 대응표: 동작 이름이 전부 있고, 이 파일에 ID별 효과 시험(`cu1_`…`cu4_`)이 있다.
    @Test func cust_everyCustomerControlHasMappedActionsAndATest() throws {
        let documented = try ControlInventoryTests.controlIDs()
        #expect(documented.isSuperset(of: ["CU1", "CU2", "CU3", "CU4"]))
        #expect(TerminalControlMap.allIDs.isSuperset(of: ["CU1", "CU2", "CU3", "CU4"]))
        #expect(TerminalControlMap.actions["CU1"] == [.sendCardButton])
        #expect(TerminalControlMap.actions["CU2"] == [.toggleCardExpansion])
        #expect(TerminalControlMap.actions["CU3"] == [.showOverlay, .connectCustomerChannel])
        #expect(TerminalControlMap.actions["CU4"] == [.disconnectCustomerChannel])
        let names = try ControlInventoryTests.testFunctionNames()
        for (id, expected) in [("CU1", "cu1_pressingCardButton"), ("CU2", "cu2_foldButton"), ("CU3", "cu3_connect"), ("CU4", "cu4_disconnect")] {
            #expect(names.contains { $0.hasPrefix(expected) }, "\(id) 효과 시험이 없다")
        }
    }
}

// MARK: 동작(모의 서버)

@Suite @MainActor struct CustomerChannelEffectTests {
    // 카드가 있는 메시지가 모델에 카드째 실려 오고, 마지막 카드의 버튼이 활성이다.
    @Test func cust_cardMessageLoadsWithCardAndActiveButtons() async throws {
        let h = await TerminalHarness.make { cardScene($0) }
        let m = h.model
        let last = try #require(m.messages.items.last)
        #expect(last.id == "msg_card" && last.card?.isDrawable == true)
        #expect(CustomerCardRules.activeButtons(in: m.messages.items, hasMoreBelow: m.messages.hasMoreBelow)?.labels == ["승인", "거절", "의견", "종결"])
        #expect(m.canPressCardButton)
    }

    // 버튼의 정확한 문구와 원본 카드 번호를 보내고 받는 직원은 서버가 정한다.
    @Test func cu1_pressingCardButtonPostsLabelAsUserMessageOnce() async throws {
        let h = await TerminalHarness.make { cardScene($0) }
        let m = h.model
        #expect(await m.perform(.sendCardButton(messageID: "msg_card", label: "승인")) == nil)
        let posts = h.server.sent("POST", "/topics/topic_a/messages")
        try #require(posts.count == 1)
        #expect(posts[0].json["text"] == .string("승인"))
        #expect(posts[0].json["to"] == nil && posts[0].json["attachments"] == nil)
        #expect(posts[0].json["mode"] == .string("queue"))
        #expect(posts[0].json["customer_card_id"] == .string("msg_card"))
        #expect(Set(posts[0].json.keys) == ["text", "client_message_id", "mode", "customer_card_id"])
        #expect(h.server.writes.count == 1)

        // 보낸 사용자 메시지가 대화 끝에 붙고, 그 순간 이전 카드의 버튼은 사라진다.
        #expect(await waitUntil { m.messages.items.last?.id == "msg_u_button" })
        #expect(CustomerCardRules.activeButtons(in: m.messages.items, hasMoreBelow: m.messages.hasMoreBelow) == nil)
        #expect(m.draft.deliveries.map(\.id) == ["dlv_button"])
        // 사라진 버튼은 눌러도 요청이 나가지 않는다.
        #expect(await m.perform(.sendCardButton(messageID: "msg_card", label: "거절")) != nil)
        #expect(h.server.sent("POST", "/topics/topic_a/messages").count == 1)
    }

    // 글자마다 그 글자가 나간다(승인·거절·의견·종결 모두).
    @Test func cu1_pressingCardButtonSendsEachLabelVerbatim() async {
        for label in ["승인", "거절", "의견", "종결"] {
            let h = await TerminalHarness.make { cardScene($0) }
            #expect(await h.model.perform(.sendCardButton(messageID: "msg_card", label: label)) == nil)
            #expect(h.server.sent("POST", "/topics/topic_a/messages").map { $0.json["text"] } == [.string(label)])
        }
    }

    // 보내는 동안 같은 버튼을 다시 눌러도 요청은 한 건이다(중복 누름 방지, 버튼은 꺼진다).
    @Test func cu1_pressingCardButtonTwiceWhileSendingSendsOneRequest() async {
        let h = await TerminalHarness.make { cardScene($0) }
        let m = h.model
        let gate = h.server.gate("POST", "/topics/topic_a/messages")
        let first = Task { @MainActor in await m.perform(.sendCardButton(messageID: "msg_card", label: "승인")) }
        #expect(await waitUntil { h.server.sent("POST", "/topics/topic_a/messages").count == 1 })
        #expect(m.isSending && !m.canPressCardButton)
        #expect(await m.perform(.sendCardButton(messageID: "msg_card", label: "승인")) != nil)
        #expect(await m.perform(.sendCardButton(messageID: "msg_card", label: "거절")) != nil)
        gate.open()
        #expect(await first.value == nil)
        #expect(h.server.sent("POST", "/topics/topic_a/messages").count == 1)
        #expect(!m.isSending)
    }

    @Test func sendingOneCardDoesNotLockANewerCard() async throws {
        let path = "/topics/topic_a/messages"
        let newCard = Fixture.cardMessage("msg_new_card", seq: 12, card: draftCard.replacingOccurrences(of: "\n", with: ""))
        let newResponse = Fixture.sendResult(
            message: Fixture.message("msg_new_button", seq: 13, user: true, text: "종결"), deliveries: [])
        let h = await TerminalHarness.make { server in
            cardScene(server)
            server.plugin("POST", path) { request in
                .created(request.json["customer_card_id"] == .string("msg_new_card") ? newResponse : sendReply)
            }
        }
        defer { h.model.shutdown(); h.cleanup() }
        let gate = h.server.gate("POST", path)
        defer { gate.open() }
        let first = Task { await h.model.sendCardButton(messageID: "msg_card", label: "승인") }
        try #require(await waitUntil { h.server.sent("POST", path).count == 1 })
        h.server.emit("message.created", id: "e-card-new", data:
            #"{"topic_id":"topic_a","message":\#(newCard),"deliveries":[]}"#)
        try #require(await waitUntil { h.model.messages.items.last?.id == "msg_new_card" })
        #expect(h.model.canPressCardButton)
        #expect(await h.model.sendCardButton(messageID: "msg_card", label: "거절") == false)
        let second = Task { await h.model.sendCardButton(messageID: "msg_new_card", label: "종결") }
        try #require(await waitUntil { h.server.sent("POST", path).count == 2 })
        #expect(await h.model.sendCardButton(messageID: "msg_new_card", label: "의견") == false)
        let requests = h.server.sent("POST", path)
        #expect(requests.map { $0.json["customer_card_id"] } == [.string("msg_card"), .string("msg_new_card")])
        #expect(requests[0].json["client_message_id"] != requests[1].json["client_message_id"])

        gate.open()
        #expect(await first.value)
        #expect(await second.value)
    }

    // 마지막 카드가 아니거나 카드에 없는 글자면 누를 수 없다(요청 없음). 카드 뒤에 메시지가 있으면 이전 카드 버튼은 꺼진다.
    @Test func cu1_pressingCardButtonRequiresLastCardAndKnownLabel() async {
        let h = await TerminalHarness.make {
            cardScene($0)
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
                Fixture.cardMessage("msg_old", seq: 1, card: draftCard),
                Fixture.message("msg_u2", seq: 2, user: true, text: "의견 있어요"),
            ])))
        }
        let m = h.model
        #expect(CustomerCardRules.activeButtons(in: m.messages.items) == nil)
        #expect(await m.perform(.sendCardButton(messageID: "msg_old", label: "승인")) != nil)
        #expect(h.server.sent("POST", "/topics/topic_a/messages").isEmpty)

        let h2 = await TerminalHarness.make { cardScene($0) }
        #expect(await h2.model.perform(.sendCardButton(messageID: "msg_card", label: "삭제")) != nil)   // 카드에 없는 글자
        #expect(await h2.model.perform(.sendCardButton(messageID: "msg_a1", label: "승인")) != nil)       // 카드가 아닌 메시지
        #expect(h2.server.sent("POST", "/topics/topic_a/messages").isEmpty)
    }

    // 이벤트로 새 메시지가 오면(직원 답 등) 이전 카드의 버튼이 꺼진다.
    @Test func cust_newMessageAfterCardTurnsButtonsOff() async {
        let h = await TerminalHarness.make { cardScene($0) }
        let m = h.model
        #expect(CustomerCardRules.activeButtons(in: m.messages.items) != nil)
        h.server.emit("message.created", id: "e-card-1", data:
            #"{"topic_id":"topic_a","message":\#(Fixture.message("msg_a9", seq: 4, text: "새 답")),"deliveries":[]}"#)
        #expect(await waitUntil { m.messages.items.last?.id == "msg_a9" })
        #expect(CustomerCardRules.activeButtons(in: m.messages.items) == nil)
        #expect(await m.perform(.sendCardButton(messageID: "msg_card", label: "승인")) != nil)
        #expect(h.server.sent("POST", "/topics/topic_a/messages").isEmpty)
    }

    // 보내기에 실패하면 기존 보내기 실패 안내가 나오고 버튼은 그대로 눌린다. 같은 버튼 재시도는 같은 client_message_id를 쓴다.
    @Test func cu1_pressingCardButtonFailureUsesSendFailureNoticeAndRetryKeepsID() async {
        let failing = LockedFlag()
        let h = await TerminalHarness.make {
            cardScene($0)
            $0.plugin("POST", "/topics/topic_a/messages") { _ in failing.value ? .failure(.timedOut) : .created(sendReply) }
        }
        let m = h.model
        failing.value = true
        let failure = await m.perform(.sendCardButton(messageID: "msg_card", label: "승인"))
        #expect(failure?.contains("보내지 못했어요") == true && m.notice?.contains("보내지 못했어요") == true)
        #expect(m.canPressCardButton)
        #expect(CustomerCardRules.activeButtons(in: m.messages.items)?.messageID == "msg_card")

        failing.value = false
        #expect(await m.perform(.sendCardButton(messageID: "msg_card", label: "승인")) == nil)
        let ids = h.server.sent("POST", "/topics/topic_a/messages").compactMap { $0.json["client_message_id"] }
        #expect(ids.count == 2 && ids[0] == ids[1])
        #expect(m.notice == nil)
    }

    @Test func newCardAfterLostResponseGetsItsOwnID() async throws {
        let talk = SendConversation()
        talk.addUser("처음 질문", id: "msg_u1")
        talk.addReply("표로 정리했어요", id: "msg_a1")
        talk.addReply("카드 A", id: "msg_card")
        let lost = LockedFlag()
        let h = await TerminalHarness.make {
            cardScene($0)
            $0.plugin("POST", talk.route) { request in
                let stored = talk.commit(request)
                return lost.value ? .failure(.timedOut) : .created(stored.response)
            }
        }
        defer { h.model.shutdown(); h.cleanup() }
        lost.value = true
        #expect(await h.model.perform(.sendCardButton(messageID: "msg_card", label: "의견")) != nil)
        try #require(talk.storedCount("의견") == 1)
        lost.value = false
        // 응답은 잃었지만 저장된 내 글(4번)과 새 카드(5번)는 차례로 수신한다.
        let first = try #require(h.server.sent("POST", talk.route).first)
        talk.emit("message.created", talk.commit(first).event, to: h.server)
        talk.addReply("카드 B", id: "msg_next")
        let next = Fixture.cardMessage("msg_next", seq: 5, card: draftCard.replacingOccurrences(of: "\n", with: ""))
        h.server.emit("message.created", id: "e-next", data:
            #"{"topic_id":"topic_a","message":\#(next),"deliveries":[]}"#)
        try #require(await waitUntil { h.model.messages.items.last?.id == "msg_next" })
        #expect(await h.model.perform(.sendCardButton(messageID: "msg_next", label: "의견")) == nil)
        let ids = h.server.sent("POST", "/topics/topic_a/messages").compactMap { $0.json["client_message_id"] }
        try #require(ids.count == 2)
        #expect(ids[0] != ids[1])
        #expect(talk.storedCount("의견") == 2)
    }

    // 받는 직원이 없으면(422) 기존 안내 문구, 보관된 주제에서는 버튼이 꺼져 요청이 없다.
    @Test func cu1_pressingCardButtonNoRecipientAndArchivedTopic() async {
        let h = await TerminalHarness.make {
            cardScene($0)
            $0.plugin("POST", "/topics/topic_a/messages", .error(422, code: "no_recipient", message: "받는 직원 없음"))
        }
        let text = await h.model.perform(.sendCardButton(messageID: "msg_card", label: "승인"))
        #expect(text == "받을 직원이 없어요. @직원으로 지정하거나 프로젝트 담당을 정해 주세요.")

        let archived = await TerminalHarness.make {
            cardScene($0)
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
                [Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, archived: true)], counts: Fixture.counts)))
        }
        #expect(!archived.model.canPressCardButton)
        #expect(await archived.model.perform(.sendCardButton(messageID: "msg_card", label: "승인")) != nil)
        #expect(archived.server.sent("POST", "/topics/topic_a/messages").isEmpty)
    }

    // 접기 버튼: 접힘이 기본이고 누르면 펼쳐지고 다시 누르면 접힌다. 요청은 없다.
    @Test func cu2_foldButtonTogglesExpansionWithoutRequests() async {
        let h = await TerminalHarness.make { cardScene($0) }
        let m = h.model
        let before = h.server.requests.count
        #expect(!m.expandedCards.contains("msg_card"))
        #expect(await m.perform(.toggleCardExpansion(messageID: "msg_card")) == nil)
        #expect(m.expandedCards.contains("msg_card"))
        await m.perform(.toggleCardExpansion(messageID: "msg_card"))
        #expect(!m.expandedCards.contains("msg_card"))
        #expect(h.server.requests.count == before)
    }

    // 고객 주제는 주제 목록에서 출처와 함께 읽히고(출발 안내판 행·채팅 머리가 쓰는 값), 보내는 안내가 달라지지 않는다.
    @Test func cust_customerTopicsCarryOriginIntoBoardAndHeader() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                Fixture.customerTopic("topic_a", title: "고객 A 문의", no: 5, source: "instagram"),
                Fixture.customerTopic("topic_b", title: "고객 B 문의", no: 4, source: "naver_talk"),
            ], counts: Fixture.counts)))
        }
        let m = h.model
        #expect(m.topics.items.compactMap { CustomerOriginText.badge(for: $0) } == ["인스타", "톡톡"])
        let selected = try #require(m.selectedTopic)
        #expect(CustomerOriginText.badge(for: selected) == "인스타")
        #expect(CustomerOriginText.accessibilityLabel("탑승권 \(selected.flightCode), \(selected.title), \(selected.status.rawValue)", topic: selected)
            == "탑승권 HJ005, 고객 A 문의, DEPARTED, 인스타")
    }

    // 켜기: 직원과 출처를 골라 PUT /projects/{id}/customer-channel {profile, sources}. 응답 프로젝트로 목록이 바뀐다.
    @Test func cu3_connectPutsProfileAndOrderedSourcesAndUpdatesProject() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("PUT", "/projects/proj_a/customer-channel", .ok(Fixture.projectWithChannel("proj_a", "랜딩 페이지", profile: "mira", sources: ["instagram", "naver_talk"])))
        }
        let m = h.model
        #expect(m.selectedProject?.customerChannel == nil)
        #expect(await m.perform(.showOverlay(.customerChannel("proj_a"))) == nil)
        #expect(m.overlay == .customerChannel("proj_a"))

        #expect(await m.perform(.connectCustomerChannel(projectID: "proj_a", profile: "mira", sources: ["naver_talk", "instagram"])) == nil)
        let puts = h.server.sent("PUT", "/projects/proj_a/customer-channel")
        #expect(puts.count == 1)
        #expect(puts[0].json["profile"] == .string("mira"))
        #expect(puts[0].json["sources"] == .array([.string("instagram"), .string("naver_talk")]))   // 계약 순서
        #expect(Set(puts[0].json.keys) == ["profile", "sources"])
        #expect(h.server.writes.count == 1)
        #expect(await waitUntil { m.selectedProject?.customerChannel != nil })
        let project = try #require(m.selectedProject)
        #expect(project.customerChannel == CustomerChannel(profile: "mira", sources: ["instagram", "naver_talk"]))
        #expect(CustomerChannelText.status(of: project) == "연결됨 · Mira · 인스타·톡톡")
        #expect(m.notice == nil)
    }

    // 켜기: 출처를 하나도 고르지 않았거나 직원이 없으면 요청 없이 안내한다.
    @Test func cu3_connectWithoutSourceOrProfileSendsNothingAndExplains() async {
        let h = await TerminalHarness.make()
        let m = h.model
        #expect(await m.perform(.connectCustomerChannel(projectID: "proj_a", profile: "mira", sources: [])) == "출처를 하나 이상 골라 주세요")
        #expect(await m.perform(.connectCustomerChannel(projectID: "proj_a", profile: "mira", sources: ["kakao"])) == "출처를 하나 이상 골라 주세요")
        #expect(await m.perform(.connectCustomerChannel(projectID: "proj_a", profile: nil, sources: ["instagram"])) == "담당할 직원을 골라 주세요")
        #expect(h.server.sent("PUT", "/projects/proj_a/customer-channel").isEmpty)
        #expect(h.server.writes.isEmpty)
        #expect(m.selectedProject?.customerChannel == nil)
    }

    // 켜기 오류: 409 customer_channel_in_use / 422 not_a_member / 400 invalid_value 문구, 프로젝트는 바뀌지 않는다.
    @Test func cu3_connectErrorsShowGuidanceAndKeepProject() async {
        let h = await TerminalHarness.make {
            $0.plugin("PUT", "/projects/proj_a/customer-channel") { request in
                switch request.json["profile"] {
                case .string("nova"): return .error(409, code: "customer_channel_in_use", message: "이미 연결됨", details: #"{"profile":"nova","project_id":"proj_b"}"#)
                case .string("ghost"): return .error(422, code: "not_a_member", message: "멤버 아님", details: #"{"profiles":["ghost"]}"#)
                case .string("atlas"): return .error(400, code: "invalid_value", message: "sources 값 오류", details: #"{"field":"sources"}"#)
                default: return .error(404, code: "project_not_found", message: "프로젝트를 찾지 못했어요")
                }
            }
        }
        let m = h.model
        #expect(await m.perform(.connectCustomerChannel(projectID: "proj_a", profile: "nova", sources: ["instagram"])) == "이 직원은 다른 프로젝트에 이미 연결돼 있어요")
        #expect(m.notice == "이 직원은 다른 프로젝트에 이미 연결돼 있어요")
        #expect(await m.perform(.connectCustomerChannel(projectID: "proj_a", profile: "ghost", sources: ["instagram"])) == "이 프로젝트의 직원만 고를 수 있어요")
        #expect(await m.perform(.connectCustomerChannel(projectID: "proj_a", profile: "atlas", sources: ["instagram"])) == "출처를 하나 이상 골라 주세요")
        // 그 밖의 오류는 기존 오류 안내(서버 문구)를 쓴다.
        #expect(await m.perform(.connectCustomerChannel(projectID: "proj_a", profile: "mira", sources: ["instagram"])) == "프로젝트를 찾지 못했어요")
        #expect(h.server.sent("PUT", "/projects/proj_a/customer-channel").count == 4)
        #expect(m.selectedProject?.customerChannel == nil)
    }

    // 끄기: DELETE /projects/{id}/customer-channel, 응답 프로젝트로 연결이 사라지고 만든 주제는 그대로(주제 삭제 요청 없음). 끄기 뒤 안내문이 있다.
    @Test func cu4_disconnectDeletesChannelKeepsTopicsAndExplains() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects", .ok(Fixture.page([Fixture.projectWithChannel("proj_a", "랜딩 페이지", profile: "mira", sources: ["instagram"])])))
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                Fixture.customerTopic("topic_a", title: "고객 A 문의", no: 5, source: "instagram"),
            ], counts: Fixture.counts)))
            $0.plugin("DELETE", "/projects/proj_a/customer-channel", .ok(Fixture.projectWithChannel("proj_a", "랜딩 페이지", profile: nil)))
        }
        let m = h.model
        #expect(m.selectedProject?.customerChannel?.profile == "mira")
        let topicsBefore = m.topics.items.map(\.id)

        #expect(await m.perform(.disconnectCustomerChannel(projectID: "proj_a")) == nil)
        let deletes = h.server.sent("DELETE", "/projects/proj_a/customer-channel")
        #expect(deletes.count == 1 && deletes[0].body.isEmpty)
        #expect(h.server.writes.count == 1)
        #expect(await waitUntil { m.selectedProject?.customerChannel == nil })
        #expect(CustomerChannelText.status(of: try #require(m.selectedProject)) == "연결 안 됨")
        #expect(m.topics.items.map(\.id) == topicsBefore)
        #expect(m.selectedTopicID == "topic_a")
        #expect(CustomerChannelText.disconnectedNotice == "고객 채널을 껐어요. 이미 만든 고객 주제와 대화는 그대로 남아 있어요.")
        #expect(CustomerChannelText.disconnectHint.contains("그대로 남아요"))
    }

    // 끄기 오류(없는 프로젝트 404 등)는 기존 오류 안내를 쓴다.
    @Test func cu4_disconnectFailureUsesExistingErrorText() async {
        let h = await TerminalHarness.make {
            $0.plugin("DELETE", "/projects/proj_a/customer-channel", .error(404, code: "project_not_found", message: "프로젝트를 찾지 못했어요"))
        }
        #expect(await h.model.perform(.disconnectCustomerChannel(projectID: "proj_a")) == "프로젝트를 찾지 못했어요")
        #expect(h.server.sent("DELETE", "/projects/proj_a/customer-channel").count == 1)
    }
}
