// HEJO v1 10단계 추가 7(갈래 D). 채팅 본문이 서식 렌더러(`FormattedMessageText`)를 쓰고, 칩(R1)이 직원 정보·주제 선택으로 이어지며,
// 대화 복사(H9)는 원문 마크다운을 그대로 둔다는 것을 단정한다. 렌더러 자체 시험은 `Markdown/` 폴더(갈래 R)에 있다.
import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

// MARK: 칩 해석(순수 규칙)

@Suite struct MarkdownChipRoutingTests {
    private func member(_ profile: String, _ name: String) -> Member {
        Member(profile: profile, displayName: name, status: .standby, joinedAt: "2026-01-01T00:00:00Z")
    }

    private func topic(_ id: String, no: Int) throws -> Topic {
        try JSONDecoder().decode(Topic.self, from: Data(Fixture.topic(id, title: "주제 \(no)", no: no).utf8))
    }

    // R1: '@흑우에게'는 칩 글자가 '흑우에게'로 온다. 직원 이름과 접두가 같으면 그 직원이고, 여럿이면 가장 긴 이름이 이긴다.
    @Test func r1_mentionResolvesLongestPrefix() {
        let members = [member("hw", "흑"), member("heugu", "흑우"), member("atlas", "Atlas")]
        #expect(MarkdownChipRouting.member(forMention: "흑우에게", members: members)?.profile == "heugu")
        #expect(MarkdownChipRouting.member(forMention: "흑우", members: members)?.profile == "heugu")
        #expect(MarkdownChipRouting.member(forMention: "흑에게", members: members)?.profile == "hw")
        // 프로필 이름으로도 일치하고, 대소문자는 가리지 않는다.
        #expect(MarkdownChipRouting.member(forMention: "atlas에게", members: members)?.profile == "atlas")
        #expect(MarkdownChipRouting.member(forMention: "ATLAS", members: members)?.profile == "atlas")
        // 프로필이 표시 이름보다 길면 더 긴 쪽(프로필)을 따른다.
        let split = [member("nova", "노"), member("nova-research", "연구")]
        #expect(MarkdownChipRouting.member(forMention: "nova-research에게", members: split)?.profile == "nova-research")
        #expect(MarkdownChipRouting.member(forMention: "nova에게", members: split)?.profile == "nova")
    }

    // R1: 길이가 같은 후보는 앞선 직원, 일치가 없거나 빈 이름이면 아무 직원도 아니다.
    @Test func r1_mentionWithoutMatchResolvesNothing() {
        let members = [member("a1", "Same"), member("a2", "Same"), member("empty", "")]
        #expect(MarkdownChipRouting.member(forMention: "Same님", members: members)?.profile == "a1")
        #expect(MarkdownChipRouting.member(forMention: "없는사람", members: members) == nil)
        #expect(MarkdownChipRouting.member(forMention: "", members: members) == nil)
        #expect(MarkdownChipRouting.member(forMention: "  ", members: members) == nil)
        #expect(MarkdownChipRouting.member(forMention: "흑우", members: []) == nil)
        #expect(MarkdownChipRouting.action(forMention: "없는사람", members: members) == nil)
        // 이름 일부만 쓴 칩('@Sam')은 더 긴 이름의 앞부분일 뿐이라 일치로 보지 않는다.
        #expect(MarkdownChipRouting.member(forMention: "Sam", members: members) == nil)
    }

    @Test func r1_mentionActionIsShowAgentInfo() {
        let members = [member("atlas", "Atlas")]
        guard case .showAgentInfo(let profile)? = MarkdownChipRouting.action(forMention: "Atlas에게", members: members) else {
            Issue.record("showAgentInfo 동작이 아니다"); return
        }
        #expect(profile == "atlas")
    }

