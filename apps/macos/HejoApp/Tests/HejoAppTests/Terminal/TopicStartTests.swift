// hejo-v1-2 REQ-HV12-03 "무엇을 할까요?" 질문창 시험(T-03-02 ~ T-03-10, T-03-05b·05c). 기대값의 원본은 docs/changes/hejo-v1-2/handoff.md 7절이다.
// 모의 서버(`MockHejoServer`)에 실제로 나간 요청과 모델의 카드 상태(`TerminalModel.topicStart`)를 단정하고, [창] 시험은 실제 창
// (`TerminalPanel` + `NSHostingView(TerminalRootView)`)에 띄워 뷰 계층(입력칸 `ComposerNSTextView`, 첫 응답자)과 이 프로세스의
// 접근성 트리(SwiftUI 글자·단추 이름)를 관찰한다. 실제 키체인·트랙패드·`~/.hermes`를 쓰지 않는다. 일반 클립보드는 쓰지 않는다.
import AppKit
import ApplicationServices
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

// MARK: 응답 조립

enum StartFixture {
    static let path = "/projects/proj_a/topics/start"
    static let topicID = "topic_new"

    static func topic(title: String = "메일 확인해 줘", status: String = "BOARDING") -> String {
        Fixture.topic(topicID, title: title, no: 9, status: status)
    }

    static func userMessage(_ text: String) -> String {
        Fixture.message("msg_new", topic: topicID, seq: 1, user: true, text: text)
    }

    static func result(title: String = "메일 확인해 줘", text: String = "메일 확인해 줘", rule: String = "lead") -> String {
        #"{"topic":\#(topic(title: title)),"message":\#(userMessage(text)),"deliveries":[\#(Fixture.delivery("dlv_new", message: "msg_new", state: "queued"))],"recipient_rule":"\#(rule)"}"#
    }

    static func event(title: String, reason: String, previous: String?) -> String {
        let previousText = previous.map { "\"\($0)\"" } ?? "null"
        return #"{"topic":\#(topic(title: title)),"previous_status":\#(previousText),"reason":"\#(reason)","takeoff":false}"#
    }

    /// 새 주제의 대화·단건 조회·프로젝트 다시 읽기 응답.
    static func install(_ server: MockHejoServer, text: String = "메일 확인해 줘", topicTitle: String = "메일 확인해 줘") {
        server.plugin("GET", "/topics/\(topicID)/messages", .ok(Fixture.page([userMessage(text)])))
        server.plugin("GET", "/topics/\(topicID)", .ok(topic(title: topicTitle)))
        server.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지")))
    }
}

/// 시험이 바꾸는 시계.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var now: Date { lock.withLock { value } }
    func advance(minutes: Double) { lock.withLock { value = value.addingTimeInterval(minutes * 60) } }
}

/// 요청 번호에 따라 다른 응답을 주는 응답기.
final class SequenceResponder: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [MockReply]
    init(_ replies: [MockReply]) { self.replies = replies }
    func next(_ request: MockRequest) -> MockReply {
        lock.withLock { replies.count > 1 ? replies.removeFirst() : replies[0] }
    }
}

private func png() -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return bitmap.representation(using: .png, properties: [:])!
}

@MainActor
private func openCard(_ m: TerminalModel, text: String? = nil) async {
    await m.perform(.showOverlay(.newTopic))
    if let text { await m.perform(.setTopicStartText(text)) }
}

// MARK: 실제 창

@MainActor
final class TopicStartWindow {
    let window: TerminalPanel

    init(_ model: TerminalModel) async {
        NSApplication.shared.finishLaunching()
        window = TerminalPanel(
            contentRect: NSRect(x: 60, y: 60, width: 1280, height: 768), styleMask: TerminalWindowPolicy.styleMask, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.title = "hejo-test-topicstart-" + UUID().uuidString
        window.contentView = NSHostingView(rootView: TerminalRootView(model: model))
        window.makeKeyAndOrderFront(nil)
        await settle()
    }

    func settle() async {
        window.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(250))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func close() {
        window.orderOut(nil)
        window.close()
        window.contentView = nil
    }

    /// 질문창 입력칸(채팅 입력창과 같은 부품의 `ComposerNSTextView`, 식별자 `topicstart.input`).
    var input: ComposerNSTextView? {
        func search(_ view: NSView) -> ComposerNSTextView? {
            if let text = view as? ComposerNSTextView, text.accessibilityIdentifier() == TopicStartText.inputIdentifier { return text }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        return window.contentView.flatMap(search)
    }

    /// 이 창의 접근성 트리(`AXUIElementCreateApplication(getpid())`에서 제목이 이 창의 고유 제목인 창)에 보이는
    /// 글자(AXValue)·이름(AXTitle·AXDescription)·식별자 전부. 손쉬운 사용 권한이 없어 AX를 읽을 수 없으면 `nil`.
    func screenStrings() -> [String]? {
        window.contentView?.layoutSubtreeIfNeeded()
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        guard let windows = attribute(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as String) as? [AXUIElement],
              let mine = windows.first(where: { attribute($0, kAXTitleAttribute as String) as? String == window.title })
        else { return nil }
        var out: [String] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard depth < 60 else { return }
            for name in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute] as [String] {
                if let text = attribute(element, name) as? String, !text.isEmpty { out.append(text) }
            }
            for child in (attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
        }
        walk(mine, 0)
        return out
    }

    /// 식별자가 `id`인 AX 요소의 이름(AXTitle 또는 AXDescription). 없으면 `nil`.
    func title(of id: String) -> String? {
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        guard let windows = attribute(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as String) as? [AXUIElement],
              let mine = windows.first(where: { attribute($0, kAXTitleAttribute as String) as? String == window.title })
        else { return nil }
        func search(_ element: AXUIElement, _ depth: Int) -> String? {
            if attribute(element, kAXIdentifierAttribute as String) as? String == id {
                let title = attribute(element, kAXTitleAttribute as String) as? String
                return (title?.isEmpty == false ? title : nil) ?? attribute(element, kAXDescriptionAttribute as String) as? String
            }
            guard depth < 60 else { return nil }
            for child in (attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? [] {
                if let found = search(child, depth + 1) { return found }
            }
            return nil
        }
        return search(mine, 0)
    }

    /// 화면(AX 트리)에 그 글이 있는가. AX를 읽을 수 없는 환경이면 시험을 실패로 남긴다(이 시험은 화면 관찰이 목적이다).
    func shows(_ text: String) -> Bool {
        guard let strings = screenStrings() else {
            Issue.record("AX 트리를 읽지 못했다(AXIsProcessTrusted=\(AXIsProcessTrusted()))")
            return false
        }
        return strings.contains(text)
    }

    /// 앱의 정상 경로로 키 하나를 보낸다(`NSApplication.sendEvent`).
    func key(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        if NSApp.keyWindow !== window { window.makeKeyAndOrderFront(nil) }
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)!
        NSApp.sendEvent(event)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }
}

// MARK: 시험

@Suite(.serialized, .oneWindow) @MainActor struct TopicStartTests {
    // T-03-02 [창]: 여는 모습 — 머리글 "무엇을 할까요?", "주제 제목" 자리표시와 `/ 120`이 없고, 단추 `취소`·`보내기`, 입력칸이 첫 응답자.
    @Test func t03_02_cardOpensWithQuestionHeaderButtonsAndFocusedInput() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        let screen = await TopicStartWindow(m)
        defer { screen.close() }
        await m.perform(.showOverlay(.newTopic))
        #expect(m.overlay == .newTopic && m.topicStart != nil)
        #expect(await waitUntil { screen.input != nil }, "질문창 입력칸이 창에 없다")
        let input = try #require(screen.input)
        #expect(await waitUntil { screen.window.firstResponder === input }, "입력칸이 첫 응답자가 아니다")
        #expect(input.isEditable && input.string.isEmpty)
        #expect(await waitUntil { screen.shows(TopicStartText.title) }, "머리글이 화면에 없다: \(screen.screenStrings() ?? [])")
        let strings = screen.screenStrings() ?? []
        #expect(screen.title(of: "topicstart.cancel") == "취소" && screen.title(of: "topicstart.send") == "보내기", "단추 \(strings)")
        #expect(!strings.contains("다시 보내기") && !strings.contains("만들기") && !strings.contains("topicstart.retry"))
        #expect(!strings.contains("주제 제목") && !strings.contains { $0.contains("/ 120") }, "옛 제목 카드의 글이 남았다: \(strings)")
        #expect(m.topicStart?.buttons == [.cancel, .send])
        // 같은 부품: 채팅 입력창과 같은 `ComposerNSTextView`(여러 줄, 실행 취소 켜짐, 서식 없는 글).
        #expect(input.allowsUndo && !input.isRichText && input.isVerticallyResizable)
    }

