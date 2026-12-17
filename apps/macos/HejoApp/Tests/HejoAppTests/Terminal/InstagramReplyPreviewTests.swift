import Foundation
import HejoCore
import Testing

@testable import HejoApp

// 생성기의 손실을 재현한다. 기대값은 분할 전 원문에서 직접 얻는다.
private func chunks(_ source: String) -> [String] {
    let removed = "\u{200B}\u{2060}\u{FEFF}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}"
    var rest = source.unicodeScalars.filter { !removed.unicodeScalars.contains($0) }
        .map { $0.value < 32 ? Unicode.Scalar(32)! : $0 }[...]
    var result: [String] = []
    while !rest.isEmpty {
        let window = rest.prefix(500)
        let end = rest.count > 500 ? window.lastIndex { $0.properties.isWhitespace } ?? window.endIndex : window.endIndex
        let piece = String(String.UnicodeScalarView(rest[..<end])).trimmingCharacters(in: .whitespacesAndNewlines)
        if !piece.isEmpty { result.append(piece) }
        rest = rest[end...].drop(while: { $0.properties.isWhitespace })
    }
    return result
}

private func board(
    _ reply: String, label: String = "보낼 답장", question: String = "언제 오나요?", reason: String? = nil
) -> CustomerCard {
    let pending = label == "보낼 답장"
    let status = pending ? "승인 대기" : "보냄"
    let channel = "인스타그램 DM · 고객 A"
    var markdown = "\(status) · \(channel)"
    var sections = [CustomerCardSection(layout: "row", items: [
        .badge(text: status, tone: pending ? .warning : .good), .text(role: .caption, text: channel, tone: nil)
    ])]
    func appendSections(_ items: [CustomerCardElement]) {
        for start in stride(from: 0, to: items.count, by: 6) {
            sections.append(CustomerCardSection(items: Array(items[start...].prefix(6))))
        }
    }
    if pending {
        markdown += "\n\n고객 (1개)\n\n\(question)"
        appendSections([.text(role: .caption, text: "고객 (1개)", tone: nil)]
            + chunks(question).map { .text(role: .body, text: $0, tone: nil) })
    }
    markdown += "\n\n\(label)\n\(reply)"
    appendSections([.divider, .text(role: .caption, text: label, tone: nil)]
        + chunks(reply).map { .text(role: .body, text: $0, tone: nil) })
    if let reason {
        markdown += "\n\n근거: \(reason)"
        appendSections(chunks("근거: \(reason)").map { .text(role: .caption, text: $0, tone: nil) })
    }
    return CustomerCard(cards: [.composed(sections: sections)], next: pending ? ["승인", "거절", "의견", "종결"] : [], markdown: markdown)
}

@Suite struct InstagramReplyPreviewTests {
    private func preview(_ card: CustomerCard) -> String? {
        CustomerCardRules.instagramReplyText(card: card, isInstagram: true)
    }

    @Test(arguments: [499, 500, 501, 3501])
    func forcedSplitPreservesEveryScalar(count: Int) throws {
        let reply = String(repeating: "가", count: count - 2) + "e\u{301}"
        let sizes = chunks(reply).map { $0.unicodeScalars.count }
        #expect(sizes == Array(repeating: 500, count: count / 500) + (count % 500 == 0 ? [] : [count % 500]))
        let card = board(reply)
        if count == 3501 {
            #expect(card.cards.first?.sections.suffix(2).map { $0.items.count } == [6, 4])
        }
        let text = try #require(preview(card))
        #expect(Array(text.utf8) == Array(reply.utf8))
    }

    @Test func mixedWhitespaceDroppedByGeneratorSurvivesPreview() throws {
        let left = String(repeating: "가", count: 497)
        let right = String(repeating: "나", count: 300)
        let reply = left + " \u{2003}\u{00A0}  " + right
        #expect(chunks(reply) == [left, right])
        let text = try #require(preview(board(reply)))
        #expect(Array(text.utf8) == Array(reply.utf8))
    }

    @Test func replyOnlyPreservesParagraphsIndentationAndLiteralSymbols() throws {
        let reply = "**반갑습니다** 👩🏽‍💻\n\n\n    # [안내] _본문_\t글\n\n근거: 답장 속 문장"
            + "\u{0001}\u{200B}\u{2060}\u{FEFF}\u{202A}\u{202E}\u{2066}\u{2069}끝"
        #expect(chunks(reply) == ["**반갑습니다** 👩🏽‍💻       # [안내] _본문_ 글  근거: 답장 속 문장 끝"])
        let question = "질문\n\n보낼 답장\n고객이 적은 내용"
        for card in [board(reply, question: question), board(reply, question: question, reason: "배송 규정"),
                     board(reply, label: "보낸 답장")] {
            let text = try #require(preview(card))
            #expect(Array(text.utf8) == Array(reply.utf8))
        }
    }

