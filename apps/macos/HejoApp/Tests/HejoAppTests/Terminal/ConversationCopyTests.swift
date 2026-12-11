// HEJO v1 10단계 추가(갈래 D). H9 '대화 복사': 전체 기록(모든 페이지)을 시간순 일반 글로 클립보드에 넣는다.
// 순수 변환(`ConversationExport`)과 동작(모의 서버에 나간 요청·가짜 클립보드)을 단정한다. 시험 이름은 `h9_`로 시작한다.
// 시각은 시간대를 KST(+09:00)로 고정해 단정한다(시험이 돌아가는 기기 시간대에 의존하지 않는다).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

private let kst = TimeZone(secondsFromGMT: 9 * 3600)!

/// 두 페이지 이상인 주제 장면. 최신 페이지부터 `before` 커서를 따라 맨 앞까지 간다: [7·6·5] → cur_2 → [4·3] → cur_1 → [2·1].
private enum ConversationScene {
    static let card = #"{"cards":[{"type":"composed","sections":[{"items":[{"kind":"text","role":"body","text":"카드 글"}]}]}],"next":["승인"],"markdown":"**카드 본문**"}"#

    static func message(_ id: String, seq: Int, minute: Int, user: Bool = false, profile: String = "atlas", text: String, state: String = "completed") -> String {
        Fixture.message(id, seq: seq, user: user, profile: profile, text: text, state: state, created: String(format: "2026-03-05T00:%02d:00Z", minute))
    }

    static let page3 = [
        message("m5", seq: 5, minute: 5, text: "일부 답", state: "failed"),
        message("m6", seq: 6, minute: 6, profile: "nova", text: "여기까지", state: "cancelled"),
        Fixture.message("m7", seq: 7, text: "쓰는 중", state: "streaming", activities: [Fixture.activity("act_1", name: "web_search", state: "running", ended: nil)], created: "2026-03-05T00:07:00Z"),
    ]
    static let page2 = [
        message("m3", seq: 3, minute: 3, user: true, text: "카드 보여 줘"),
        Fixture.cardMessage("m4", seq: 4, card: card, text: "카드 글"),
    ]
    static let page1 = [
        message("m1", seq: 1, minute: 0, user: true, text: "처음 질문"),
        message("m2", seq: 2, minute: 1, text: "답 1"),
    ]

    static func install(_ server: MockHejoServer, failAt: String? = nil) {
        server.plugin("GET", "/topics/topic_a/messages") { request in
            switch request.query["before"] {
            case nil: return .ok(Fixture.page(page3, before: "cur_2"))
            case "cur_2": return failAt == "cur_2" ? .error(500, code: "internal_error", message: "서버 오류") : .ok(Fixture.page(page2, before: "cur_1"))
            case "cur_1": return failAt == "cur_1" ? .error(500, code: "internal_error", message: "서버 오류") : .ok(Fixture.page(page1))
            default: return .error(404, code: "unrouted")
            }
        }
    }
}

// MARK: 순수 변환

@Suite struct ConversationExportTests {
    private func topic() throws -> Topic {
        try JSONDecoder().decode(Topic.self, from: Data(Fixture.topic("topic_a", title: "헤드라인 후보", no: 1).utf8))
    }

    private func decode(_ json: String) throws -> Message { try JSONDecoder().decode(Message.self, from: Data(json.utf8)) }

    private let members = [Member(profile: "atlas", displayName: "Atlas", status: .standby, joinedAt: "2026-01-01T00:00:00Z")]

