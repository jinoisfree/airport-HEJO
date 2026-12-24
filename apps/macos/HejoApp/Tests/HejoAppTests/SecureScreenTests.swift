import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
@Suite("전용 인증 화면 · 앱")
struct SecureScreenTests {
    @Test("같은 그림을 갱신할 때 입력 뷰와 그림을 그대로 쓰고 이전 식별자는 거절한다")
    func continuousDisplay() async throws {
        let item = try await opened()
        defer { center.stop() }
        let image = try #require(center.screenImage(item.id))
        let controller = BrowserControlWindow()
        defer { controller.dismiss() }
        let content = BrowserHelpPreview(center: center, item: item, enlarged: .constant(true))
        controller.update(title: "HEJO", isPresented: .constant(true), content: content)
        let host = try #require(controller.window?.contentView)
        func receiver(_ node: NSView) -> BrowserInputEventView? {
            if let input = node as? BrowserInputEventView { return input }
            for child in node.subviews {
                if let input = receiver(child) { return input }
            }
            return nil
        }
        host.layoutSubtreeIfNeeded()
        let original = try #require(receiver(host))
        server.plugin("GET", screen, frame("second"))
        await center.loadScreen(item)
        controller.update(title: "HEJO", isPresented: .constant(true), content: content)
        host.layoutSubtreeIfNeeded()
        #expect(receiver(host) === original)
        #expect(center.screenImage(item.id) === image)
        #expect(center.displayFrame(item)?.frameID == "second")
        #expect(!center.directInput(.click(.zero), item: item, frameID: "first"))
        #expect(server.writes.isEmpty)
    }

