import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
@Suite("전용 인증 화면 · 앱")
struct SecureScreenTests {
    private let center = SecureInputCenter()
    private let server = MockHejoServer()
    private let list = "/topics/topic/secure-inputs"
    private let card = "/secure-inputs/sin_example"
    private var screen: String { card + "/screen" }
    private let response = #"{"items":[{"id":"sin_example","mode":"screen","label":"인증","origin":"격리 창","expires":1899996400}]}"#
    private let start = Date(timeIntervalSince1970: 1_899_996_100)

    private func frame(_ id: String, origin: String = "https://example.com") -> MockReply {
        .jsonWithHeaders(200, #"{"frame_id":"\#(id)","origin":"\#(origin)","png":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==","width":1,"height":1}"#,
                         ["Cache-Control": "no-store"])
    }

    private func opened(initial: MockReply? = nil) async throws -> SecureInputRequest {
        server.plugin("GET", list, .ok(response))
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

    @Test("라이트에서 지난 답을 평가해도 격리 창은 시작 대기를 유지한다")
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
            server.plugin("GET", screen, .jsonWithHeaders(200, #"{"state":"start"}"#, ["Cache-Control": "no-store"]))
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
        guard case .start(let token) = model.secureInputs.screens[item.id] else {
            Issue.record("격리 창 시작 대기 누락")
            return
        }
        await AnswerRatingModel().toggle(.good, for: answer, in: model)
        #expect(await waitUntil { model.messages.items.first?.rating == .good })
        #expect(harness.server.sent("PUT", path).count == 1)
        #expect(harness.server.writes.allSatisfy { !$0.pluginPath.hasPrefix("/secure-inputs/") })
        guard case .start(let current) = model.secureInputs.screens[item.id] else {
            Issue.record("평가 후 격리 창 상태 변경")
            return
        }
        #expect(current == token)
    }

    @Test("주소는 공개 HTTPS 도메인만 허용하고 루트 슬래시만 제거한다")
    func address() {
        for value in ["example.com", "HTTPS://EXAMPLE.COM/", " example.com/ "] {
            #expect(SecureScreenStart.origin(for: value) == "https://example.com")
        }
        for value in ["", "localhost", "127.0.0.1", "http://example.com", "example.com:443",
                      "user@example.com", "example.com//", "example.com/path", "example.com?q", "example.com#x"] {
            #expect(SecureScreenStart.origin(for: value) == nil)
        }
    }

    @Test("시작과 출처 변경은 표시한 주소를 직접 확인해야 진행하며 입력과 완료는 잠근다")
    func navigation() async throws {
        defer { center.stop() }
        let initial = MockReply.jsonWithHeaders(200, #"{"state":"start"}"#, ["Cache-Control": "no-store"])
        let item = try await opened(initial: initial)
        guard case .start(let token) = center.screens[item.id] else { Issue.record("시작 누락"); return }
        await center.finish(item)
        await center.startScreen(item, token: token, origin: "https://localhost")
        await center.applyScreen(item, frameID: "first", input: .text("example"))
        #expect(server.writes.isEmpty)
        server.plugin("GET", screen, frame("first"))
        await center.startScreen(item, token: token, origin: "https://example.com")
        #expect(server.writes.first?.json == ["start": .string("https://example.com")])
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
        #expect(server.writes.count == 2)
        server.plugin("GET", screen, self.frame("second", origin: origin))
        await center.approveScreen(item, origin: origin, confirmationID: confirmationID)
        await center.approveScreen(item, origin: origin, confirmationID: confirmationID)
        #expect(server.writes.count == 3)
        #expect(server.writes.last?.json == ["confirmation_id": .string("confirm1")])
        #expect(server.sent("GET", screen).count == 4)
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
