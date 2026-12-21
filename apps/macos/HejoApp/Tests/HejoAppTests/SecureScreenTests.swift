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
    private let response = #"{"items":[{"id":"sin_example","mode":"screen","label":"인증","origin":"https://example.com","expires":1899996400}]}"#
    private let start = Date(timeIntervalSince1970: 1_899_996_100)

    private func frame(_ id: String) -> MockReply {
        .jsonWithHeaders(200, #"{"frame_id":"\#(id)","png":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==","width":1,"height":1}"#,
                         ["Cache-Control": "no-store"])
    }

    private func opened() async throws -> SecureInputRequest {
        server.plugin("GET", list, .ok(response))
        server.plugin("GET", screen, frame("first"))
        server.plugin("POST", screen, .jsonWithHeaders(200, #"{"applied":true}"#, ["Cache-Control": "no-store"]))
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        center.now = { [start] in start }
        center.pollInterval = .seconds(3600)
        center.start(client: client, topicID: "topic")
        try #require(await waitUntil { center.items.count == 1 })
        let item = try #require(center.items.first)
        await center.loadScreen(item)
        guard case .ready = center.screens[item.id] else { throw HejoError.decoding("첫 화면 없음") }
        return item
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