    @Test("확대 창에서 ⌘V는 편집 메뉴를 거쳐 한 번만 붙고, 보내지 못한 이유는 화면 크기를 바꾸지 않고 아래쪽 한 줄에 보인다",
          .oneWindow, arguments: [NSSize(width: 850, height: 590), NSSize(width: 560, height: 420)])
    func pasteInWindow(_ size: NSSize) async throws {
        NSApplication.shared.finishLaunching()
        let previousMenu = NSApp.mainMenu
        MainMenu.install(on: NSApp)
        let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.securescreen." + UUID().uuidString))
        // 앱을 활성화하지 않고도 키 창이 되는 패널을 쓴다. 편집 메뉴는 키 창에만 명령을 보낸다.
        let window = TerminalPanel(contentRect: NSRect(origin: NSPoint(x: 120, y: 120), size: size),
                                   styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.close()
            window.contentView = nil
            center.stop()
            NSApp.mainMenu = previousMenu
            board.releaseGlobally()
        }
        let item = try await opened()
        let host = NSHostingView(rootView: BrowserHelpPreview(center: center, item: item, enlarged: .constant(true)))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        func receiver(_ node: NSView) -> BrowserInputEventView? {
            (node as? BrowserInputEventView) ?? node.subviews.lazy.compactMap { receiver($0) }.first
        }
        func settle() async throws {
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
            }
        }
        func command(_ text: String) throws {
            board.clearContents()
            board.setString(text, forType: .string)
            if NSApp.keyWindow !== window { window.makeKeyAndOrderFront(nil) }
            try #require(NSApp.keyWindow === window)
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "v", charactersIgnoringModifiers: "v",
                isARepeat: false, keyCode: KeyCode.v))
            expectGeneralPasteboardUnchanged { NSApp.sendEvent(event) }
        }
        func picture() throws -> NSBitmapImageRep {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }
        try await settle()
        let view = try #require(receiver(host))
        view.pasteboard = board
        try command("누르기 전")
        #expect(server.writes.isEmpty)

        server.plugin("GET", screen, frame("second"))
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        NSApp.sendEvent(try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        try #require(await waitUntil { center.displayFrame(item)?.frameID == "second" && center.controlling.isEmpty })
        try await settle()
        #expect(receiver(host) === view)
        server.plugin("GET", screen, frame("third"))
        try command("첫 줄\r\n둘째 줄\r\n")
        try #require(await waitUntil { center.displayFrame(item)?.frameID == "third" && center.controlling.isEmpty })
        try await settle()
        #expect(server.writes.count == 2)
        #expect(server.writes.last?.json == ["frame_id": .string("second"), "text": .string("첫 줄\n둘째 줄")])

        let area = view.convert(view.bounds, to: nil)
        let before = try picture()
        try command(String(repeating: "가", count: 2001))
        try await settle()
        #expect(center.notice == SecureInputCenter.textTooLongNotice)
        #expect(server.writes.count == 2)
        #expect(view.convert(view.bounds, to: nil) == area)
        let after = try picture()
        // 달라진 픽셀 줄은 안내 한 줄 자리뿐이고 화면 그림보다 아래에 있다.
        let rows = (0..<after.pixelsHigh).filter { y in
            stride(from: 0, to: after.pixelsWide, by: 1).contains { x in before.colorAt(x: x, y: y) != after.colorAt(x: x, y: y) }
        }
        let scale = CGFloat(after.pixelsHigh) / host.bounds.height
        let first = try #require(rows.first), last = try #require(rows.last)
        #expect(CGFloat(first) >= (host.bounds.height - area.minY) * scale)
        #expect(CGFloat(last - first) < 18 * scale)
        #expect(window.contentRect(forFrameRect: window.frame).size == size)
    }

    @Test("일시적인 연결 끊김 뒤 이전 입력을 버리고 같은 요청에서 다시 조작한다")
    func reconnectPreview() async throws {
        defer { center.stop() }
        let item = try await opened()
        server.plugin("GET", screen, .failure(.networkConnectionLost))
        await center.loadScreen(item)
        #expect(center.screenDeadlines.isEmpty)
        #expect(center.displayFrame(item)?.frameID == "first")
        #expect(!center.directInput(.key("Enter"), item: item, frameID: "first"))
        await center.applyScreen(item, frameID: "first", input: .text("example"))
        #expect(server.writes.isEmpty)
        server.plugin("GET", screen, frame("next"))
        await center.loadScreen(item)
        guard case .ready(let next, _) = center.screens[item.id] else {
            Issue.record("미리보기 복구 실패")
            return
        }
        #expect(next.frameID == "next")
        #expect(server.writes.isEmpty)
    }

    private let center = SecureInputCenter()
    private let server = MockHejoServer()
    private let list = "/topics/topic/secure-inputs"
    private let card = "/secure-inputs/sin_example"
    private var screen: String { card + "/screen" }
    private let response = #"{"items":[{"id":"sin_example","mode":"screen","label":"인증","origin":"현재 탭","expires":1899996400}]}"#
    private let start = Date(timeIntervalSince1970: 1_899_996_100)

    private func frame(_ id: String, origin: String = "https://example.com") -> MockReply {
        .jsonWithHeaders(200, #"{"frame_id":"\#(id)","origin":"\#(origin)","png":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==","width":1,"height":1}"#,
                         ["Cache-Control": "no-store"])
    }

    private func opened(initial: MockReply? = nil, unlimited: Bool = false) async throws -> SecureInputRequest {
        server.plugin("GET", list, .ok(unlimited ? response.replacingOccurrences(of: "1899996400", with: "0") : response))
        server.plugin("GET", screen, initial ?? frame("first"))
        server.plugin("POST", screen, .jsonWithHeaders(200, #"{"applied":true}"#, ["Cache-Control": "no-store"]))
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        center.now = { [start] in start }
        center.pollInterval = .seconds(3600)
        center.start(client: client, topicID: "topic")
        try #require(await waitUntil { center.items.count == 1 })
        let item = try #require(center.items.first)
        await center.loadScreen(item)
        if initial == nil {
            guard case .ready = center.screens[item.id] else { throw HejoError.decoding("첫 화면 없음") }
        }
        return item
    }

    @Test("라이트에서 지난 답을 평가해도 현재 탭의 현재 화면을 유지한다")
    func lightAnswerRating() async throws {
        let topic = ControlRoomScene.topicID
        let project = ControlRoomScene.projectID
        let path = "/messages/msg_past/rating"
        let harness = await TerminalHarness.make(ready: false) { server in
            ControlRoomScene.install(server)
            let running = Fixture.topic(topic, project: project, title: "인증", no: 1,
                                        status: "BOARDING", recipient: "default")
            server.plugin("GET", "/projects/\(project)/topics", .ok(Fixture.page([running])))
            server.plugin("GET", "/topics/\(topic)", .ok(running))
            let reply = Fixture.message("msg_past", topic: topic, seq: 1, profile: "default", text: "지난 답")
            server.plugin("GET", "/topics/\(topic)/messages", .ok(Fixture.page([reply])))
            server.plugin("GET", "/topics/\(topic)/secure-inputs", .ok(response))
            server.plugin("GET", screen, frame("first"))
            server.plugin("PUT", path, .ok(#"{"rating":"good"}"#))
        }
        let model = harness.model
        defer { model.shutdown(); harness.cleanup() }
        model.secureInputs.now = { [start] in start }
        await harness.waitReady()
        model.installPresentation(settings: PetSettings(defaults: harness.settings))
        model.presentation.onSwitch = { _ in true }
        try #require(model.switchTerminalMode())
        try #require(await waitUntil {
            model.lightReady && model.messages.items.first?.id == "msg_past" && !model.secureInputs.items.isEmpty
        })
        let answer = try #require(model.messages.items.first)
        let item = try #require(model.secureInputs.items.first)
        await model.secureInputs.loadScreen(item)
        guard case .ready(let first, _) = model.secureInputs.screens[item.id] else {
            Issue.record("현재 탭 화면 누락")
            return
        }
        await AnswerRatingModel().toggle(.good, for: answer, in: model)
        #expect(await waitUntil { model.messages.items.first?.rating == .good })
        #expect(harness.server.sent("PUT", path).count == 1)
        #expect(harness.server.writes.allSatisfy { !$0.pluginPath.hasPrefix("/secure-inputs/") })
        guard case .ready(let current, _) = model.secureInputs.screens[item.id] else {
            Issue.record("평가 후 현재 탭 상태 변경")
            return
        }
        #expect(current.frameID == first.frameID)
    }

    @Test("구형 시작 응답을 받으면 주소나 입력을 보내지 않는다")
    func unsupportedStart() async throws {
        defer { center.stop() }
        let initial = MockReply.jsonWithHeaders(200, #"{"state":"start"}"#, ["Cache-Control": "no-store"])
        let item = try await opened(initial: initial)
        guard case .message(let message) = center.screens[item.id] else { Issue.record("오류 안내 누락"); return }
        #expect(message == SecureInputCenter.screenUnavailable)
        await center.finish(item)
        await center.applyScreen(item, frameID: "first", input: .text("example"))
        #expect(server.writes.isEmpty)
    }

    @Test("현재 화면과 실제 출처를 바로 받고 출처가 바뀌면 승인 전까지 입력과 완료를 잠근다")
    func navigation() async throws {
        defer { center.stop() }
        let item = try await opened()
        #expect(item.origin == "현재 탭")
        #expect(server.writes.isEmpty)
        #expect(server.sent("GET", screen).count == 1)
        guard case .ready(let frame, _) = center.screens[item.id] else { Issue.record("첫 화면 누락"); return }
        #expect(frame.origin == "https://example.com")
        let redirect = #"{"state":"confirm","origin":"https://login.example.com","confirmation_id":"confirm1"}"#
        server.plugin("GET", screen, .jsonWithHeaders(200, redirect, ["Cache-Control": "no-store"]))
        await center.applyScreen(item, frameID: "first", input: .scroll(400))
        #expect(server.writes.last?.json == ["frame_id": .string("first"), "scroll": .number(400)])
        guard case .confirm(let origin, let confirmationID) = center.screens[item.id] else {
            Issue.record("주소 변경 확인 누락"); return
        }
        #expect(origin == "https://login.example.com")
        await center.finish(item)
        await center.applyScreen(item, frameID: "first", input: .text("example"))
        await center.approveScreen(item, origin: "https://example.com", confirmationID: confirmationID)
        await center.approveScreen(item, origin: origin, confirmationID: "old")
        #expect(server.writes.count == 1)
        server.plugin("GET", screen, self.frame("second", origin: origin))
        await center.approveScreen(item, origin: origin, confirmationID: confirmationID)
        await center.approveScreen(item, origin: origin, confirmationID: confirmationID)
        #expect(server.writes.count == 2)
        #expect(server.writes.last?.json == ["confirmation_id": .string("confirm1")])
        #expect(server.sent("GET", screen).count == 3)
        guard case .ready(let next, _) = center.screens[item.id] else { Issue.record("승인 후 화면 누락"); return }
        #expect(next.origin == "https://login.example.com")
    }

    @Test("낡은 출처 승인은 재전송하지 않고 수동 조회 뒤 시트를 닫으면 확인 번호를 버린다")
    func staleApproval() async throws {
        defer { center.stop() }
        let body = #"{"state":"confirm","origin":"https://example.com","confirmation_id":"confirm1"}"#
        let item = try await opened(initial: .jsonWithHeaders(200, body, ["Cache-Control": "no-store"]))
        server.plugin("POST", screen, .error(409, code: "secure_input_stale"))
        await center.approveScreen(item, origin: "https://example.com", confirmationID: "confirm1")
        guard case .message(let text) = center.screens[item.id] else { Issue.record("새 화면 안내 누락"); return }
        #expect(text == SecureInputCenter.screenChanged)
        #expect(server.sent("GET", screen).count == 1)
        await center.loadScreen(item)
        center.dismissScreen(item)
        await center.approveScreen(item, origin: "https://example.com", confirmationID: "confirm1")
        #expect(!center.holdsPictureData)
        #expect(server.writes.count == 1)
    }

    @Test("가로·세로 여백과 우하단 경계는 무시하고 좌상단을 기준으로 변환한다")
    func coordinates() {
        let container = CGSize(width: 400, height: 400)
        let wide = SecureScreenLayout.fitted(CGSize(width: 800, height: 400), in: container)
        let tall = SecureScreenLayout.fitted(CGSize(width: 400, height: 800), in: container)
        #expect(SecureScreenLayout.normalized(CGPoint(x: 200, y: 99), in: wide) == nil)
        #expect(SecureScreenLayout.normalized(CGPoint(x: 200, y: 300), in: wide) == nil)
        #expect(SecureScreenLayout.normalized(CGPoint(x: 99, y: 200), in: tall) == nil)
        #expect(SecureScreenLayout.normalized(CGPoint(x: 300, y: 200), in: tall) == nil)
        #expect(SecureScreenLayout.normalized(CGPoint(x: 100, y: 0), in: tall) == .zero)
        #expect(SecureScreenLayout.normalized(CGPoint(x: 300, y: 150), in: wide) == CGPoint(x: 0.75, y: 0.25))
    }

    @Test("한 화면에 한 번만 보내고 성공 직후 다음 화면을 받으며 명시적 완료로 닫는다")
    func lifecycle() async throws {
        defer { center.stop() }
        let item = try await opened()
        server.plugin("GET", screen, frame("second"))
        let gate = server.gate("POST", screen)
        defer { gate.open() }
        let click = Task { await center.applyScreen(item, frameID: "first", input: .click(CGPoint(x: 0.25, y: 0))) }
        try #require(await waitUntil { !server.writes.isEmpty })
        #expect(!center.holdsPictureData)
        await center.applyScreen(item, frameID: "first", input: .text("example"))
        gate.open()
        await click.value
        await center.applyScreen(item, frameID: "first", input: .text("example"))
        #expect(server.writes.count == 1)
        #expect(server.writes.first?.json == ["frame_id": .string("first"), "x": .number(0.25), "y": .number(0)])
        server.plugin("GET", screen, frame("third"))
        await center.applyScreen(item, frameID: "second", input: .text("example"))
        #expect(server.writes.last?.json == ["frame_id": .string("second"), "text": .string("example")])
        #expect(server.sent("GET", screen).count == 3)
        #expect(center.items == [item])
        server.plugin("POST", card, .ok(#"{"state":"done"}"#))
        await center.finish(item)
        #expect(server.writes.last?.json == ["action": .string("done")])
        #expect(center.items.isEmpty && !center.holdsPictureData)
    }

    @Test("15초 경계에서 전송을 막고 새 화면을 받은 뒤 취소하면 그림을 버린다")
    func expiration() async throws {
        defer { center.stop() }
        let item = try await opened()
        center.now = { [start] in start.addingTimeInterval(15) }
        await center.applyScreen(item, frameID: "first", input: .text("example"))
        #expect(server.writes.isEmpty)
        guard case .message(let text) = center.screens[item.id] else { Issue.record("만료 표시 누락"); return }
        #expect(text == SecureInputCenter.screenExpired)
        server.plugin("GET", screen, frame("second"))
        await center.loadScreen(item)
        server.plugin("POST", card + "/cancel", .ok(#"{"state":"cancelled"}"#))
        await center.cancel(item)
        #expect(server.writes.map(\.pluginPath) == [card + "/cancel"])
        #expect(center.items.isEmpty && !center.holdsPictureData)
    }

    @Test("stale은 새 화면을 요구하고 결과 불명이나 응답 유실은 목록이 남아도 다시 보내지 않는다",
          arguments: ["secure_input_stale", "secure_input_unconfirmed", "timeout"])
    func failure(_ code: String) async throws {
        defer { center.stop() }
        let item = try await opened()
        server.plugin("POST", screen, code == "timeout" ? .failure(.timedOut) : .error(409, code: code))
        await center.applyScreen(item, frameID: "first", input: .text("example"))
        await center.refreshNow()
        #expect(server.sent("GET", screen).count == 1)
        #expect(server.writes.count == 1)
        if code == "secure_input_stale" {
            #expect(center.items == [item])
            guard case .message(let text) = center.screens[item.id] else { Issue.record("새 화면 안내 누락"); return }
            #expect(text == SecureInputCenter.screenChanged)
        } else {
            #expect(center.items.isEmpty && !center.holdsPictureData)
            #expect(center.notice == SecureInputCenter.unconfirmedNotice)
        }
    }

    @Test("같은 문서의 프레임 갱신은 입력 포커스를 유지하고 같은 출처의 새 문서는 구분한다")
    func documentIdentity() {
        let origin = "https://example.com"
        let prefix = String(repeating: "1", count: 16)
        let suffix = String(repeating: "2", count: 32)
        let first = SecureInputCenter.documentKey(origin: origin, frameID: prefix + suffix)
        #expect(first == SecureInputCenter.documentKey(origin: origin, frameID: prefix + prefix + prefix))
        #expect(first != SecureInputCenter.documentKey(origin: origin, frameID: suffix + prefix))
    }

    @Test("화면을 갱신하는 동안에도 권한 반환 버튼이 유지되고 한 번만 반환한다")
    func releaseDuringRefresh() async throws {
        defer { center.stop() }
        let item = try await opened()
        let gate = server.gate("GET", screen)
        let loop = Task { await center.followScreen(item, interval: .milliseconds(10)) }
        defer { loop.cancel(); gate.open() }
        try #require(await waitUntil { server.sent("GET", screen).count == 2 })
        #expect(center.canFinishScreen(item))
        server.plugin("POST", card, .ok(#"{"state":"done"}"#))
        let finish = Task { await center.finish(item) }
        gate.open()
        await finish.value
        await center.finish(item)
        #expect(server.sent("POST", card).count == 1)
    }

    @Test("연속 갱신 중에는 보던 화면을 유지하고 동시 조회와 이전 화면 입력을 막는다")
    func serialRefresh() async throws {
        defer { center.stop() }
        let item = try await opened()
        server.plugin("GET", screen, frame("next"))
        let gate = server.gate("GET", screen)
        let loop = Task { await center.followScreen(item, interval: .milliseconds(10)) }
        defer { loop.cancel(); gate.open() }
        try #require(await waitUntil { server.sent("GET", screen).count == 2 })
        guard case .ready(let first, _) = center.screens[item.id] else {
            Issue.record("갱신 중 화면 소실")
            return
        }
        #expect(first.frameID == "first")
        await center.loadScreen(item)
        await center.applyScreen(item, frameID: "first", input: .text("example"))
        #expect(server.sent("GET", screen).count == 2)
        #expect(server.writes.isEmpty)
        gate.open()
        try #require(await waitUntil { server.sent("GET", screen).count >= 3 })
        server.plugin("GET", screen, .failure(.networkConnectionLost))
        try #require(await waitUntil { center.screenDeadlines.isEmpty })
        loop.cancel()
        await loop.value
        #expect(center.screenDeadlines.isEmpty && center.refreshingScreens.isEmpty)
        await center.applyScreen(item, frameID: "next", input: .text("example"))
        #expect(server.writes.isEmpty)
    }

    @Test("같은 기기의 화면 전환 stale은 연결만 갱신하고 이전 입력을 막는다")
    func staleRefresh() async throws {
        defer { center.stop() }
        let item = try await opened()
        server.plugin("GET", screen, .error(409, code: "secure_input_stale"))
        center.now = { [start] in start.addingTimeInterval(5) }
        await center.loadScreen(item)
        #expect(server.sent("GET", screen).count == 3)
        #expect(center.displayFrame(item) == nil)
        #expect(!center.hasScreenImages)
        #expect(center.screenDeadlines[item.id] == start.addingTimeInterval(20))
        center.now = { [start] in start.addingTimeInterval(16) }
        await center.loadScreen(item)
        #expect(center.screenDeadlines[item.id] == start.addingTimeInterval(31))
        await center.finish(item)
        await center.applyScreen(item, frameID: "first", input: .scroll(400))
        #expect(server.writes.isEmpty)
        server.plugin("GET", screen, frame("next"))
        await center.loadScreen(item)
        guard case .ready(let next, _) = center.screens[item.id] else {
            Issue.record("재조회 화면 누락")
            return
        }
        #expect(next.frameID == "next")
    }

    private let waiting = MockReply.jsonWithHeaders(200, #"{"state":"waiting"}"#, ["Cache-Control": "no-store"])
    private let preview = MockReply.jsonWithHeaders(200, #"{"state":"preview","origin":"https://example.com","png":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==","width":1,"height":1}"#, ["Cache-Control": "no-store"])

    @Test("대기와 미리보기 중에는 자동 조회만 이어가며 다음 화면을 받을 때까지 표시를 유지한다",
          arguments: ["waiting", "preview", "stale"])
    func followReadOnly(_ kind: String) async throws {
        defer { center.stop() }
        let item = try await opened()
        let image = try #require(center.screenImage(item.id))
        let reply = kind == "preview" ? preview : kind == "waiting" ? waiting : .error(409, code: "secure_input_stale")
        server.plugin("GET", screen, reply)
        await center.loadScreen(item)
        let previous = server.sent("GET", screen).count
        server.plugin("GET", screen, frame("next"))
        let gate = server.gate("GET", screen)
        let loop = Task { await center.followScreen(item, interval: .milliseconds(10)) }
        defer { loop.cancel(); gate.open() }
        try #require(await waitUntil { server.sent("GET", screen).count > previous })
        switch center.screens[item.id] {
        case .waiting: #expect(kind == "waiting")
        case .preview(let origin):
            #expect(kind == "preview")
            #expect(origin == "https://example.com")
            #expect(center.screenImage(item.id) === image)
        case .message(let text):
            #expect(kind == "stale")
            #expect(text == SecureInputCenter.screenChanged)
        default: Issue.record("재조회 중 표시가 바뀌었습니다")
        }
        if kind != "preview" { #expect(!center.hasScreenImages) }
        #expect(center.displayFrame(item) == nil)
        #expect(!center.directInput(.key("Enter"), item: item, frameID: "first"))
        gate.open()
        try #require(await waitUntil { center.displayFrame(item)?.frameID == "next" })
        #expect(server.writes.isEmpty)
    }

    @Test("입력 없이 10분 넘게 조회해도 사용자가 명시적으로 반환할 때까지 AI를 기다리게 한다")
    func connectedWithoutInput() async throws {
        defer { center.stop() }
        let item = try await opened(unlimited: true)
        #expect(center.claimAutoOpen(item))
        for seconds in stride(from: 10, through: 610, by: 10) {
            center.now = { [start] in start.addingTimeInterval(Double(seconds)) }
            await center.refreshNow()
            await center.loadScreen(item)
        }
        #expect(server.sent("GET", screen).count == 62)
        #expect(!center.claimAutoOpen(item))
        #expect(center.displayFrame(item) != nil)
        #expect(center.items == [item])
        #expect(server.writes.isEmpty)
        server.plugin("POST", card, .ok(#"{"state":"done"}"#))
        await center.finish(item)
        await center.refreshNow()
        #expect(server.writes.count == 1)
        #expect(server.writes.first?.json == ["action": .string("done")])
        #expect(center.items.isEmpty && !center.holdsPictureData)
    }

    @Test("구버전 서버가 지정한 양수 기한은 화면 준비 중에도 지킨다")
    func waitingUntilExpiry() async throws {
        defer { center.stop() }
        let item = try await opened(initial: waiting)
        for seconds in stride(from: 10, through: 290, by: 10) {
            center.now = { [start] in start.addingTimeInterval(Double(seconds)) }
            await center.loadScreen(item)
        }
        server.plugin("GET", screen, preview)
        await center.loadScreen(item)
        #expect(center.screenDeadlines[item.id] == item.expiresAt)
        #expect(center.screenImage(item.id) != nil)
        await center.finish(item)
        #expect(server.writes.isEmpty)
        center.now = { item.expiresAt }
        #expect(center.expireScreen(item))
        #expect(center.items.isEmpty && !center.holdsPictureData)
        #expect(center.notice == SecureInputCenter.expiredNotice)
    }

    @Test("직접 입력이 거절되면 대기 입력도 버리고 새 화면을 받는 동안만 표시한다",
          arguments: ["ready", "dismiss", "stale", "confirm", "forbidden", "expired", "timeout"])
    func recoverDirectInput(_ outcome: String) async throws {
        defer { center.stop() }
        let item = try await opened()
        let stale = MockReply.error(409, code: "secure_input_stale")
        server.plugin("POST", screen, stale)
        switch outcome {
        case "stale": server.plugin("GET", screen, stale)
        case "forbidden": server.plugin("GET", screen, .error(403, code: "forbidden"))
        case "confirm":
            let body = #"{"state":"confirm","origin":"https://login.example.com","confirmation_id":"confirm1"}"#
            server.plugin("GET", screen, .jsonWithHeaders(200, body, ["Cache-Control": "no-store"]))
        default: server.plugin("GET", screen, frame("next"))
        }
        let gate = server.gate("GET", screen)
        defer { gate.open() }
        try #require(center.directInput(.text("예"), item: item, frameID: "first"))
        try #require(center.directInput(.key("Backspace"), item: item, frameID: "first"))
        try #require(await waitUntil { server.sent("GET", screen).count == 2 })
        #expect(center.displayFrame(item)?.frameID == "first")
        #expect(!center.directInput(.key("Enter"), item: item, frameID: "first"))
        await center.finish(item)
        switch outcome {
        case "dismiss": center.dismissScreen(item)
        case "expired":
            center.now = { [start] in start.addingTimeInterval(15) }
            #expect(center.expireScreen(item))
        case "timeout":
            #expect(await waitUntil(timeout: .seconds(3)) { center.displayFrame(item) == nil })
            #expect(!center.hasScreenImages)
        default: break
        }
        gate.open()
        try #require(await waitUntil { center.controlling.isEmpty })
        #expect(server.writes.count == 1)
        #expect(server.sent("GET", screen).count == 2)
        if outcome == "ready" || outcome == "timeout" {
            #expect(center.displayFrame(item)?.frameID == "next")
        } else {
            #expect(center.displayFrame(item) == nil)
            #expect(!center.hasScreenImages)
        }
    }

    @Test("미리보기 차단은 카드가 생길 때와 닫힐 때 한 번씩만 바뀐다")
    func activity() async throws {
        defer { center.stop() }
        var changes: [Bool] = []
        center.onScreenActivity = { changes.append($0) }
        _ = try await opened()
        await center.refreshNow()
        #expect(changes == [true])
        server.plugin("GET", list, .ok(#"{"items":[]}"#))
        await center.refreshNow()
        #expect(changes == [true, false])
    }

    @Test("직접 휠 입력은 최신 화면과 포인터 좌표를 함께 전송한다")
    func pointerScroll() async throws {
        defer { center.stop() }
        let item = try await opened()
        server.plugin("GET", screen, frame("next"))
        #expect(center.directInput(.wheel(-120, CGPoint(x: 0.25, y: 0.75)), item: item, frameID: "first"))
        try #require(await waitUntil { center.controlling.isEmpty })
        #expect(server.writes.count == 1)
        #expect(server.writes.first?.json == ["frame_id": .string("first"), "scroll": .number(-120),
                                             "x": .number(0.25), "y": .number(0.75)])
    }

    @Test("직접 타자는 입력마다 새 화면을 쓰고 문서 변경과 창 닫기는 대기 입력을 폐기한다",
          arguments: ["ready", "stale", "dismiss", "redirect", "blur"])
    func directTyping(_ action: String) async throws {
        defer { center.stop() }
        let item = try await opened()
        let gate = server.gate("POST", screen)
        defer { gate.open() }
        switch action {
        case "stale": server.plugin("GET", screen, .error(409, code: "secure_input_stale"))
        case "redirect":
            let body = #"{"state":"confirm","origin":"https://login.example.com","confirmation_id":"confirm1"}"#
            server.plugin("GET", screen, .jsonWithHeaders(200, body, ["Cache-Control": "no-store"]))
        default: server.plugin("GET", screen, frame("next"))
        }
        center.directInput(.text("예"), item: item, frameID: "first")
        try #require(await waitUntil { server.writes.count == 1 })
        center.directInput(.key("Backspace"), item: item, frameID: "first")
        await center.loadScreen(item)
        #expect(server.sent("GET", screen).count == 1)
        if action == "dismiss" { center.dismissScreen(item) }
        if action == "blur" { center.discardPending(item.id) }
        gate.open()
        try #require(await waitUntil { center.controlling.isEmpty })
        #expect(server.writes.count == (action == "ready" ? 2 : 1))
        if action == "ready" {
            #expect(server.writes.last?.json == ["frame_id": .string("next"), "key": .string("Backspace")])
        }
    }

    @Test("출처 확인도 15초 뒤에는 보내지 않는다")
    func expiredApproval() async throws {
        defer { center.stop() }
        let body = #"{"state":"confirm","origin":"https://example.com","confirmation_id":"confirm1"}"#
        let item = try await opened(initial: .jsonWithHeaders(200, body, ["Cache-Control": "no-store"]))
        center.now = { [start] in start.addingTimeInterval(15) }
        await center.approveScreen(item, origin: "https://example.com", confirmationID: "confirm1")
        #expect(server.writes.isEmpty)
        #expect(center.screenDeadlines.isEmpty)
    }

    @Test("시트 닫기·카드 교체·목록 오류 후 도착한 화면을 버린다", arguments: ["dismiss", "replace", "error"])
    func lateFrame(_ action: String) async throws {
        defer { center.stop() }
        let item = try await opened()
        let gate = server.gate("GET", screen)
        defer { gate.open() }
        let load = Task { await center.loadScreen(item) }
        try #require(await waitUntil { server.sent("GET", screen).count == 2 })
        if action == "dismiss" {
            center.dismissScreen(item)
        } else {
            server.plugin("GET", list, action == "error" ? .failure(.timedOut)
                          : .ok(response.replacingOccurrences(of: "인증", with: "새 요청")))
            await center.refreshNow()
        }
        gate.open()
        await load.value
        #expect(!center.holdsPictureData)
        #expect(server.writes.isEmpty)
    }
}