    @Test func comparesEntireSplitReason() throws {
        let reply = "내일\n\n출발합니다."
        var card = board(reply, reason: String(repeating: "가", count: 3100) + "끝")
        let text = try #require(preview(card))
        #expect(Array(text.utf8) == Array(reply.utf8))
        card.markdown = String(card.markdown.dropLast()) + "오류"
        #expect(preview(card) == nil)
    }

    @Test func uncertainOrUnsupportedRepliesStayOnOriginalCard() {
        let card = board("출발합니다.")
        #expect(CustomerCardRules.instagramReplyText(card: card, isInstagram: false) == nil)
        #expect(preview(board("출발합니다.", label: "직접 보낸 답장")) == nil)
        #expect(preview(board("\u{200B}\n ")) == nil)
        var duplicate = card
        duplicate.cards += card.cards
        #expect(preview(duplicate) == nil)
        var missing = card
        missing.markdown = ""
        #expect(preview(missing) == nil)
        missing.markdown = "직접 보낼 답장\n출발합니다."
        #expect(preview(missing) == nil)
        #expect(preview(CustomerCard(cards: [], markdown: card.markdown)) == nil)
        var overflow = board(String(repeating: "가", count: 800))
        var sections = overflow.cards[0].sections
        sections[2].items[3] = .text(role: .body, text: "나머지 내용은 생략되었습니다.", tone: nil)
        overflow.cards = [.composed(sections: sections)]
        #expect(preview(overflow) == nil)
    }

    @Test @MainActor func onlyExplicitApprovalSendsAMessage() async throws {
        let reply = "안녕하세요 👋\n\n    **내일** 출발합니다."
        let card = board(reply, reason: "배송 안내")
        let json = String(decoding: try JSONEncoder().encode(card), as: UTF8.self)
        let escaped = String(decoding: try JSONEncoder().encode(card.markdown), as: UTF8.self).dropFirst().dropLast()
        let path = "/topics/topic_a/messages"
        let h = await TerminalHarness.make { server in
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                Fixture.customerTopic("topic_a", title: "고객 A 문의", no: 5, source: "instagram")
            ], counts: Fixture.counts)))
            server.plugin("GET", path, .ok(Fixture.page([
                Fixture.cardMessage("msg_card", seq: 1, card: json, text: String(escaped))
            ])))
            server.plugin("POST", path, .created(Fixture.sendResult(
                message: Fixture.message("msg_approval", seq: 2, user: true, text: "승인"),
                deliveries: [Fixture.delivery("dlv_approval", message: "msg_approval", state: "queued")],
                rule: "last_responder")))
        }
        defer { h.cleanup() }
        let model = h.model
        let clipboard = try #require(model.clipboard as? RecordingClipboard)
        let before = model.messages.items
        let loaded = try #require(before.last?.card)
        let text = try #require(CustomerCardRules.instagramReplyText(
            card: loaded, isInstagram: model.selectedTopic?.origin?.source == CustomerSource.instagram))
        func checkUnchanged() {
            #expect(h.server.writes.isEmpty)
            #expect(model.messages.items == before)
            let active = CustomerCardRules.activeButtons(in: model.messages.items, hasMoreBelow: model.messages.hasMoreBelow)
            #expect(active?.messageID == "msg_card")
            #expect(active?.labels == card.next)
            #expect(model.canPressCardButton)
        }
        let message = try #require(before.last)
        func height(isInstagram: Bool) -> CGFloat {
            let row = MessageRow(message: message, members: [], gate: "G1", model: model,
                                 cardButtons: card.next, isInstagram: isInstagram)
            return ViewProbe.fittingHeight(of: row, width: 600)
        }
        #expect(height(isInstagram: true) > height(isInstagram: false))
        let state = InstagramReplyPreviewState()
        #expect(!state.isPresented)
        checkUnchanged()
        state.open()
        #expect(state.isPresented)
        #expect(clipboard.copied.isEmpty)
        checkUnchanged()
        state.copy(text, to: model.clipboard)
        #expect(clipboard.copied.map { Array($0.utf8) } == [Array(reply.utf8)])
        checkUnchanged()
        state.close()
        #expect(!state.isPresented)
        checkUnchanged()
        #expect(await model.perform(.sendCardButton(messageID: "msg_card", label: "승인")) == nil)
        #expect(h.server.writes.count == 1)
        #expect(h.server.sent("POST", path).map { $0.json["text"] } == [.string("승인")])
    }
}