    // T-03-03: 가짜 서버가 응답을 붙잡고 있는 동안 보내기를 세 번 요청해도 시작 요청은 1개. 응답 뒤 카드 닫힘, 새 주제가 목록 0번·선택됨,
    // 메시지 목록에 그 글, 카드의 글·첨부는 버려짐.
    @Test func t03_03_sendsOnceWhileWaitingThenSelectsNewTopicWithFirstMessage() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .created(StartFixture.result()))
            StartFixture.install($0)
        }
        defer { h.cleanup() }
        let m = h.model
        let gate = h.server.gate("POST", StartFixture.path)
        await openCard(m, text: "  메일 확인해 줘  ")
        await m.perform(.attachToTopicStart([PendingFile(name: "메모.txt", mime: "text/plain", data: Data("내용".utf8))]))
        #expect(m.canSendTopicStart)
        let first = Task { await m.perform(.sendTopicStart) }
        #expect(await waitUntil { h.server.sent("POST", StartFixture.path).count == 1 })
        #expect(m.topicStart?.isSending == true && !m.canSendTopicStart)
        #expect(await m.perform(.sendTopicStart) != nil)
        #expect(await m.perform(.sendTopicStart) != nil)
        #expect(h.server.sent("POST", StartFixture.path).count == 1)
        gate.open()
        #expect(await first.value == nil)
        let posts = h.server.sent("POST", StartFixture.path)
        #expect(posts.count == 1)
        #expect(posts[0].json["text"] == .string("메일 확인해 줘"))
        #expect(posts[0].json["to"] == nil && posts[0].json["mode"] == nil)
        if case .string(let key)? = posts[0].json["client_message_id"] { #expect(!key.isEmpty) } else { Issue.record("client_message_id가 없다") }
        if case .array(let files)? = posts[0].json["attachments"] { #expect(files.count == 1) } else { Issue.record("첨부가 실리지 않았다") }
        #expect(m.overlay == nil && m.topicStart == nil, "성공하면 카드가 닫히고 글·첨부를 버린다")
        #expect(await waitUntil { m.topics.items.first?.id == StartFixture.topicID })
        #expect(m.selectedTopicID == StartFixture.topicID)
        #expect(await waitUntil { m.messages.items.first?.id == "msg_new" && m.messages.items.first?.text == "메일 확인해 줘" })
        #expect(m.topics.items.filter { $0.id == StartFixture.topicID }.count == 1)
    }

    // T-03-04 [창]: 확정된 거절(422 + 계약 오류 본문) — 카드가 떠 있고 입력칸의 글과 첨부 표시가 그대로이며 이유가 화면에 있고 고칠 수 있다.
    // 주제 목록은 그대로. 다음 시도의 `client_message_id`가 다르다.
    @Test func t03_04_confirmedRejectionKeepsCardEditableWithReasonAndNewKey() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .error(422, code: "no_recipient", message: "받을 직원이 없습니다."))
        }
        defer { h.cleanup() }
        let m = h.model
        let before = m.topics.items.map(\.id)
        let screen = await TopicStartWindow(m)
        defer { screen.close() }
        await openCard(m, text: "지출 정리해 줘")
        await m.perform(.attachToTopicStart([PendingFile(name: "영수증.png", mime: "image/png", data: png())]))
        let reason = await m.perform(.sendTopicStart)
        let expected = TerminalErrorText.text(HejoError.noRecipient(ServerMessage()))
        #expect(reason == expected)
        #expect(m.overlay == .newTopic && m.topicStart?.phase == .editing && m.topicStart?.notice == expected)
        #expect(m.topicStart?.text == "지출 정리해 줘" && m.topicStart?.attachments.map(\.name) == ["영수증.png"])
        await screen.settle()
        let input = try #require(screen.input)
        #expect(input.string == "지출 정리해 줘")
        #expect(input.isEditable, "확정된 거절 뒤에는 고칠 수 있다")
        #expect(await waitUntil { screen.shows(expected) }, "이유가 화면에 없다: \(screen.screenStrings() ?? [])")
        #expect(screen.shows("영수증.png") && screen.shows("topicstart.attachment"), "첨부 표시가 화면에 없다")
        #expect(screen.title(of: "topicstart.send") == "보내기" && !screen.shows("다시 보내기"))
        #expect(m.topics.items.map(\.id) == before)
        // 고쳐서 다시 보낸다: 새 키.
        await m.perform(.setTopicStartText("@nova 지출 정리해 줘"))
        _ = await m.perform(.sendTopicStart)
        let posts = h.server.sent("POST", StartFixture.path)
        #expect(posts.count == 2)
        #expect(posts[0].json["client_message_id"] != nil && posts[0].json["client_message_id"] != posts[1].json["client_message_id"])
        #expect(posts[1].json["to"] == .array([.string("nova")]))
    }

    // T-03-05 [창]: 결과 모름 4가지(응답 없음 / 본문 없는 502 / 계약 형식 500 internal_error / 201에 잘린 JSON).
    // 카드가 떠 있고 "결과를 확인하지 못했어요"·`다시 보내기`·`취소`, 입력칸 잠김, 첨부 표시 그대로. `다시 보내기`는 키·글·to·첨부가 같고,
    // 성공하면 T-03-03의 성공 상태이며 주제는 목록에 1개. 500의 경우 서버 대역은 이미 만든 것으로 두고 처음 201을 재생한다.
    @Test func t03_05_unknownResultLocksCardAndRetryResendsTheSameRequest() async throws {
        let truncated = String(StartFixture.result(text: "@nova 화면 봐 줘", rule: "mention").prefix(90))
        let cases: [(String, MockReply)] = [
            ("응답 없음", .failure(.cannotConnectToHost)),
            ("본문 없는 502", .json(502, "")),
            ("계약 형식 500 internal_error", .error(500, code: "internal_error", message: "내부 오류")),
            ("201에 잘린 JSON", .json(201, truncated)),
        ]
        for (label, firstReply) in cases {
            let responder = SequenceResponder([firstReply, .created(StartFixture.result(text: "@nova 화면 봐 줘", rule: "mention"))])
            let h = await TerminalHarness.make {
                $0.plugin("POST", StartFixture.path) { responder.next($0) }
                StartFixture.install($0, text: "@nova 화면 봐 줘")
            }
            let m = h.model
            let screen = await TopicStartWindow(m)
            await openCard(m, text: "@nova 화면 봐 줘")
            await m.perform(.attachToTopicStart([PendingFile(name: "화면.png", mime: "image/png", data: png())]))
            _ = await m.perform(.sendTopicStart)
            #expect(m.overlay == .newTopic && m.topicStart?.phase == .unknownResult, "\(label): 결과 모름이어야 한다")
            #expect(m.topicStart?.isLocked == true && m.topicStart?.notice == TopicStartText.unknownResult)
            #expect(m.topicStart?.buttons == [.cancel, .retry])
            await screen.settle()
            #expect(await waitUntil { screen.shows(TopicStartText.unknownResult) }, "\(label): 안내가 화면에 없다")
            #expect(screen.title(of: "topicstart.retry") == "다시 보내기" && screen.title(of: "topicstart.cancel") == "취소", "\(label): 단추 \(screen.screenStrings() ?? [])")
            #expect(!screen.shows("topicstart.send"), "\(label): 결과 모름에는 `보내기`가 없다")
            #expect(screen.input?.isEditable == false && screen.input?.isSelectable == true, "\(label): 입력칸이 잠기지 않았다(복사는 가능)")
            #expect(screen.input?.string == "@nova 화면 봐 줘")
            #expect(screen.shows("화면.png"), "\(label): 첨부 표시가 없다")
            // 잠긴 동안 글·첨부를 고칠 수 없다.
            await m.perform(.setTopicStartText("바꾼 글"))
            await m.perform(.removeTopicStartAttachment(id: m.topicStart?.attachments.first?.id ?? ""))
            #expect(m.topicStart?.text == "@nova 화면 봐 줘" && m.topicStart?.attachments.count == 1)
            #expect(m.topics.items.allSatisfy { $0.id != StartFixture.topicID })

            #expect(await m.perform(.retryTopicStart) == nil, "\(label): 다시 보내기가 성공해야 한다")
            let posts = h.server.sent("POST", StartFixture.path)
            #expect(posts.count == 2)
            #expect(posts.count == 2 && posts[0].bodyText == posts[1].bodyText, "\(label): 다시 보내기 본문이 다르다")
            #expect(posts.first?.json["to"] == .array([.string("nova")]))
            #expect(m.overlay == nil && m.topicStart == nil)
            #expect(await waitUntil { m.topics.items.first?.id == StartFixture.topicID }, "\(label)")
            #expect(m.topics.items.filter { $0.id == StartFixture.topicID }.count == 1)
            #expect(m.selectedTopicID == StartFixture.topicID)
            #expect(await waitUntil { m.messages.items.filter { $0.id == "msg_new" }.count == 1 })
            screen.close()
            h.cleanup()
        }
    }

    // T-03-05b: 다시 보내기 기한(시계 주입). 59분 → 시작 요청 1개를 보낸다. 다른 카드에서 61분 → 시작 요청 0개, 안내가 만료 문구,
    // 주제 목록 읽기 1개, 단추는 `닫기`만.
    @Test func t03_05b_retryWindowIsOneHourFromTheFirstSend() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .failure(.timedOut))
        }
        defer { h.cleanup() }
        let m = h.model
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        m.now = { clock.now }
        #expect(TopicStartCard.startRetryWindow == 3600)

        await openCard(m, text: "메일 확인해 줘")
        _ = await m.perform(.sendTopicStart)
        #expect(m.topicStart?.phase == .unknownResult)
        clock.advance(minutes: 59)
        _ = await m.perform(.retryTopicStart)
        #expect(h.server.sent("POST", StartFixture.path).count == 2, "59분: 시작 요청 1개를 더 보낸다")
        #expect(m.topicStart?.phase == .unknownResult)

        // 다른 카드(새 키): 처음 보낸 때부터 61분 뒤.
        await m.perform(.dismissOverlay)
        await openCard(m, text: "다른 일")
        _ = await m.perform(.sendTopicStart)
        let starts = h.server.sent("POST", StartFixture.path).count
        #expect(starts == 3)
        let lists = h.server.sent("GET", "/projects/proj_a/topics").count
        clock.advance(minutes: 61)
        let notice = await m.perform(.retryTopicStart)
        #expect(h.server.sent("POST", StartFixture.path).count == starts, "61분: 시작 요청 0개")
        #expect(notice == TopicStartText.expired && m.topicStart?.notice == TopicStartText.expired)
        #expect(m.topicStart?.phase == .expired && m.topicStart?.buttons == [.close])
        #expect(await waitUntil { h.server.sent("GET", "/projects/proj_a/topics").count == lists + 1 }, "주제 목록 첫 쪽을 한 번 다시 읽는다")
        try? await Task.sleep(for: .milliseconds(200))
        #expect(h.server.sent("GET", "/projects/proj_a/topics").count == lists + 1)
        #expect(h.server.sent("GET", "/projects/proj_a/topics").last?.query["after"] == nil)
        // 그 뒤로는 다시 보내기를 눌러도 아무 요청도 없다. 글은 남아 있다(복사 가능).
        _ = await m.perform(.retryTopicStart)
        #expect(h.server.sent("POST", StartFixture.path).count == starts)
        #expect(m.topicStart?.text == "다른 일" && m.topicStart?.isLocked == true)
        // 바깥을 눌러도 닫히지 않고(재시도 기한 만료) `닫기`(dismissOverlay)로 닫힌다.
        await m.perform(.tapOverlayBackground)
        #expect(m.overlay == .newTopic)
        await m.perform(.dismissOverlay)
        #expect(m.overlay == nil && m.topicStart == nil)
    }

    // T-03-05c: 재생된 응답이 최신 제목을 덮지 않는다. 응답 유실 → created·renamed 이벤트 → 다시 보내기에 임시 제목이 든 처음 201 →
    // 안내판에 그 주제 1개, 제목 "정한 제목", 선택됨, 채팅 머리 제목도 "정한 제목". 이벤트를 못 받았으면 `GET /topics/{id}` 1번으로 읽은 제목.
    @Test func t03_05c_replayedResponseDoesNotOverwriteNewerTitle() async throws {
        do {
            let responder = SequenceResponder([.failure(.timedOut), .created(StartFixture.result())])
            let h = await TerminalHarness.make {
                $0.plugin("POST", StartFixture.path) { responder.next($0) }
                StartFixture.install($0, topicTitle: "정한 제목")
            }
            let m = h.model
            await openCard(m, text: "메일 확인해 줘")
            _ = await m.perform(.sendTopicStart)
            #expect(m.topicStart?.phase == .unknownResult)
            h.server.emit("topic.updated", id: "e-new-1", data: StartFixture.event(title: "메일 확인해 줘", reason: "created", previous: nil))
            h.server.emit("topic.updated", id: "e-new-2", data: StartFixture.event(title: "정한 제목", reason: "renamed", previous: "BOARDING"))
            #expect(await waitUntil { m.topics.items.first { $0.id == StartFixture.topicID }?.title == "정한 제목" })
            let gets = h.server.sent("GET", "/topics/\(StartFixture.topicID)").count
            #expect(await m.perform(.retryTopicStart) == nil)
            #expect(m.topics.items.filter { $0.id == StartFixture.topicID }.count == 1)
            #expect(m.topics.items.first { $0.id == StartFixture.topicID }?.title == "정한 제목")
            #expect(m.selectedTopicID == StartFixture.topicID)
            #expect(m.selectedTopic?.title == "정한 제목")
            try? await Task.sleep(for: .milliseconds(200))
            #expect(m.topics.items.first { $0.id == StartFixture.topicID }?.title == "정한 제목", "늦게라도 응답의 임시 제목으로 바뀌면 안 된다")
            #expect(h.server.sent("GET", "/topics/\(StartFixture.topicID)").count == gets, "이미 안내판에 있으면 다시 읽지 않는다")
            h.cleanup()
        }
        do {
            // 이벤트를 받지 못한 경우: 안내판에 없으니 `GET /topics/{id}`로 지금 상태를 읽어 넣는다.
            let responder = SequenceResponder([.failure(.timedOut), .created(StartFixture.result())])
            let h = await TerminalHarness.make {
                $0.plugin("POST", StartFixture.path) { responder.next($0) }
                StartFixture.install($0, topicTitle: "정한 제목")
            }
            let m = h.model
            await openCard(m, text: "메일 확인해 줘")
            _ = await m.perform(.sendTopicStart)
            #expect(await m.perform(.retryTopicStart) == nil)
            #expect(h.server.sent("GET", "/topics/\(StartFixture.topicID)").count == 1)
            #expect(await waitUntil { m.topics.items.first?.id == StartFixture.topicID })
            #expect(m.topics.items.first?.title == "정한 제목")
            #expect(m.selectedTopic?.title == "정한 제목")
            try? await Task.sleep(for: .milliseconds(200))
            #expect(h.server.sent("GET", "/topics/\(StartFixture.topicID)").count == 1)
            h.cleanup()
        }
        do {
            // 첫 시도의 성공은 응답의 topic을 넣는다(다시 읽지 않는다).
            let h = await TerminalHarness.make {
                $0.plugin("POST", StartFixture.path, .created(StartFixture.result()))
                StartFixture.install($0, topicTitle: "정한 제목")
            }
            let m = h.model
            await openCard(m, text: "메일 확인해 줘")
            #expect(await m.perform(.sendTopicStart) == nil)
            #expect(await waitUntil { m.topics.items.first?.id == StartFixture.topicID })
            #expect(m.topics.items.first?.title == "메일 확인해 줘")
            #expect(h.server.sent("GET", "/topics/\(StartFixture.topicID)").isEmpty)
            h.cleanup()
        }
    }

    // T-03-06: 시작 경로로 만든 주제에 `renamed` 이벤트가 오면 안내판 그 줄과 채팅 머리의 제목이 새 제목이다(기존 이벤트 처리 그대로).
    @Test func t03_06_renamedEventUpdatesBoardRowAndChatHeaderOfStartedTopic() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .created(StartFixture.result()))
            StartFixture.install($0)
        }
        defer { h.cleanup() }
        let m = h.model
        await openCard(m, text: "메일 확인해 줘")
        #expect(await m.perform(.sendTopicStart) == nil)
        #expect(await waitUntil { m.topics.items.first?.id == StartFixture.topicID })
        #expect(m.selectedTopic?.title == "메일 확인해 줘")
        h.server.emit("topic.updated", id: "e-rename", data: StartFixture.event(title: "메일 정리", reason: "renamed", previous: "BOARDING"))
        #expect(await waitUntil { m.topics.items.first { $0.id == StartFixture.topicID }?.title == "메일 정리" })
        #expect(m.selectedTopic?.title == "메일 정리")
        // 채팅 머리(ChatBoardingPass)는 `selectedTopic`을 그린다.
        let source = try SourceFiles.terminalView("ChatView.swift")
        #expect(source.contains("ChatBoardingPass(topic: topic"))
    }

    // T-03-07: 보내기 가능 규칙(공백, 20,000자, 보내는 중, 잠김), 바깥 눌러 닫기, Esc·취소.
    @Test func t03_07_sendRulesOutsideTapAndCancel() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .failure(.timedOut))
        }
        defer { h.cleanup() }
        let m = h.model
        await openCard(m)
        #expect(!m.canSendTopicStart)
        await m.perform(.setTopicStartText("  \n\t "))
        #expect(!m.canSendTopicStart)
        #expect(await m.perform(.sendTopicStart) != nil)
        #expect(h.server.sent("POST", StartFixture.path).isEmpty)
        await m.perform(.setTopicStartText(String(repeating: "가", count: 20_000)))
        #expect(m.canSendTopicStart)
        await m.perform(.setTopicStartText(String(repeating: "가", count: 20_001)))
        #expect(!m.canSendTopicStart)
        _ = await m.perform(.sendTopicStart)
        #expect(h.server.sent("POST", StartFixture.path).isEmpty)

        // 편집 중에는 바깥을 눌러 닫아도 글과 첨부를 각각 복원한다.
        await m.perform(.tapOverlayBackground)
        #expect(m.overlay == nil && m.hasNewTopicDraft)
        await openCard(m)
        #expect(m.topicStart?.text == String(repeating: "가", count: 20_001))
        await m.perform(.setTopicStartText(""))
        await m.perform(.attachToTopicStart([PendingFile(name: "a.txt", mime: "text/plain", data: Data("a".utf8))]))
        await m.perform(.tapOverlayBackground)
        #expect(m.overlay == nil && m.hasNewTopicDraft)
        await openCard(m)
        #expect(m.topicStart?.text == "" && m.topicStart?.attachments.map(\.name) == ["a.txt"])
        await m.perform(.removeTopicStartAttachment(id: m.topicStart?.attachments.first?.id ?? ""))
        await m.perform(.tapOverlayBackground)
        #expect(m.overlay == nil && m.topicStart == nil)

        #expect(!m.hasNewTopicDraft)

        // 보내는 중·잠김이면 보낼 수 없다.
        let gate = h.server.gate("POST", StartFixture.path)
        await openCard(m, text: "일")
        let sending = Task { await m.perform(.sendTopicStart) }
        #expect(await waitUntil { m.topicStart?.isSending == true })
        #expect(!m.canSendTopicStart)
        gate.open()
        _ = await sending.value
        #expect(m.topicStart?.isLocked == true && !m.canSendTopicStart)
        // 취소(dismissOverlay)로 닫히고 글을 버린다. 다시 열면 빈 새 카드(새 키).
        await m.perform(.dismissOverlay)
        #expect(m.overlay == nil && m.topicStart == nil)
        await openCard(m)
        #expect(m.topicStart?.text == "" && m.topicStart?.phase == .editing)

        // 키 규칙: 질문창의 Esc는 카드를 닫는다. 한글 조합 중·@ 목록이 열렸을 때는 아니다. 채팅 입력창은 그대로(passThrough).
        let card = ComposerKeyContext(escapeCancels: true)
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .escape), context: card) == .cancel)
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .escape, hasMarkedText: true), context: card) == .passThrough)
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .escape), context: ComposerKeyContext(mentionOpen: true, escapeCancels: true)) == .closeMention)
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .escape), context: ComposerKeyContext()) == .passThrough)
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .returnKey, hasMarkedText: true), context: card) == .passThrough)
    }

    @Test(arguments: ["취소", "바깥", "Esc"])
    func closingCardCommitsMarkedKorean(_ way: String) async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        m.setDraftText("채팅")
        let screen = await TopicStartWindow(m)
        defer { screen.close() }
        await openCard(m)
        try #require(await waitUntil { screen.input != nil && screen.window.firstResponder === screen.input })
        let input = try #require(screen.input)
        input.insertText("메일 ", replacementRange: input.selectedRange())
        input.setMarkedText("확", selectedRange: NSRange(location: 1, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        await screen.settle()
        try #require(input.hasMarkedText() && input.string == "메일 확")
        switch way {
        case "취소":
            let cancel = try #require(RowInteraction.find(screen.window, identifier: "topicstart.cancel").first)
            await RowInteraction.click(screen.window, cancel)
        case "바깥": await m.perform(.tapOverlayBackground)
        default: screen.key("\u{1b}", code: 53)
        }
        try #require(await waitUntil { m.overlay == nil })
        await screen.settle()
        await openCard(m)
        await screen.settle()
        #expect(m.topicStart?.text == "메일 확" && screen.input?.string == "메일 확")
        #expect(m.draft.text == "채팅" && h.server.sent("POST", StartFixture.path).isEmpty)
    }

    // T-03-07 [창]: 실제 창에서 입력칸에 Esc → 카드가 닫힌다. Enter는 보내기(한 번), 보내는 중의 Enter는 듣지 않는다.
    // 설정이 ⌘Enter면 Enter는 줄바꿈이고 ⌘Enter가 보낸다.
    @Test func t03_07_realWindowEscapeClosesAndSendKeyFollowsSettings() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .failure(.timedOut))
        }
        defer { h.cleanup() }
        let m = h.model
        let screen = await TopicStartWindow(m)
        defer { screen.close() }
        await openCard(m)
        #expect(await waitUntil { screen.input != nil && screen.window.firstResponder === screen.input })
        let input = try #require(screen.input)
        input.insertText("메일 확인", replacementRange: input.selectedRange())
        #expect(await waitUntil { m.topicStart?.text == "메일 확인" })
        screen.key("\u{1b}", code: 53)
        #expect(await waitUntil { m.overlay == nil }, "Esc로 닫히지 않았다")

        let gate = h.server.gate("POST", StartFixture.path)
        await openCard(m)
        #expect(await waitUntil { screen.input?.isEditable == true && screen.input?.string == "메일 확인" && screen.window.firstResponder === screen.input })
        let second = try #require(screen.input)
        second.selectAll(nil)
        second.insertText("보낼 글", replacementRange: second.selectedRange())
        #expect(await waitUntil { m.topicStart?.text == "보낼 글" })
        screen.key("\r", code: KeyCode.returnKey)
        #expect(await waitUntil { h.server.sent("POST", StartFixture.path).count == 1 })
        screen.key("\r", code: KeyCode.returnKey)
        screen.key("\r", code: KeyCode.returnKey, .command)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(h.server.sent("POST", StartFixture.path).count == 1, "보내는 중의 보내기 키는 듣지 않는다")
        gate.open()
        #expect(await waitUntil { m.topicStart?.phase == .unknownResult })
        await m.perform(.dismissOverlay)

        // ⌘Enter 설정: Enter는 줄바꿈, ⌘Enter는 보내기.
        h.change(ChatPreferences.Keys.sendKey, to: SendKeyChoice.commandEnter.rawValue)
        await openCard(m)
        #expect(await waitUntil { screen.input?.isEditable == true && screen.input?.string == "" && screen.window.firstResponder === screen.input })
        let third = try #require(screen.input)
        third.insertText("첫 줄", replacementRange: third.selectedRange())
        screen.key("\r", code: KeyCode.returnKey)
        third.insertText("둘째 줄", replacementRange: third.selectedRange())
        #expect(await waitUntil { m.topicStart?.text == "첫 줄\n둘째 줄" }, "Enter가 줄바꿈이 아니다: \(m.topicStart?.text ?? "")")
        let posts = h.server.sent("POST", StartFixture.path).count
        screen.key("\r", code: KeyCode.returnKey, .command)
        #expect(await waitUntil { h.server.sent("POST", StartFixture.path).count == posts + 1 })
        #expect(h.server.sent("POST", StartFixture.path).last?.json["text"] == .string("첫 줄\n둘째 줄"))
    }

    // T-03-08: 멘션 → `to`(있음 / 없음 / 모르는 이름). 규칙은 채팅 입력창과 같은 `RecipientResolver.mentions`, 후보도 같은 `MentionQuery`.
    @Test func t03_08_mentionsBecomeToAndUnknownNamesBlockSending() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .error(422, code: "not_a_member", message: "멤버 아님", details: #"{"profiles":["x"]}"#))
        }
        defer { h.cleanup() }
        let m = h.model
        await openCard(m, text: "@nova @Mira에게 정리 부탁")
        #expect(m.topicStartRecipient == RecipientResolver.resolve(text: "@nova @Mira에게 정리 부탁", members: m.crew, defaultRecipient: DefaultRecipient(profile: "atlas", reason: .lead)))
        _ = await m.perform(.sendTopicStart)
        #expect(h.server.sent("POST", StartFixture.path).last?.json["to"] == .array([.string("nova"), .string("mira")]))

        await m.perform(.setTopicStartText("멘션 없이 정리 부탁"))
        #expect(m.topicStartRecipient == .lead(try #require(m.crew.first { $0.profile == "atlas" })))
        _ = await m.perform(.sendTopicStart)
        #expect(h.server.sent("POST", StartFixture.path).count == 2)
        #expect(h.server.sent("POST", StartFixture.path).last?.json["to"] == nil, "멘션이 없으면 to를 보내지 않는다")

        await m.perform(.setTopicStartText("@ghost 해 줘"))
        #expect(m.topicStartRecipient == .unknownMention(["ghost"]))
        #expect(!m.canSendTopicStart)
        #expect(ComposerView.recipientNoticeText(m.topicStartRecipient) == "멤버가 아님")
        _ = await m.perform(.sendTopicStart)
        #expect(h.server.sent("POST", StartFixture.path).count == 2, "모르는 이름이 있으면 보내지 않는다(채팅 입력창과 같다)")

        // @ 후보 고르기: `@n`을 `@nova `로 바꾼다.
        await m.perform(.setTopicStartText("@n"))
        let query = try #require(MentionQuery.detect(text: "@n", caret: 2))
        let nova = try #require(MentionQuery.suggestions(for: query.query, members: m.crew).first)
        #expect(nova.profile == "nova")
        await m.perform(.applyTopicStartMention(nova, query))
        #expect(m.topicStart?.text == "@nova ")
    }

    // T-03-09: 첨부 — 붙여넣은 이미지·놓은 파일이 카드 첨부가 되고 요청에 실린다, 지우기, 폴더 거절, 개수·합계 크기 초과 안내, 디스크에 쓰지 않음.
    @Test func t03_09_attachmentsLiveInMemoryWithLimitsAndGoWithTheRequest() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-start-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("자료", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appendingPathComponent("메모.txt")
        try Data("메모 내용".utf8).write(to: note)
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .created(StartFixture.result()))
            StartFixture.install($0)
        }
        defer { h.cleanup() }
        let m = h.model
        await openCard(m, text: "메일 확인해 줘")
        let image = png()
        await m.perform(.attachToTopicStart([PendingFile(name: "붙여넣은 이미지.png", mime: "image/png", data: image)]))
        await m.perform(.attachURLsToTopicStart([note]))
        #expect(m.topicStart?.attachments.map(\.name) == ["붙여넣은 이미지.png", "메모.txt"])
        #expect(m.topicStart?.notice == nil)
        // 폴더: 채팅 입력창과 같은 안내.
        await m.perform(.attachURLsToTopicStart([folder.appendingPathComponent("자료", isDirectory: true)]))
        #expect(m.topicStart?.notice == ChatDropFiles.folderNotice(["자료"]))
        #expect(m.topicStart?.attachments.count == 2)
        // 지우기.
        let noteID = try #require(m.topicStart?.attachments.last?.id)
        await m.perform(.removeTopicStartAttachment(id: noteID))
        #expect(m.topicStart?.attachments.map(\.name) == ["붙여넣은 이미지.png"])

        // 개수 한도: 이미지 10개, 전체 20개.
        let tiny = Data("x".utf8)
        await m.perform(.attachToTopicStart((2...10).map { PendingFile(name: "i\($0).png", mime: "image/png", data: tiny) }))
        #expect(m.topicStart?.attachments.count == 10)
        await m.perform(.attachToTopicStart([PendingFile(name: "i11.png", mime: "image/png", data: tiny)]))
        #expect(m.topicStart?.attachments.count == 10 && m.topicStart?.notice == AttachmentRejection.tooManyImages.text)
        await m.perform(.attachToTopicStart((1...10).map { PendingFile(name: "f\($0).txt", mime: "text/plain", data: tiny) }))
        #expect(m.topicStart?.attachments.count == 20)
        await m.perform(.attachToTopicStart([PendingFile(name: "f11.txt", mime: "text/plain", data: tiny)]))
        #expect(m.topicStart?.attachments.count == 20 && m.topicStart?.notice == AttachmentRejection.tooMany.text)

        // 합계 16 MiB: 9 MiB 두 개 중 둘째는 받지 않는다.
        await m.perform(.dismissOverlay)
        await openCard(m, text: "메일 확인해 줘")
        #expect(m.topicStart?.attachments.count == 20)
        for file in m.topicStart?.attachments ?? [] {
            await m.perform(.removeTopicStartAttachment(id: file.id))
        }
        #expect(m.topicStart?.attachments.isEmpty == true)
        let nine = Data(count: 9 * 1024 * 1024)
        await m.perform(.attachToTopicStart([PendingFile(name: "a.bin", mime: "application/octet-stream", data: nine)]))
        await m.perform(.attachToTopicStart([PendingFile(name: "b.bin", mime: "application/octet-stream", data: nine)]))
        #expect(m.topicStart?.attachments.map(\.name) == ["a.bin"])
        #expect(m.topicStart?.notice == AttachmentRejection.totalTooLarge(name: "b.bin").text)
        #expect(m.topicStart?.notice?.contains("16MB") == true)
        await m.perform(.removeTopicStartAttachment(id: m.topicStart?.attachments.first?.id ?? ""))
        await m.perform(.attachToTopicStart([PendingFile(name: "붙여넣은 이미지.png", mime: "image/png", data: image)]))
        await m.perform(.attachURLsToTopicStart([note]))

        // 보낼 때 함께 간다(name·mime·data_base64). 병렬 시험이 쓰는 공용 임시 폴더 대신 이 시험의 첨부 폴더만 확인한다.
        let tempBefore = Set(try FileManager.default.subpathsOfDirectory(atPath: folder.path))
        #expect(await m.perform(.sendTopicStart) == nil)
        let tempAfter = Set(try FileManager.default.subpathsOfDirectory(atPath: folder.path))
        #expect(tempAfter == tempBefore, "보내는 동안 첨부 폴더의 파일 목록이 바뀌었다")
        #expect(try Data(contentsOf: note) == Data("메모 내용".utf8))
        let post = try #require(h.server.sent("POST", StartFixture.path).last)
        #expect(post.json["attachments"] == .array([
            .object(["name": .string("붙여넣은 이미지.png"), "mime": .string("image/png"), "data_base64": .string(image.base64EncodedString())]),
            .object(["name": .string("메모.txt"), "mime": .string("text/plain"), "data_base64": .string(Data("메모 내용".utf8).base64EncodedString())]),
        ]))
        // 질문창 코드는 디스크에 쓰지 않는다(메모리에만 둔다).
        for file in ["Logic/TopicStartCard.swift", "Views/TopicStartCardView.swift"] {
            let url = RepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Terminal/\(file)")
            let source = try String(contentsOf: url, encoding: .utf8)
            for word in ["write(to", "createFile", "FileHandle", "UserDefaults", "temporaryDirectory"] {
                #expect(!source.contains(word), "\(file)에 \(word)")
            }
        }
    }

    // T-03-09 [창]: 실제 창에서 카드에 파일을 끌어다 놓으면 카드 첨부가 되고(이름·지우기 표시), 폴더는 안내, 글은 입력칸 커서 자리에 들어간다.
    // 끌기 받는 곳은 AppKit이 실제 끌기에서 쓰는 찾기로 정한다(`ChatDropRig.dragTarget`). 끌기 클립보드는 이름 있는 시험용이다.
    @Test func t03_09_realWindowDropOnCardAttachesFilesAndInsertsText() async throws {
        let h = await TerminalHarness.make()
        await h.model.perform(.showOverlay(.newTopic))
        let rig = await ChatDropRig(harness: h)
        defer { rig.tearDown() }
        let m = h.model
        #expect(await waitUntil { rig.find(ComposerNSTextView.self, where: { $0.accessibilityIdentifier() == TopicStartText.inputIdentifier }) != nil })
        let input = try #require(rig.find(ComposerNSTextView.self, where: { $0.accessibilityIdentifier() == TopicStartText.inputIdentifier }))
        let point = input.convert(NSPoint(x: input.bounds.midX, y: input.bounds.midY), to: nil)

        rig.load(files: [rig.file("보고서.txt")])
        let dropped = await rig.drop(at: point)
        #expect(dropped.performed, "카드 위 파일 놓기가 받아지지 않았다(받는 곳 \(String(describing: dropped.target)))")
        #expect(await waitUntil { m.topicStart?.attachments.map(\.name) == ["보고서.txt"] })
        #expect(rig.probe.drops.isEmpty, "채팅 칸 받는 곳이 받으면 안 된다")
        #expect(h.server.sent("POST", "/topics/topic_a/attachments").isEmpty, "주제에 올리지 않는다(메모리에만)")

        rig.load(files: [rig.directory("자료")])
        _ = await rig.drop(at: point)
        #expect(await waitUntil { m.topicStart?.notice == ChatDropFiles.folderNotice(["자료"]) })
        #expect(m.topicStart?.attachments.count == 1)

        await m.perform(.setTopicStartText("앞뒤"))
        await rig.settle()
        input.setSelectedRange(NSRange(location: 1, length: 0))
        rig.load(text: "[글]")
        // 입력칸 바로 위(카드 머리글과 입력칸 사이)에 놓는다: 입력칸 밖이므로 지금 커서 자리에 들어간다(채팅 칸과 같은 규칙).
        let inputRect = input.convert(input.bounds, to: nil)
        let textDrop = await rig.drop(at: NSPoint(x: inputRect.midX, y: inputRect.maxY + 20))
        #expect(textDrop.performed)
        #expect(await waitUntil { m.topicStart?.text == "앞[글]뒤" }, "놓은 글이 커서 자리에 들어가지 않았다: \(m.topicStart?.text ?? "")")
    }

    // T-03-10: 프로젝트를 고르지 않았을 때의 안내(지금과 같다), 옛 `createTopic(title:)` 동작이 앱 코드에 남지 않음. 제목 바꾸기(C7)는
    // `ControlInventoryTests.c7_topicMenuArchivesAndRenames`가, 조작 목록 C4는 `c4_newTopicOpensQuestionCardAndStartsTopic`이 본다.
    @Test func t03_10_noProjectNoticeAndOldTitleFlowIsGone() async throws {
        let h = await TerminalHarness.make(ready: false) {
            $0.plugin("GET", "/projects", .ok(Fixture.page([])))
        }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.projects.hasLoadedInitialPage && m.eventStream == .live })
        #expect(m.selectedProjectID == nil)
        await openCard(m, text: "메일 확인해 줘")
        #expect(await m.perform(.sendTopicStart) == TopicStartText.noProject)
        #expect(m.topicStart?.notice == "프로젝트를 먼저 골라 주세요")
        #expect(h.server.writes.isEmpty)

        let sources = RepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources", isDirectory: true)
        let files = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        #expect(files.contains { $0.lastPathComponent == "TopicStartCardView.swift" })
        for url in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            // 첫 질문 없이 주제를 만드는 곳은 둘뿐이다: 음성대화의 그날 주제, 예약 결과를 받을 `새 대화 만들기`.
            #expect(!text.contains("createTopic(") || ["LiveVoiceCallServer.swift", "ScheduleDesk.swift"].contains(url.lastPathComponent), "\(url.lastPathComponent)에 옛 새 주제 경로가 남았다")
            #expect(!text.contains("prompt: \"주제 제목\", limit: ContractConstants.topicTitleMaxChars, model: model) {"), "\(url.lastPathComponent)")
        }
        #expect(!TerminalAction.Name.allCases.map(\.rawValue).contains("createTopic"))
        // `NameCard`는 프로젝트·제목 바꾸기가 계속 쓴다.
        let overlay = try SourceFiles.terminalView("OverlayHost.swift")
        #expect(overlay.contains("case .newTopic: TopicStartCardView(model: model)"))
        #expect(overlay.contains("title: \"주제 제목 바꾸기\"") && overlay.contains("title: \"프로젝트 이름 바꾸기\""))
    }
}