    // R1: 편명 칩은 지금 불러온 주제 중 편명이 같은 주제를 고른다. 없는 편명은 무시.
    @Test func r1_flightChipSelectsThatTopicAndIgnoresUnknown() throws {
        let topics = [try topic("topic_a", no: 1), try topic("topic_b", no: 2)]
        #expect(MarkdownChipRouting.topic(forFlight: "HJ002", topics: topics)?.id == "topic_b")
        #expect(MarkdownChipRouting.topic(forFlight: "hj001", topics: topics)?.id == "topic_a")
        #expect(MarkdownChipRouting.topic(forFlight: "HJ999", topics: topics) == nil)
        #expect(MarkdownChipRouting.topic(forFlight: "", topics: topics) == nil)
        guard case .selectTopic(let id)? = MarkdownChipRouting.action(forFlight: "HJ002", topics: topics) else {
            Issue.record("selectTopic 동작이 아니다"); return
        }
        #expect(id == "topic_b")
        #expect(MarkdownChipRouting.action(forFlight: "HJ999", topics: topics) == nil)
    }
}

// MARK: 칩 누르기 → 모델 상태

@MainActor @Suite struct MarkdownChipModelTests {
    /// 본문 서식에서 칩 링크를 눌렀을 때와 같은 길(속성 문자열의 링크 → `MarkdownLinkRouter` → 칩 해석 → 동작).
    private func press(_ markdown: String, model: TerminalModel) async {
        let router = MarkdownLinkRouter(
            onMention: { name in if let action = MarkdownChipRouting.action(forMention: name, members: model.crew) { model.submit(action) } },
            onFlight: { code in if let action = MarkdownChipRouting.action(forFlight: code, topics: model.topics.items) { model.submit(action) } },
            open: { _ in })
        let styled = MarkdownStyler.attributed(MarkdownInlineParser.parse(markdown), bodySize: 13.5, theme: .dark)
        for link in styled.runs.compactMap(\.link) { router.handle(link) }
    }

    // R1: `@직원` 칩 → 그 직원의 정보 팝오버(`GET /agents/{profile}`).
    @Test func r1_mentionChipOpensAgentInfo() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/agents/atlas", .ok(#"{"profile":"atlas","display_name":"Atlas","role":"developer","toolsets":[],"skills":[]}"#))
        }
        let m = h.model
        #expect(m.agentInfoPanel == nil)
        await press("확인은 @Atlas에게 맡겼어요", model: m)
        #expect(await waitUntil { m.agentInfoPanel?.profile == "atlas" && m.agentInfoPanel?.phase == .loaded })
        #expect(h.server.sent("GET", "/agents/atlas").count == 1)
    }

    // R1: 프로젝트에 없는 직원 칩은 아무 일도 하지 않는다(요청도 팝오버도 없다).
    @Test func r1_mentionChipForUnknownStaffDoesNothing() async {
        let h = await TerminalHarness.make()
        let m = h.model
        let topicBefore = m.selectedTopicID
        await press("@없는사람 에게", model: m)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(m.agentInfoPanel == nil)
        #expect(m.selectedTopicID == topicBefore)
        #expect(h.server.sent("GET", "/agents/없는사람").isEmpty)
    }

    // R1: 편명 칩 → 그 주제 선택(C3와 같은 선택). 없는 편명은 무시.
    @Test func r1_flightChipSelectsTopic() async {
        let h = await TerminalHarness.make()
        let m = h.model
        #expect(m.selectedTopicID == "topic_a")
        await press("HJ002 에서 이어 가요", model: m)
        #expect(await waitUntil { m.selectedTopicID == "topic_b" })
        #expect(await waitUntil { h.server.sent("GET", "/topics/topic_b/messages").count == 1 })
        await press("HJ999 는 없어요", model: m)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(m.selectedTopicID == "topic_b")
    }
}

// MARK: 본문 연결(소스·모양)

@MainActor @Suite struct MarkdownChatBodyTests {
    // 컨트롤 R1(D 쪽): 직원 답·사용자 메시지·카드 대체 글 세 자리가 모두 `MessageBodyText`(= `FormattedMessageText`)를 쓰고,
    // 본문을 그냥 `Text(message.text)`로 그리는 곳은 없다. 실패·취소 안내 같은 고정 문구(`stateLine`)는 그대로 `Text`다.
    @Test func r1_everyMessageBodyUsesFormattedRenderer() throws {
        let source = try SourceFiles.terminalView("ChatView.swift")
        #expect(source.components(separatedBy: "MessageBodyText(").count - 1 == 2, "사용 2곳(사용자 말풍선·직원 글 말풍선)")
        #expect(try SourceFiles.terminalView("MessageBodyText.swift").contains("FormattedMessageText("))
        #expect(source.contains("source: message.text") && source.contains("CustomerCardRules.fallbackText(for: message)"))
        #expect(!source.contains("Text(message.text)"))
        #expect(!source.contains("Text(CustomerCardRules.fallbackText"))
        #expect(source.contains("if let line = stateLine"))
        // 라이트 테마의 검은 사용자 말풍선만 다크 계열 서식 색을 쓴다.
        #expect(source.contains("scheme: palette.isDark ? nil : .dark"))
    }

