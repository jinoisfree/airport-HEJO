// 받은 답 머리줄 복사 아이콘(인계서 39839bd3 9절 T1~T5).
// 모델은 `TerminalHarness`(모의 서버·`RecordingClipboard`)로 돌리고 실제 키체인·`~/.hermes`를 쓰지 않는다.
// T3·T4는 뷰를 실제 창(NSWindow + NSHostingView, orderFront)에 띄워 이 프로세스의 AX 트리를 읽는다.
// 시험 프로세스가 자기 자신에게 AXPress를 보내면 실행기가 멈추므로(`ChatWidthHandleAXTests` 머리말) 누름은
// 버튼이 부르는 `feedback.copy(message, in: model)`를 직접 부르고, 버튼과 그 함수의 연결은 T5 원문 검사로 본다.
import AppKit
import ApplicationServices
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("받은 답 복사 아이콘", .serialized)
struct MessageCopyButtonTests {
    /// 마크다운 기호가 든 두 번째 답(JSON 안의 `\n`은 줄바꿈으로 읽힌다).
    private static let secondText = "**굵은 글** 과 `코드`\n- 항목 하나\n- 항목 둘"

    private static func harness() async -> TerminalHarness {
        await TerminalHarness.make { server in
            server.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([
                Fixture.message("msg_u1", seq: 1, user: true, text: "처음 질문"),
                Fixture.message("msg_a1", seq: 2, text: "첫째 답입니다"),
                Fixture.message("msg_a2", seq: 3, profile: "nova", text: #"**굵은 글** 과 `코드`\n- 항목 하나\n- 항목 둘"#),
            ])))
        }
    }

    // MARK: T1 (AC-3)

    @Test("T1 누른 답의 원문만 순서대로 클립보드에 넣고 요청은 없다")
    func t1_copiesOnlyThatAnswerWithoutRequests() async throws {
        let h = await Self.harness()
        defer { h.cleanup() }
        let model = h.model
        try #require(await waitUntil { model.messages.items.count == 3 })
        let clipboard = RecordingClipboard()
        model.clipboard = clipboard
        let first = try #require(model.messages.items.first { $0.id == "msg_a1" })
        let second = try #require(model.messages.items.first { $0.id == "msg_a2" })
        #expect(second.text == Self.secondText)
        let before = h.server.requests.count

        let feedback = MessageCopyFeedback()
        await feedback.copy(second, in: model, hold: .milliseconds(1))
        #expect(clipboard.copied == [Self.secondText])
        #expect(h.server.requests.count == before)

        await feedback.copy(first, in: model, hold: .milliseconds(1))
        #expect(clipboard.copied == [Self.secondText, "첫째 답입니다"])
        #expect(h.server.requests.count == before)
        #expect(model.notice == nil)
    }

    // MARK: T2 (AC-4)

    @Test("T2 복사 직후 체크 표시를 켜고 hold 뒤 끄며 다시 누르면 마지막 누름부터 센다")
    func t2_feedbackHoldsAndRestarts() async throws {
        #expect(MessageCopyFeedback.holdSeconds == 1.5)
        let h = await Self.harness()
        defer { h.cleanup() }
        let model = h.model
        try #require(await waitUntil { model.messages.items.count == 3 })
        let clipboard = RecordingClipboard()
        model.clipboard = clipboard
        let answer = try #require(model.messages.items.first { $0.id == "msg_a1" })

        // 한 번 누름: 복사 직후 켜지고 hold(200ms) 뒤 꺼진다.
        let feedback = MessageCopyFeedback()
        #expect(!feedback.copied)
        let single = Task { await feedback.copy(answer, in: model, hold: .milliseconds(200)) }
        #expect(await waitUntil { feedback.copied })
        #expect(clipboard.copied == ["첫째 답입니다"])
        await single.value
        #expect(!feedback.copied)

        // hold가 끝나기 전에 다시 누름: 첫 누름의 만료가 지나도 켜진 채다. 두 번째 누름의 hold를 넉넉히 길게 두어
        // 첫 누름 만료 시점(첫 Task가 끝난 때)에 두 번째 만료가 아직 오지 않게 한다.
        let again = MessageCopyFeedback()
        let firstPress = Task { await again.copy(answer, in: model, hold: .milliseconds(400)) }
        #expect(await waitUntil { again.copied })
        let secondPress = Task { await again.copy(answer, in: model, hold: .seconds(3)) }
        await firstPress.value
        #expect(again.copied)
        await secondPress.value
        #expect(!again.copied)
        #expect(clipboard.copied == ["첫째 답입니다", "첫째 답입니다", "첫째 답입니다"])
    }

    @Test("T2 모델에 없는 메시지와 다른 주제의 메시지는 복사하지 않고 체크 표시도 켜지 않는다")
    func t2_missingOrOtherTopicDoesNotTurnOn() async throws {
        let h = await Self.harness()
        defer { h.cleanup() }
        let model = h.model
        try #require(await waitUntil { model.messages.items.count == 3 })
        let clipboard = RecordingClipboard()
        model.clipboard = clipboard
        let answer = try #require(model.messages.items.first { $0.id == "msg_a1" })

        // 모델에 없는 메시지: 기존 안내가 뜨고 체크 표시는 켜지지 않는다.
        var missing = answer
        missing.id = "msg_없음"
        let feedback = MessageCopyFeedback()
        #expect(model.notice == nil)
        await feedback.copy(missing, in: model, hold: .seconds(5))
        #expect(!feedback.copied)
        #expect(clipboard.copied.isEmpty)
        #expect(model.notice == "복사할 메시지를 찾지 못했어요.")

        // 다른 주제의 메시지: 주제 B(빈 대화)로 옮긴 뒤 주제 A의 답을 넘긴다.
        await model.perform(.selectTopic("topic_b"))
        try #require(await waitUntil { model.selectedTopicID == "topic_b" && model.messages.items.isEmpty })
        await feedback.copy(answer, in: model, hold: .seconds(5))
        #expect(!feedback.copied)
        #expect(clipboard.copied.isEmpty)
        #expect(model.notice == "복사할 메시지를 찾지 못했어요.")
    }

    // MARK: 실제 창과 AX 트리

    private static func show<V: View>(_ view: V, width: CGFloat) -> NSWindow {
        // 창 없는(또는 앱 시작 전) 호스팅에서는 AX 트리가 만들어지지 않는다.
        NSApplication.shared.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: width, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = NSHostingView(rootView: AnyView(
            view.frame(width: width).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .environment(\.palette, TerminalPalette.make(isDark: true))
                .environment(\.hejoReduceMotion, true)))
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private static func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
    }

    private static func help(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXHelpAttribute as CFString, &value) == .success ? value as? String : nil
    }

    /// 조건에 맞는 AX 요소가 나타날 때까지 트리를 다시 읽는다(SwiftUI가 AX 트리를 늦게 만들 수 있다).
    private static func nodes(
        _ window: NSWindow, until condition: ([StudioViewLabels.Node]) -> Bool
    ) async -> [StudioViewLabels.Node] {
        var latest: [StudioViewLabels.Node] = []
        _ = await waitUntil(timeout: .seconds(10)) {
            window.contentView?.layoutSubtreeIfNeeded()
            latest = StudioViewLabels.nodes(window)
            return condition(latest)
        }
        return latest
    }

    private static func agentMessage(_ id: String, text: String, state: MessageState, error: ItemError? = nil) -> Message {
        Message(
            id: id, topicID: "topic_a", seq: 9, authorKind: .agent, authorProfile: "atlas", deliveryID: "dlv_\(id)",
            text: text, state: state, error: error, createdAt: Fixture.ts,
            completedAt: state == .streaming ? nil : Fixture.ts)
    }

    private static func row(_ message: Message, model: TerminalModel) -> some View {
        MessageRow(message: message, members: [], gate: "G1", model: model)
            .padding(.horizontal, BubbleMetrics.listHorizontalPadding)
    }

    // MARK: T3 (AC-1·2·5)

    @Test("T3 글이 있는 직원 답의 머리줄 평가 아이콘 오른쪽에 복사 아이콘이 하나 보인다")
    func t3_rowShowsCopyIconInHeader() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let model = h.model

        // (가) 평가 가능한 완료 답.
        let done = Self.agentMessage("msg_t3a", text: "머리줄 확인용 본문", state: .completed)
        #expect(AgentRowRules.showsCopyButton(for: done) && AnswerRatingModel.canRate(done))
        let windowA = Self.show(Self.row(done, model: model), width: 600)
        defer { Self.close(windowA) }
        let a = await Self.nodes(windowA) { nodes in
            nodes.contains { $0.identifier == "message.copy" } && nodes.contains { $0.identifier == "message.rating.bad" }
                && nodes.contains { $0.label.contains("머리줄 확인용 본문") }
        }
        let copies = a.filter { $0.identifier == "message.copy" }
        try #require(copies.count == 1, "복사 요소 수 \(copies.count), 트리: \(a.map { "\($0.identifier)|\($0.label)" })")
        let copy = copies[0]
        #expect(copy.label == "답 복사")
        #expect(Self.help(copy.element) == "복사")
        let bad = try #require(a.first { $0.identifier == "message.rating.bad" })
        let body = try #require(
            a.first { $0.label.contains("머리줄 확인용 본문") && $0.identifier != "message.copy" },
            "본문 글 요소가 없다: \(a.map { "\($0.identifier)|\($0.label)" })")
        let copyFrame = try #require(StudioViewLabels.frame(copy.element))
        let badFrame = try #require(StudioViewLabels.frame(bad.element))
        let bodyFrame = try #require(StudioViewLabels.frame(body.element))
        #expect(copyFrame.minX >= badFrame.maxX, "복사 \(copyFrame) / 별로다 \(badFrame)")
        #expect(abs(copyFrame.midY - badFrame.midY) <= 2, "복사 \(copyFrame) / 별로다 \(badFrame)")
        // AX 좌표는 왼쪽 위 원점: 머리줄은 본문 글보다 위다.
        #expect(copyFrame.maxY <= bodyFrame.minY, "복사 \(copyFrame) / 본문 \(bodyFrame)")

        // (나) 글이 있는 실패·중단·진행 중 답: 복사 요소는 정확히 하나. 평가 요소 유무는 기존 규칙(`canRate`: 진행 중만 불가)을 따른다.
        // 실패·중단 답은 기존 규칙상 평가 가능하므로 평가 요소가 없는 사례는 글이 있는 진행 중 답으로 확인한다.
        let failed = Self.agentMessage(
            "msg_t3b", text: "도중까지 쓴 답", state: .failed, error: ItemError(code: "hermes_failed", message: "실패"))
        let streaming = Self.agentMessage("msg_t3s", text: "쓰는 중인 답", state: .streaming)
        #expect(!AnswerRatingModel.canRate(streaming))
        for message in [failed, Self.agentMessage("msg_t3c", text: "중단 전까지 쓴 답", state: .cancelled), streaming] {
            let window = Self.show(Self.row(message, model: model), width: 600)
            defer { Self.close(window) }
            let nodes = await Self.nodes(window) { $0.contains { $0.identifier == "message.copy" } }
            let found = nodes.filter { $0.identifier == "message.copy" }
            #expect(found.count == 1, "\(message.state): \(nodes.map { "\($0.identifier)|\($0.label)" })")
            #expect(found.first?.label == "답 복사")
            #expect(found.first.flatMap { Self.help($0.element) } == "복사")
            #expect(nodes.contains { $0.identifier == "message.rating.bad" } == AnswerRatingModel.canRate(message))
        }

        // (다) 글이 빈 직원 답, (라) 사용자 메시지: 복사 요소가 없다. 행이 그려진 것은 다른 요소(평가·본문)로 확인한다.
        let empty = Self.agentMessage("msg_t3d", text: " \n\t ", state: .completed)
        #expect(!AgentRowRules.showsCopyButton(for: empty))
        let windowC = Self.show(Self.row(empty, model: model), width: 600)
        defer { Self.close(windowC) }
        let c = await Self.nodes(windowC) { $0.contains { $0.identifier == "message.rating.bad" } }
        #expect(c.contains { $0.identifier == "message.rating.bad" }, "빈 답 행이 그려지지 않았다")
        #expect(!c.contains { $0.identifier == "message.copy" })

        let user = Message(
            id: "msg_t3e", topicID: "topic_a", seq: 10, authorKind: .user, text: "사용자가 보낸 글", state: .completed,
            recipients: ["atlas"], createdAt: Fixture.ts)
        #expect(!AgentRowRules.showsCopyButton(for: user))
        let windowD = Self.show(Self.row(user, model: model), width: 600)
        defer { Self.close(windowD) }
        let d = await Self.nodes(windowD) { $0.contains { $0.label.contains("사용자가 보낸 글") } }
        #expect(d.contains { $0.label.contains("사용자가 보낸 글") }, "사용자 행이 그려지지 않았다")
        #expect(!d.contains { $0.identifier == "message.copy" })
    }

    // MARK: T4 (AC-4·5)

    @Test("T4 실제 창의 복사 아이콘 도움말이 복사 직후 '복사했어요', hold 뒤 '복사'다")
    func t4_buttonHelpFollowsFeedback() async throws {
        let h = await Self.harness()
        defer { h.cleanup() }
        let model = h.model
        try #require(await waitUntil { model.messages.items.count == 3 })
        model.clipboard = RecordingClipboard()
        let answer = try #require(model.messages.items.first { $0.id == "msg_a2" })
        let feedback = MessageCopyFeedback()
        let window = Self.show(MessageCopyButton(message: answer, model: model, feedback: feedback).fixedSize(), width: 120)
        defer { Self.close(window) }

        let idle = await Self.nodes(window) { $0.contains { $0.identifier == "message.copy" } }
        let idleNode = try #require(idle.first { $0.identifier == "message.copy" })
        #expect(idleNode.label == "답 복사")
        #expect(Self.help(idleNode.element) == "복사")

        // 도움말을 읽을 시간을 넉넉히 두려고 hold를 2초로 둔다.
        let press = Task { await feedback.copy(answer, in: model, hold: .seconds(2)) }
        try #require(await waitUntil { feedback.copied })
        let during = await Self.nodes(window) { nodes in
            nodes.contains { $0.identifier == "message.copy" && Self.help($0.element) == "복사했어요" }
        }
        let duringNode = try #require(during.first { $0.identifier == "message.copy" })
        #expect(feedback.copied, "도움말을 읽기 전에 hold가 끝났다")
        #expect(Self.help(duringNode.element) == "복사했어요")
        #expect(duringNode.label == "답 복사")

        await press.value
        #expect(!feedback.copied)
        let after = await Self.nodes(window) { nodes in
            nodes.contains { $0.identifier == "message.copy" && Self.help($0.element) == "복사" }
        }
        let afterNode = try #require(after.first { $0.identifier == "message.copy" })
        #expect(Self.help(afterNode.element) == "복사")
        #expect(afterNode.label == "답 복사")

        for copied in [false, true] {
            let icon = MessageCopyButton.icon(copied: copied)
            #expect(NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil) != nil)
        }
        #expect(MessageCopyButton.icon(copied: false) == ("doc.on.doc", "답 복사", "복사"))
        #expect(MessageCopyButton.icon(copied: true) == ("checkmark", "답 복사", "복사했어요"))
    }

    // MARK: T5 (AC-3 배선)

    @Test("T5 버튼은 feedback.copy를 부르고 ChatView는 평가 조건 밖에서 버튼을 둔다")
    func t5_wiring() throws {
        let button = try SourceFiles.terminalView("MessageCopyButton.swift")
        #expect(button.contains("Task { await feedback.copy(message, in: model) }"))
        #expect(button.contains(#".accessibilityIdentifier("message.copy")"#))

        let chat = try SourceFiles.terminalView("ChatView.swift")
        #expect(chat.contains("@Local private var copyFeedback = MessageCopyFeedback()"))
        let call = "MessageCopyButton(message: message, model: model, feedback: copyFeedback)"
        let rateOpen = "if AnswerRatingModel.canRate(message) {"
        let copyOpen = "if AgentRowRules.showsCopyButton(for: message) {"
        let callRange = try #require(chat.range(of: call))
        let copyRange = try #require(chat.range(of: copyOpen))
        let rateRange = try #require(chat.range(of: rateOpen))
        let ratingView = try #require(chat.range(of: "AnswerRatingView(message: message, model: model, rating: rating)"))
        // 순서: 평가 조건 → 평가 뷰 → (평가 블록 닫힘) → 복사 조건 → 복사 버튼.
        #expect(rateRange.upperBound <= ratingView.lowerBound)
        #expect(ratingView.upperBound <= copyRange.lowerBound)
        #expect(copyRange.upperBound <= callRange.lowerBound)
        // 평가 블록이 복사 조건 앞에서 닫힌다: 평가 조건부터 복사 조건까지 중괄호 수가 맞는다.
        let between = chat[rateRange.lowerBound..<copyRange.lowerBound]
        #expect(between.filter { $0 == "{" }.count == between.filter { $0 == "}" }.count)
        // 복사 버튼은 이 한 곳에서만 부른다.
        #expect(chat.components(separatedBy: call).count == 2)
    }
}