// MARK: 시크릿 대화(계약 6절 **시크릿 대화**)

/// 시크릿 모드로 시작하기, 첨부를 막기, 이미 있는 시크릿 주제의 첨부·삭제 대상.
@Suite(.serialized, .oneWindow) @MainActor struct SecretTopicStartTests {
    private static let toggle = "topicstart.secret"
    private static let guide = "topicstart.secret.guide"

    private func note(_ name: String = "메모.txt") -> PendingFile {
        PendingFile(name: name, mime: "text/plain", data: Data("내용".utf8))
    }

    /// 임시 폴더의 `.json` 파일(관제실에서는 외부 대화 가져오기로 해석되는 모양).
    private func jsonFile() throws -> URL {
        let root = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(root) }
        let url = URL(fileURLWithPath: String(cString: root)).appendingPathComponent(UUID().uuidString + ".json")
        try Data("[]".utf8).write(to: url)
        return url
    }

    private func secret(_ topic: String) -> String { topic.dropLast() + #","secret":true}"# }

    /// 실제 창에서 토글을 마우스로 누른다.
    private func press(_ window: NSWindow) async throws {
        try #require(await waitUntil { !RowInteraction.find(window, identifier: Self.toggle).isEmpty }, "토글이 화면에 없다")
        let node = try #require(RowInteraction.find(window, identifier: Self.toggle).first)
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        await SkillClick.click(window, node)
    }

    // AC-7.1·7.2 [창]: 새 카드의 토글은 꺼져 있고, 누르면 켜지며 설명이 보인다. 다시 누르면 되돌아가고, 닫았다 열면 꺼져 있다.
    @Test func toggleStartsOffShowsTheGuideAndResetsInANewCard() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        let screen = await TopicStartWindow(m)
        defer { screen.close() }
        await openCard(m)
        #expect(await waitUntil { screen.title(of: Self.toggle) == "시크릿 모드" }, "토글 이름이 화면에 없다: \(screen.screenStrings() ?? [])")
        #expect(m.topicStart?.secret == false && !screen.shows(TopicStartText.secretGuide))

        try await press(screen.window)
        #expect(await waitUntil { m.topicStart?.secret == true }, "토글을 눌러도 켜지지 않는다")
        #expect(await waitUntil {
            screen.shows("이미 아는 기억은 쓰지만 이 대화는 새로 기억하지 않아요. 대화와 웹 검색만 되고, 파일과 사진은 붙일 수 없어요.")
        }, "설명이 화면에 없다")

        try await press(screen.window)
        #expect(await waitUntil { m.topicStart?.secret == false && !screen.shows(TopicStartText.secretGuide) }, "되돌려지지 않는다")

        try await press(screen.window)
        #expect(await waitUntil { m.topicStart?.secret == true })
        await m.perform(.dismissOverlay)
        await openCard(m)
        #expect(m.topicStart?.secret == false, "새로 연 카드에서는 꺼져 있다")
    }

    // AC-7.1 [창]: 가장 좁은 라이트 창의 카드 너비에서도 토글과 단추가 겹치지 않고 설명이 여러 줄로 다 보인다.
    @Test func narrowCardKeepsToggleButtonsAndGuideWhole() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        await openCard(m, text: "메일 확인해 줘")
        m.setTopicStartSecret(true)
        let width = LightWindowLayout.minimumSize.width - 24 - 32
        let window = RowInteraction.show(TopicStartCardView(model: m).frame(width: width).fixedSize(), size: CGSize(width: width + 40, height: 420))
        defer { RowInteraction.close(window) }
        func frame(_ id: String) -> CGRect { RowInteraction.find(window, identifier: id).first?.frame ?? .zero }
        #expect(await waitUntil { frame(Self.guide).height > 0 && frame("topicstart.send").width > 0 })
        let toggle = frame(Self.toggle), cancel = frame("topicstart.cancel"), send = frame("topicstart.send"), guide = frame(Self.guide)
        #expect(toggle.maxX <= cancel.minX && cancel.maxX <= send.minX, "겹친다: \(toggle) \(cancel) \(send)")
        #expect(send.maxX - toggle.minX <= width + 1, "카드 밖으로 나갔다")
        let whole = NSAttributedString(string: TopicStartText.secretGuide, attributes: [.font: NSFont.systemFont(ofSize: 11)])
            .boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
        #expect(guide.width <= width + 1 && guide.height >= whole.height - 2, "설명이 잘렸다: \(guide), 다 보이려면 \(whole)")
    }

    // AC-1.4: 켜고 보내면 `secret: true`가 실리고, 결과를 몰라 잠긴 동안에는 바꿀 수 없으며, `다시 보내기`의 본문도 같다. 끄면 키가 없다.
    @Test func startAndRetryCarryTheSameSecretValue() async throws {
        let responder = SequenceResponder([.failure(.timedOut), .created(StartFixture.result(title: "시크릿 대화"))])
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path) { responder.next($0) }
            StartFixture.install($0, topicTitle: "시크릿 대화")
        }
        defer { h.cleanup() }
        let m = h.model
        await openCard(m, text: "메일 확인해 줘")
        m.setTopicStartSecret(true)
        await m.perform(.dismissOverlay)
        #expect(m.overlay == nil && m.hasNewTopicDraft)
        await openCard(m)
        try #require(m.topicStart?.text == "메일 확인해 줘" && m.topicStart?.secret == true)
        _ = await m.perform(.sendTopicStart)
        #expect(m.topicStart?.phase == .unknownResult)
        m.setTopicStartSecret(false)
        #expect(m.topicStart?.secret == true, "잠긴 카드에서는 바꿀 수 없다")
        #expect(await m.perform(.retryTopicStart) == nil)
        let posts = h.server.sent("POST", StartFixture.path)
        try #require(posts.count == 2)
        #expect(posts[0].json["secret"] == .bool(true) && posts[1].json["secret"] == .bool(true))
        #expect(posts[0].bodyText == posts[1].bodyText)

        // 켰다가 끄고 보내면 일반 주제와 같은 본문이다.
        await openCard(m, text: "메일 확인해 줘")
        m.setTopicStartSecret(true)
        m.setTopicStartSecret(false)
        #expect(await m.perform(.sendTopicStart) == nil)
        #expect(h.server.sent("POST", StartFixture.path).count == 3)
        #expect(h.server.sent("POST", StartFixture.path).last?.json["secret"] == nil)
    }

    // 옛 서버의 거절(`400`, `details.field: "secret"`): 업데이트 안내가 보이고 글과 토글은 그대로다. 끄면 안내가 사라지고 일반 주제로 보낼 수 있다.
    @Test func oldServerRejectionAsksForAnUpdateAndKeepsTheText() async throws {
        let responder = SequenceResponder([
            .error(400, code: "invalid_request", message: "알 수 없는 필드입니다: secret", details: #"{"field":"secret"}"#),
            .created(StartFixture.result()),
        ])
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path) { responder.next($0) }
            StartFixture.install($0)
        }
        defer { h.cleanup() }
        let m = h.model
        await openCard(m, text: "메일 확인해 줘")
        m.setTopicStartSecret(true)
        let expected = "서버의 HEJO를 업데이트하면 쓸 수 있어요. 글은 보내지 않았어요."
        #expect(await m.perform(.sendTopicStart) == expected)
        #expect(m.topicStart?.notice == expected && m.topicStart?.phase == .editing)
        #expect(m.topicStart?.text == "메일 확인해 줘" && m.topicStart?.secret == true)
        m.setTopicStartSecret(false)
        #expect(m.topicStart?.notice == nil)
        #expect(await m.perform(.sendTopicStart) == nil)
        #expect(h.server.sent("POST", StartFixture.path).last?.json["secret"] == nil)
    }

    // 서버의 첨부 거절(`details.field: "attachments"`)도 같은 첨부 문구다. 다른 필드의 거절은 그대로다.
    @Test func serverAttachmentRejectionUsesTheSameText() {
        func text(_ field: String) -> String {
            TerminalErrorText.text(HejoError.invalidRequest(ServerMessage(code: "invalid_request", message: "서버 글", details: ["field": .string(field)])))
        }
        #expect(text("attachments") == "시크릿 대화에는 파일과 사진을 붙일 수 없어요.")
        #expect(text("text") != text("attachments") && text("text") != text("secret"))
    }

    // AC-7.5: 먼저 붙인 파일은 버리지 않고, 뺄 때까지 보내기를 막으며 이유를 보인다. 켠 동안에는 새로 붙일 수 없다.
    @Test func filesAttachedBeforeStayAndBlockSendingUntilRemoved() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("POST", StartFixture.path, .created(StartFixture.result()))
            StartFixture.install($0)
        }
        defer { h.cleanup() }
        let m = h.model
        let url = try jsonFile()
        defer { try? FileManager.default.removeItem(at: url) }
        await openCard(m, text: "메일 확인해 줘")
        await m.perform(.attachToTopicStart([note()]))
        #expect(m.canSendTopicStart)
        m.setTopicStartSecret(true)
        #expect(m.topicStart?.attachments.map(\.name) == ["메모.txt"], "붙인 파일을 버리면 안 된다")
        #expect(m.topicStartWarning == "시크릿 대화에는 파일과 사진을 붙일 수 없어요." && !m.canSendTopicStart)
        #expect(await m.perform(.sendTopicStart) == TopicStartText.secretFiles)
        #expect(h.server.sent("POST", StartFixture.path).isEmpty)

        await m.perform(.removeTopicStartAttachment(id: m.topicStart?.attachments.first?.id ?? ""))
        #expect(m.topicStartWarning == nil && m.canSendTopicStart)
        await m.perform(.attachToTopicStart([PendingFile(name: "사진.png", mime: "image/png", data: png())]))
        #expect(m.topicStart?.attachments.isEmpty == true && m.topicStart?.notice == TopicStartText.secretFiles)
        m.setTopicStartSecret(true)
        #expect(m.topicStart?.notice == nil)
        await m.perform(.attachURLsToTopicStart([url]))
        #expect(m.topicStart?.attachments.isEmpty == true && m.topicStart?.notice == TopicStartText.secretFiles)
        #expect(await m.perform(.sendTopicStart) == nil)
        let post = try #require(h.server.sent("POST", StartFixture.path).last)
        #expect(post.json["secret"] == .bool(true) && post.json["attachments"] == nil)
    }

    // AC-7.5 [창]: 시크릿 카드에 파일을 끌어다 놓으면 붙지 않고 이유가 화면에 보인다.
    @Test func droppingAFileOnASecretCardShowsTheReason() async throws {
        let h = await TerminalHarness.make()
        await openCard(h.model)
        h.model.setTopicStartSecret(true)
        let rig = await ChatDropRig(harness: h)
        defer { rig.tearDown() }
        let m = h.model
        rig.window.title = "hejo-test-secret-" + UUID().uuidString
        #expect(await waitUntil { rig.find(ComposerNSTextView.self, where: { $0.accessibilityIdentifier() == TopicStartText.inputIdentifier }) != nil })
        let input = try #require(rig.find(ComposerNSTextView.self, where: { $0.accessibilityIdentifier() == TopicStartText.inputIdentifier }))
        rig.load(files: [rig.file("보고서.txt")])
        let dropped = await rig.drop(at: input.convert(NSPoint(x: input.bounds.midX, y: input.bounds.midY), to: nil))
        #expect(dropped.performed)
        #expect(await waitUntil { m.topicStart?.notice == TopicStartText.secretFiles })
        #expect(m.topicStart?.attachments.isEmpty == true)
        #expect(await waitUntil {
            RowInteraction.find(rig.window, identifier: "topicstart.notice").contains { $0.value == TopicStartText.secretFiles }
        }, "이유가 화면에 없다")
    }

    // AC-7.5: 관제실의 시크릿 카드에서는 외부 대화 가져오기보다 첨부 거절이 먼저다. 가져오기를 고르던 파일도 뺄 때까지 막고, 기억에도 첨부에도 넣지 않는다.
    @Test func secretCardRefusesFilesBeforeOfferingRecallImport() async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        m.recallIntentInference = { _ in nil }
        #expect(await m.enterHead())
        #expect(await waitUntil { m.selectedTopic?.id == ControlRoomScene.topicID && m.composerRecipient.canSend })
        let url = try jsonFile()
        defer { try? FileManager.default.removeItem(at: url) }

        await openCard(m, text: "기억해 줘")
        m.setTopicStartSecret(true)
        await m.perform(.attachURLsToTopicStart([url]))
        #expect(m.recallChat == nil && m.topicStart?.notice == TopicStartText.secretFiles)

        m.setTopicStartSecret(false)
        await m.perform(.attachURLsToTopicStart([url]))
        let session = try #require(m.recallChat, "일반 카드에서는 지금처럼 가져오기를 묻는다")
        m.setTopicStartSecret(true)
        #expect(m.topicStartWarning == TopicStartText.secretFiles && !m.canSendTopicStart)
        #expect(await m.perform(.sendTopicStart) == TopicStartText.secretFiles)
        await m.reviewRecallChat(session)
        await m.useOrdinaryAttachment(session)
        #expect(m.topicStart?.attachments.isEmpty == true)
        #expect(h.server.sent("POST", "/head/recall").isEmpty)
        m.cancelRecallChat()
        #expect(m.topicStartWarning == nil && m.canSendTopicStart)
    }

    // AC-7.5: 이미 있는 시크릿 주제에는 고른 파일·붙여 넣은 사진·앱이 만든 파일·브라우저 사진 어느 것도 올라가지 않고 같은 이유가 보인다.
    @Test(arguments: [false, true], ["고른 파일", "붙여 넣은 사진", "앱이 만든 파일"])
    func existingSecretTopicRefusesEveryAttachmentPath(inControlRoom: Bool, path: String) async throws {
        let project = inControlRoom ? ControlRoomScene.projectID : "proj_a"
        let id = inControlRoom ? ControlRoomScene.topicID : "topic_a"
        let topic = secret(Fixture.topic(id, project: project, title: "시크릿 대화", no: 1, recipient: inControlRoom ? "default" : "atlas"))
        let h = await TerminalHarness.make {
            if inControlRoom { ControlRoomScene.install($0) }
            $0.plugin("GET", "/projects/\(project)/topics", .ok(Fixture.page([topic], counts: Fixture.counts)))
            $0.plugin("GET", "/topics/\(id)", .ok(topic))
        }
        defer { h.cleanup() }
        let m = h.model
        if inControlRoom { #expect(await m.enterHead()) }
        #expect(await waitUntil { m.selectedTopic?.id == id && m.selectedTopic?.secret == true })
        let url = try jsonFile()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(m.notice == nil)
        switch path {
        case "고른 파일": await m.perform(.attachURLs([url]))
        case "붙여 넣은 사진": await m.perform(.attach([PendingFile(name: "사진.png", mime: "image/png", data: png())]))
        default: await m.attachGenerated(note())
        }
        #expect(m.notice == "시크릿 대화에는 파일과 사진을 붙일 수 없어요.")
        #expect(m.draft.attachments.isEmpty && m.recallChat == nil)
        #expect(await m.attachBrowserPhoto(note("화면.png"), topicID: id) == TopicStartText.secretFiles)
        #expect(m.draft.attachments.isEmpty)
        #expect(h.server.sent("POST", "/topics/\(id)/attachments").isEmpty)
    }

    // AC-7.1: 금융 공간의 카드에는 토글이 없고 켜지지도 않는다.
    @Test func financeCardHasNoSecretToggle() async throws {
        let h = await TerminalHarness.make { FinanceScene.install($0) }
        defer { h.cleanup() }
        let m = h.model
        #expect(m.offersSecretTopic)
        let client = try #require(m.pluginClient)
        let desk = FinanceDesk(ledger: FinanceModel(client: client, profiles: ["nova"]), terminal: m)
        await desk.ledger.run()
        await desk.open()
        #expect(await waitUntil { m.selectedTopicID == FinanceScene.topicID })
        await openCard(m, text: "이번 달 지출 점검해 줘")
        m.setTopicStartSecret(true)
        #expect(!m.offersSecretTopic && m.topicStart?.secret == false)
        let window = RowInteraction.show(TopicStartCardView(model: m).frame(width: 412), size: CGSize(width: 460, height: 320))
        defer { RowInteraction.close(window) }
        #expect(await waitUntil { !RowInteraction.find(window, identifier: "topicstart.send").isEmpty })
        #expect(RowInteraction.find(window, identifier: Self.toggle).isEmpty)
    }

    // 삭제 확인이 시크릿 대화임을 알 수 있게 대상에 시크릿 여부를 싣는다.
    @Test func deletionTargetCarriesSecret() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
                [secret(Fixture.topic("topic_a", title: "시크릿 대화", no: 1)), Fixture.topic("topic_b", title: "견적 정리", no: 2)],
                counts: Fixture.counts)))
        }
        defer { h.cleanup() }
        let topics = h.model.displayedTopics
        try #require(topics.count == 2)
        #expect(h.model.deletionTarget(for: topics[0])?.secret == true)
        #expect(h.model.deletionTarget(for: topics[1])?.secret == false)
    }
}