    @Test func h9_exportFormatsHeaderThenOneLinePerMessageInTimeOrder() throws {
        // 일부러 순서를 섞어 넣어도 `seq` 순서로 나온다. 같은 id가 겹쳐 와도 한 번만.
        let items = try [
            decode(ConversationScene.message("m2", seq: 2, minute: 1, text: "답 1")),
            decode(ConversationScene.message("m1", seq: 1, minute: 0, user: true, text: "처음 질문")),
            decode(ConversationScene.message("m2", seq: 2, minute: 1, text: "답 1")),
        ]
        let output = ConversationExport.make(topic: try topic(), projectName: "flowave", messages: items, members: members, timeZone: kst)
        #expect(output.count == 2)
        #expect(output.text == """
        HJ001 flowave → 헤드라인 후보

        [2026-03-05 09:00] 나: 처음 질문
        [2026-03-05 09:01] Atlas: 답 1
        """)
    }

    @Test func h9_exportMarksFailedAndCancelledAndSkipsStreamingAndActivities() throws {
        let items = try [
            decode(ConversationScene.message("a", seq: 1, minute: 0, text: "일부 답", state: "failed")),
            decode(ConversationScene.message("b", seq: 2, minute: 1, text: "", state: "failed")),
            decode(ConversationScene.message("c", seq: 3, minute: 2, profile: "nova", text: "여기까지", state: "cancelled")),
            decode(Fixture.message("d", seq: 4, text: "쓰는 중", state: "streaming", activities: [Fixture.activity("act_1", name: "web_search")], created: "2026-03-05T00:03:00Z")),
            decode(Fixture.message("e", seq: 5, text: "도구 쓴 답", activities: [Fixture.activity("act_2", name: "web_search", context: "경쟁 사이트")], created: "2026-03-05T00:04:00Z")),
        ]
        let output = ConversationExport.make(topic: try topic(), projectName: "flowave", messages: items, members: members, timeZone: kst)
        #expect(output.count == 4)
        #expect(output.text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst(2).map(String.init) == [
            "[2026-03-05 09:00] Atlas: 일부 답 (실패)",
            "[2026-03-05 09:01] Atlas: (실패)",
            "[2026-03-05 09:02] nova: 여기까지 (중지됨)",
            "[2026-03-05 09:04] Atlas: 도구 쓴 답",
        ])
        #expect(!output.text.contains("쓰는 중") && !output.text.contains("web_search") && !output.text.contains("경쟁 사이트"))
    }

    @Test func h9_exportUsesCardMarkdownAndAttachmentLines() throws {
        let card = try decode(Fixture.cardMessage("c", seq: 1, card: ConversationScene.card, text: "카드 글"))
        let emptyMarkdown = try decode(Fixture.cardMessage("d", seq: 2, card: #"{"cards":[],"next":[],"markdown":""}"#, text: "마크다운 없음"))
        let plain = try decode(ConversationScene.message("p", seq: 3, minute: 2, user: true, text: "첨부 보냄"))
        let output = ConversationExport.make(
            topic: try topic(), projectName: nil, messages: [card, emptyMarkdown, plain], members: members, timeZone: kst,
            attachmentNames: { $0.id == "p" ? ["보고서.pdf", "사진.png"] : [] })
        #expect(output.text == """
        HJ001 → 헤드라인 후보

        [2026-01-01 09:00] Atlas: **카드 본문**
        [2026-01-01 09:00] Atlas: 마크다운 없음
        [2026-03-05 09:02] 나: 첨부 보냄
        [첨부: 보고서.pdf]
        [첨부: 사진.png]
        """)
    }

    @Test func h9_exportKeepsMultilineBodyAndHandlesUnknownAuthorAndTime() throws {
        var odd = try decode(ConversationScene.message("o", seq: 1, minute: 0, text: "줄1"))
        odd.text = "줄1\n줄2"
        odd.authorProfile = nil
        var badTime = try decode(ConversationScene.message("t", seq: 2, minute: 0, user: true, text: "시각 이상"))
        badTime.createdAt = "어제"
        let output = ConversationExport.make(topic: try topic(), projectName: "flowave", messages: [odd, badTime], members: [], timeZone: kst)
        #expect(output.text.hasSuffix("[2026-03-05 09:00] 직원: 줄1\n줄2\n[어제] 나: 시각 이상"))
        // 시간대가 다르면 시각만 달라진다.
        let utc = ConversationExport.make(topic: try topic(), projectName: "flowave", messages: [odd], members: [], timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(utc.text.contains("[2026-03-05 00:00] 직원: 줄1"))
        #expect(ConversationExport.doneText(count: 12) == "대화 12개를 복사했어요")
    }
}

// MARK: H9 동작

@Suite @MainActor struct ConversationCopyTests {
    // H9: 누르면 화면에 올라온 페이지(최신 3개)가 아니라 맨 앞 페이지까지 모두 읽어 시간순 글로 클립보드에 넣고, '대화 N개를 복사했어요'를 잠깐 보인다.
    @Test func h9_copyConversationReadsEveryPageAndPutsPlainTextOnClipboard() async {
        let h = await TerminalHarness.make { ConversationScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        let clipboard = RecordingClipboard()
        m.clipboard = clipboard
        m.conversationTimeZone = kst
        m.conversationNoticeDuration = .milliseconds(400)
        #expect(m.messages.items.map(\.id) == ["m5", "m6", "m7"])   // 화면에는 최신 페이지만 올라와 있다
        let writesBefore = h.server.writes.count
        let before = h.server.sent("GET", "/topics/topic_a/messages").count

        #expect(await m.perform(.copyConversation) == nil)
        let requests = h.server.sent("GET", "/topics/topic_a/messages").dropFirst(before)
        #expect(requests.map { $0.query["before"] } == [nil, "cur_2", "cur_1"])
        #expect(requests.allSatisfy { $0.query["limit"] == "100" && $0.query["after"] == nil })
        #expect(h.server.writes.count == writesBefore)   // 읽기(GET)만

        #expect(clipboard.copied == ["""
        HJ001 랜딩 페이지 → 헤드라인 후보

        [2026-03-05 09:00] 나: 처음 질문
        [2026-03-05 09:01] Atlas: 답 1
        [2026-03-05 09:03] 나: 카드 보여 줘
        [2026-01-01 09:00] Atlas: **카드 본문**
        [2026-03-05 09:05] Atlas: 일부 답 (실패)
        [2026-03-05 09:06] Nova: 여기까지 (중지됨)
        """])
        #expect(m.conversationCopyStatus == ConversationCopyStatus(topicID: "topic_a", text: "대화 6개를 복사했어요"))
        #expect(m.notice == nil && !m.isCopyingConversation)
        #expect(m.messages.items.map(\.id) == ["m5", "m6", "m7"])   // 화면 목록은 건드리지 않는다
        // 안내는 잠깐만 보인다.
        #expect(await waitUntil { m.conversationCopyStatus == nil })
        #expect(clipboard.copied.count == 1)
    }

    // H9: 읽기가 중간에 실패하면 오류 안내를 보이고 클립보드를 바꾸지 않는다(안내 문구도 없다).
    @Test func h9_readFailureShowsErrorAndLeavesClipboardUntouched() async {
        for failing in ["cur_2", "cur_1"] {
            let h = await TerminalHarness.make { ConversationScene.install($0, failAt: failing) }
            defer { h.cleanup() }
            let m = h.model
            let clipboard = RecordingClipboard()
            clipboard.copy("원래 있던 글")
            m.clipboard = clipboard
            let result = await m.perform(.copyConversation)
            #expect(result?.contains("대화를 복사하지 못했어요") == true, "\(failing): \(String(describing: result))")
            #expect(m.notice == result)
            #expect(clipboard.copied == ["원래 있던 글"], "\(failing): 클립보드가 바뀌었다")
            #expect(m.conversationCopyStatus == nil && !m.isCopyingConversation)
            // 다시 누르면(서버가 고쳐진 뒤) 복사된다.
            ConversationScene.install(h.server)
            #expect(await m.perform(.copyConversation) == nil)
            #expect(clipboard.copied.count == 2 && clipboard.copied[1].hasPrefix("HJ001 랜딩 페이지 → 헤드라인 후보\n\n"))
            #expect(m.notice == nil)
        }
    }

    // H9: 복사하는 동안 다시 눌러도 요청이 겹쳐 나가지 않는다(버튼은 진행 중 비활성).
    @Test func h9_pressWhileCopyingIsIgnored() async {
        let h = await TerminalHarness.make { ConversationScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        let clipboard = RecordingClipboard()
        m.clipboard = clipboard
        let gate = h.server.gate("GET", "/topics/topic_a/messages")
        let before = h.server.sent("GET", "/topics/topic_a/messages").count
        let first = Task { await m.perform(.copyConversation) }
        #expect(await waitUntil { m.isCopyingConversation })
        #expect(await m.perform(.copyConversation) != nil)   // 두 번째 누름은 아무 일도 하지 않는다
        gate.open()
        #expect(await first.value == nil)
        #expect(clipboard.copied.count == 1)
        #expect(h.server.sent("GET", "/topics/topic_a/messages").count - before == 3)   // 세 페이지, 한 번만
        #expect(!m.isCopyingConversation)
    }

    // H9: 빈 주제도 머리 줄만 복사하고 0개로 안내한다. 주제를 고르지 않았으면 아무 일도 하지 않는다.
    @Test func h9_emptyTopicCopiesHeaderOnlyAndNoTopicDoesNothing() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        let clipboard = RecordingClipboard()
        m.clipboard = clipboard
        await m.perform(.selectTopic("topic_b"))
        #expect(await waitUntil { m.messages.hasLoadedInitialPage && m.selectedTopicID == "topic_b" })
        #expect(await m.perform(.copyConversation) == nil)
        #expect(clipboard.copied == ["HJ002 랜딩 페이지 → 견적 정리\n"])
        #expect(m.conversationCopyStatus?.text == "대화 0개를 복사했어요" && m.conversationCopyStatus?.topicID == "topic_b")

        let idle = await TerminalHarness.make(ready: false)
        defer { idle.cleanup() }
        let clip2 = RecordingClipboard()
        idle.model.clipboard = clip2
        #expect(await idle.model.perform(.copyConversation) != nil)
        #expect(clip2.copied.isEmpty)
    }

    // H9: 이름표와 대응표. 버튼은 아이콘이고 도움말·접근성 이름이 '대화 복사'이며, 안내 문구는 접근성에 그대로 읽힌다(U가 AXPress로 찾는 이름).
    @Test func h9_buttonNamesAndControlMap() throws {
        #expect(TerminalControlMap.actions["H9"] == [.copyConversation])
        #expect(BoardingPassHeader.copyTitle == "대화 복사" && BoardingPassHeader.copyIdentifier == "chat.copyConversation")
        let chat = try SourceFiles.terminalView("ChatView.swift")
        #expect(chat.contains("\"chat.copyConversation.status\""))
        #expect(chat.contains("onCopy: { model.submit(.copyConversation) }"))
        #expect(chat.contains("isCopying: model.isCopyingConversation"))
        #expect(!chat.contains("CopyConversationButton"))   // 옛 머리 전용 버튼은 지웠다(버튼은 BoardingPassHeader 안)
    }
}