    private func decode(_ json: String) throws -> Message { try JSONDecoder().decode(Message.self, from: Data(json.utf8)) }

    // 서식 본문이 말풍선 폭을 끝까지 채우지 않는다: 짧은 글은 짧게, 긴 글은 말풍선 폭에서 줄바꿈.
    @Test func r1_shortBodyShrinksAndLongBodyWraps() async {
        let model = await TerminalHarness.make(ready: false).model
        func width(_ text: String) -> (width: CGFloat, height: CGFloat) {
            let sink = SizeSink()
            let view = ReportLayout(sink: sink) { MessageBodyText(source: text, isStreaming: false, scheme: nil, members: [], model: model) }
                .frame(maxWidth: 276, alignment: .leading)
            _ = ViewProbe.host(view, width: 400)
            return (sink.size.width, sink.size.height)
        }
        let short = width("안녕")
        #expect(short.width > 0 && short.width < 60)
        let long = width(String(repeating: "가나다라 ", count: 40))
        #expect(long.width == 276)
        #expect(long.height > short.height * 3)
        // 제목·코드 블록·표도 같은 규칙으로 말풍선 폭 안에 있다.
        for text in ["# 제목", "```swift\nlet x = 1\n```", "| a | b |\n|---|---|\n| 1 | 2 |", "| " + String(repeating: "열 ", count: 80) + "|\n|---|\n| 값 |"] {
            #expect(width(text).width <= 276, "폭 초과: \(text.prefix(12))")
        }
    }

    // H9: 대화 복사는 렌더링과 상관없이 원문 마크다운(기호 그대로)을 클립보드 글에 넣는다.
    @Test func h9_exportKeepsRawMarkdownSource() throws {
        let raw = "# 결론\\n\\n**굵게** 와 `코드` 그리고 @Atlas HJ002\\n\\n> [!주의] 기한\\n\\n| a | b |\\n|---|---|\\n| 1 | 2 |\\n\\n```swift\\nlet x = 1\\n```"
        let expected = "# 결론\n\n**굵게** 와 `코드` 그리고 @Atlas HJ002\n\n> [!주의] 기한\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```swift\nlet x = 1\n```"
        let reply = try decode(Fixture.message("m1", seq: 1, text: raw))
        let mine = try decode(Fixture.message("m2", seq: 2, user: true, text: "**내** 질문"))
        let topic = try JSONDecoder().decode(Topic.self, from: Data(Fixture.topic("topic_a", title: "제목", no: 1).utf8))
        let member = Member(profile: "atlas", displayName: "Atlas", status: .standby, joinedAt: "2026-01-01T00:00:00Z")
        let output = ConversationExport.make(topic: topic, projectName: "flowave", messages: [mine, reply], members: [member])
        #expect(output.text.contains(expected))
        #expect(output.text.contains("나: **내** 질문"))
        // 서식 기호는 하나도 지워지거나 풀리지 않는다.
        for token in ["# 결론", "**굵게**", "`코드`", "> [!주의]", "|---|---|", "```swift", "```"] { #expect(output.text.contains(token), "\(token) 사라짐") }
    }

    // H6(메시지 한 개 복사)도 원문 마크다운이다.
    @Test func h6_copyMessageKeepsRawMarkdown() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([Fixture.message("md1", seq: 1, text: "# 제목\\n**굵게** `코드`")])))
        }
        let m = h.model
        #expect(await waitUntil { m.messages.items.contains { $0.id == "md1" } })
        await m.perform(.copyMessage(messageID: "md1"))
        let clipboard = try #require(m.clipboard as? RecordingClipboard)
        #expect(clipboard.copied == ["# 제목\n**굵게** `코드`"])
    }
}
