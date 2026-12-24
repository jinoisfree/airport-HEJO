// 통합 인증(83~86차) 앱 쪽 판정: SecureInputCenter의 전송 확정·안내·폐기 규칙과 TerminalModel 소유 폴링.
// 기대값의 원본은 docs/changes/77a3c5cc-eae7-4ca5-a2af-a2138e983236/spec.md(AC-UA-12·13·14·21·23)와
// docs/api-contract.md 6절 **보안 입력 카드**다. 실제 키체인·네트워크를 쓰지 않는다(대본 클라이언트·모의 서버).
import AppKit
import Foundation
import HejoCore
import Observation
import Testing

@testable import HejoApp

/// 도움 화면 연속 전송(계약 6절 **화면 연속 전송**, 이진 레코드)을 흉내 낸다. 그 밖의 요청은 모의 서버가 받는다.
@MainActor
private final class HelpStreamServer: HTTPTransport {
    let server = MockHejoServer()
    private let stream = AsyncThrowingStream<Data, Error>.makeStream()
    private(set) var opened = 0
    private static let mediaType = "application/vnd.hejo.screen-frames"
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
    /// 움직이는 동안의 표시 전용 그림(1×1 JPEG).
    private static let jpeg: Data = {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        return bitmap.representation(using: .jpeg, properties: [:])!
    }()

    func disconnect() {
        stream.continuation.finish(throwing: URLError(.networkConnectionLost))
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        try await server.send(request)
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        #expect(request.value(forHTTPHeaderField: "Accept") == Self.mediaType)
        opened += 1
        return HTTPStream(status: 200, headers: ["Content-Type": Self.mediaType, "Cache-Control": "no-store"],
                          chunks: stream.stream)
    }

    /// 레코드 = u32 빅엔디언 헤더 길이 + JSON 헤더 + u32 빅엔디언 본문 길이 + 본문.
    private func record(_ header: String, _ body: Data) {
        var data = Data()
        func length(_ count: Int) { withUnsafeBytes(of: UInt32(count).bigEndian) { data.append(contentsOf: $0) } }
        let head = Data(header.utf8)
        length(head.count)
        data.append(head)
        length(body.count)
        data.append(body)
        stream.continuation.yield(data)
    }

    private func scroll(_ sequence: Int?, _ proof: String) -> String {
        sequence.map { #","scroll_id":"\#(proof)","scroll_seq":\#($0)"# } ?? ""
    }

    /// 입력 가능한 화면(`verified`, PNG).
    func emit(_ id: String, sequence: Int? = nil, proof: String = String(repeating: "a", count: 32)) {
        record(#"{"kind":"verified","frame_id":"\#(id)","origin":"https://example.com","width":1,"height":1,"image":"png"\#(scroll(sequence, proof))}"#,
               Self.png)
    }

    /// 움직이는 동안의 표시 전용 그림(`display`, JPEG).
    func emitMoving(sequence: Int? = nil, proof: String = String(repeating: "a", count: 32)) {
        record(#"{"kind":"display","origin":"https://example.com","width":1,"height":1,"image":"jpeg"\#(scroll(sequence, proof))}"#,
               Self.jpeg)
    }
}

/// 관측 변경 횟수(변경 알림은 아무 스레드에서 올 수 있다).
private final class HelpChangeCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}

/// 응답을 사람이 열 때까지 붙잡는 문.
@MainActor
final class SecureInputGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}

/// 대본대로 답하는 보안 입력 클라이언트. 나간 호출을 순서대로 기록한다(값·키 ID는 기록하지 않는다).
@MainActor
final class ScriptedSecureInputs: SecureInputService {
    private(set) var calls: [String] = []
    var list: @MainActor () async throws -> [SecureInputRequest] = { [] }
    var submitValue: @MainActor (_ id: String) async throws -> Void = { _ in }
    var submitKeys: @MainActor (_ id: String, _ keys: [SecureInputPictureKey]) async throws -> Void = { _, _ in }
    var finish: @MainActor (_ id: String) async throws -> Void = { _ in }
    var cancel: @MainActor (_ id: String) async throws -> Void = { _ in }
    var picture: @MainActor (_ id: String) async throws -> SecureInputPicture = { _ in throw HejoError.decoding("없음") }

    func count(_ prefix: String) -> Int { calls.filter { $0.hasPrefix(prefix) }.count }

    func secureInputs(topicID: String) async throws -> [SecureInputRequest] {
        calls.append("list:\(topicID)")
        return try await list()
    }

    func secureInputPicture(id: String) async throws -> SecureInputPicture {
        calls.append("picture:\(id)")
        return try await picture(id)
    }

    func submitSecureInput(id: String, mode: SecureInputMode, value: String) async throws {
        calls.append("submit:\(id)")
        try await submitValue(id)
    }

    func submitSecureInput(id: String, keys: [SecureInputPictureKey]) async throws {
        calls.append("keys:\(id)")
        try await submitKeys(id, keys)
    }

    func finishSecureInput(id: String) async throws {
        calls.append("finish:\(id)")
        try await finish(id)
    }

    func cancelSecureInput(id: String) async throws {
        calls.append("cancel:\(id)")
        try await cancel(id)
    }
}

@MainActor
@Suite("보안 입력 상태(83~86차, SecureInputCenter)", .serialized)
struct SecureInputCenterTests {
    @Test("도움 화면 휠은 연속으로 보내고 클릭·키·권한 반환은 처리 순번이 반영된 새 그림에서만 보낸다",
          arguments: ["typing", "finishDuringSend", "finishAfterSend"])
    func continuousWheel(_ action: String) async throws {
        let center = SecureInputCenter()
        let transport = HelpStreamServer()
        let server = transport.server
        let card = "/secure-inputs/sin_example"
        let screen = card + "/screen"
        server.plugin("POST", card, .ok(#"{"state":"done"}"#))
        server.plugin("GET", "/topics/topic/secure-inputs",
                      .ok(#"{"items":[{"id":"sin_example","mode":"screen","label":"인증","origin":"현재 탭","expires":0}]}"#))
        server.plugin("POST", screen, .jsonWithHeaders(200, #"{"applied":true}"#, ["Cache-Control": "no-store"]))
        let gate = server.gate("POST", screen)
        defer { gate.open(); center.stop() }
        center.start(client: PluginClient(baseURL: URL(string: "https://example.com")!,
                                          credential: .sessionCookie("sample"), transport: transport), topicID: "topic")
        try #require(await waitUntil { center.items.count == 1 })
        let item = try #require(center.items.first)
        let loop = Task { await center.followScreen(item) }
        defer { loop.cancel() }
        transport.emit("first", sequence: 0)
        try #require(await waitUntil { center.displayFrame(item)?.frameID == "first" })
        let point = CGPoint(x: 0.5, y: 0.25)
        try #require(center.directInput(.wheel(60, point), item: item, frameID: "first"))
        try #require(await waitUntil { server.writes.count == 1 })
        #expect(center.sending.isEmpty && center.canFinishScreen(item))
        #expect(center.displayFrame(item)?.frameID == "first")
        try #require(center.directInput(.wheel(-30, point), item: item, frameID: "first"))
        if action == "finishDuringSend" { await center.finish(item) }
        #expect(server.writes.count == 1)
        gate.open()
        try #require(await waitUntil { server.writes.count == 2 && center.controlling.isEmpty })
        #expect(server.writes.last?.json == ["scroll_id": .string(String(repeating: "a", count: 32)),
            "scroll_seq": .number(2), "scroll": .number(-30), "x": .number(0.5), "y": .number(0.25)])
        if action == "finishAfterSend" {
            #expect(center.canFinishScreen(item))
            await center.finish(item)
        }
        transport.emit("second", sequence: 1)
        try #require(await waitUntil { center.displayFrame(item)?.frameID == "second" })
        if action != "typing" {
            #expect(center.finishing.contains(item.id))
            await center.finish(item)
            #expect(server.writes.count == 2)
            transport.emit("third", sequence: 2)
            transport.emit("third", sequence: 2)
            try #require(await waitUntil { center.items.isEmpty })
            #expect(server.writes.map(\.pluginPath) == [screen, screen, card])
            #expect(server.writes.last?.json == ["action": .string("done")])
            return
        }
        #expect(!center.directInput(.click(point), item: item, frameID: "second"))
        try #require(center.directInput(.key("Tab"), item: item, frameID: "second"))
        try #require(await waitUntil { center.controlling.isEmpty })
        #expect(server.writes.count == 2)
        transport.emit("third", sequence: 2)
        try #require(await waitUntil { server.writes.count == 3 })
        #expect(server.writes.last?.json == ["frame_id": .string("third"), "key": .string("Tab")])
        try #require(center.directInput(.wheel(-10, point), item: item, frameID: "third"))
        try #require(center.directInput(.text("a"), item: item, frameID: "third"))
        transport.emit("fourth", sequence: 0, proof: String(repeating: "b", count: 32))
        try #require(await waitUntil { server.writes.count == 4 })
        #expect(server.writes.last?.json == ["frame_id": .string("fourth"), "text": .string("a")])
        #expect(transport.opened == 1)
    }

    @Test("움직이는 동안의 표시 전용 그림은 상태·배지·버튼을 다시 쓰지 않고, 휠은 이어 보내며 클릭·키는 다음 입력 가능 화면에서만 보낸다")
    func movingFramesKeepReadyState() async throws {
        let center = SecureInputCenter()
        let transport = HelpStreamServer()
        let server = transport.server
        let card = "/secure-inputs/sin_example"
        let screen = card + "/screen"
        server.plugin("GET", "/topics/topic/secure-inputs",
                      .ok(#"{"items":[{"id":"sin_example","mode":"screen","label":"인증","origin":"현재 탭","expires":0}]}"#))
        server.plugin("POST", screen, .jsonWithHeaders(200, #"{"applied":true}"#, ["Cache-Control": "no-store"]))
        defer { center.stop() }
        center.now = { Self.now }
        center.start(client: PluginClient(baseURL: URL(string: "https://example.com")!,
                                          credential: .sessionCookie("sample"), transport: transport), topicID: "topic")
        try #require(await waitUntil { center.items.count == 1 })
        let item = try #require(center.items.first)
        let loop = Task { await center.followScreen(item) }
        defer { loop.cancel() }
        transport.emit("first", sequence: 0)
        try #require(await waitUntil { center.displayFrame(item)?.frameID == "first" && center.screenSizes[item.id] != nil })
        let picture = try #require(center.screenImage(item.id))
        let point = CGPoint(x: 0.5, y: 0.25)
        try #require(center.directInput(.wheel(60, point), item: item, frameID: "first"))
        try #require(await waitUntil { server.writes.count == 1 && center.controlling.isEmpty })
        let changes = HelpChangeCount()
        withObservationTracking {
            _ = (center.screens[item.id], center.screenSizes[item.id], center.screenDeadlines[item.id], center.sending,
                 center.finishing, center.controlling, center.refreshingScreens, center.notice, center.items)
        } onChange: { changes.add() }
        for _ in 0..<30 { transport.emitMoving(sequence: 1) }
        try #require(await waitUntil { center.screenImage(item.id).map { $0 !== picture } == true })
        try await Task.sleep(for: .milliseconds(100))
        #expect(changes.count == 0)
        guard case .ready(let current, _) = center.screens[item.id] else { Issue.record("입력 가능 상태가 바뀜"); return }
        #expect(current.frameID == "first" && center.canFinishScreen(item))
        // 표시 전용 그림 중에도 휠은 이어 보낸다. 클릭은 받지 않고 키는 다음 입력 가능한 화면을 기다린다.
        try #require(center.directInput(.wheel(-30, point), item: item, frameID: "first"))
        try #require(await waitUntil { server.writes.count == 2 && center.controlling.isEmpty })
        #expect(server.writes.last?.json == ["scroll_id": .string(String(repeating: "a", count: 32)),
            "scroll_seq": .number(2), "scroll": .number(-30), "x": .number(0.5), "y": .number(0.25)])
        #expect(!center.directInput(.click(point), item: item, frameID: "first"))
        try #require(center.directInput(.key("Tab"), item: item, frameID: "first"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.writes.count == 2)
        transport.emit("second", sequence: 2)
        try #require(await waitUntil { server.writes.count == 3 })
        #expect(server.writes.last?.json == ["frame_id": .string("second"), "key": .string("Tab")])
        #expect(transport.opened == 1)
        #expect(server.sent("GET", screen).isEmpty)
    }

    private static let now = Date(timeIntervalSince1970: 1_899_996_100)

    @Test("연속 화면에서 일회 권한마다 입력 하나를 보내고 마지막 입력 뒤 한 번만 반환한다",
          arguments: ["finish", "navigate", "dismiss", "disconnect"])
    func streamQueue(_ action: String) async throws {
        let center = SecureInputCenter()
        let transport = HelpStreamServer()
        let server = transport.server
        let card = "/secure-inputs/sin_example"
        let screen = card + "/screen"
        server.plugin("GET", "/topics/topic/secure-inputs",
                      .ok(#"{"items":[{"id":"sin_example","mode":"screen","label":"인증","origin":"현재 탭","expires":0}]}"#))
        server.plugin("POST", screen, .jsonWithHeaders(200, #"{"applied":true}"#, ["Cache-Control": "no-store"]))
        server.plugin("POST", card, .ok(#"{"state":"done"}"#))
        let gate = server.gate("POST", screen)
        defer { gate.open(); center.stop() }
        center.start(client: PluginClient(baseURL: URL(string: "https://example.com")!,
                                          credential: .sessionCookie("sample"), transport: transport), topicID: "topic")
        try #require(await waitUntil { center.items.count == 1 })
        let item = try #require(center.items.first)
        let loop = Task { await center.followScreen(item) }
        defer { loop.cancel() }
        let first = String(repeating: "a", count: 48)
        let second = String(repeating: action == "navigate" ? "b" : "a", count: 16) + String(repeating: "c", count: 32)
        transport.emit(first)
        try #require(await waitUntil { center.displayFrame(item)?.frameID == first })
        await center.loadScreen(item)
        try #require(center.directInput(.text("예"), item: item, frameID: first))
        try #require(await waitUntil { server.writes.count == 1 })
        try #require(center.directInput(.key("Backspace"), item: item, frameID: first))
        #expect(center.canFinishScreen(item))
        await center.finish(item)
        await center.finish(item)
        center.discardPending(item.id)
        #expect(!center.directInput(.key("Enter"), item: item, frameID: first))
        if action == "dismiss" { center.dismissScreen(item) }
        transport.emit(first)
        gate.open()
        try #require(await waitUntil { center.controlling.isEmpty })
        #expect(server.writes.count == 1)
        if action == "disconnect" {
            transport.disconnect()
            try #require(await waitUntil { center.screenDeadlines.isEmpty })
            loop.cancel()
            await loop.value
            #expect(!center.canFinishScreen(item))
            #expect(!center.directInput(.key("Enter"), item: item, frameID: first))
        } else { transport.emit(second) }
        if action == "finish" {
            try #require(await waitUntil { center.items.isEmpty })
            #expect(server.writes.map(\.pluginPath) == [screen, screen, card])
            #expect(server.writes.dropFirst().first?.json == ["frame_id": .string(second), "key": .string("Backspace")])
            #expect(server.writes.last?.json == ["action": .string("done")])
        } else {
            if action == "navigate" {
                try #require(await waitUntil { center.displayFrame(item)?.frameID == second })
            } else if action == "dismiss" { #expect(center.displayFrame(item) == nil) }
            #expect(server.writes.count == 1)
        }
        #expect(center.finishing.isEmpty)
        #expect(transport.opened == 1)
        #expect(server.sent("GET", screen).isEmpty)
    }

    @Test("화면에 보낼 수 없는 글의 이유는 길이와 문자로 나뉜다")
    func screenTextNotice() {
        let longest = String(repeating: "가", count: 2000)
        #expect(SecureInputCenter.screenTextNotice(longest) == nil)
        #expect(SecureInputCenter.screenTextNotice("가\n\t나") == nil)
        #expect(SecureInputCenter.screenTextNotice(longest + "가") == "한 번에 2,000자까지 붙여넣을 수 있습니다.")
        #expect(SecureInputCenter.screenTextNotice("가\u{0}나") == "붙여넣을 수 없는 문자가 있습니다.")
    }

    @Test("붙여넣은 글은 기다리던 타자와 순서대로 모두 보내고, 보낼 수 없는 글은 하나도 보내지 않고 이유를 남긴다")
    func pasteInQueue() async throws {
        let center = SecureInputCenter()
        let transport = HelpStreamServer()
        let server = transport.server
        let screen = "/secure-inputs/sin_example/screen"
        server.plugin("GET", "/topics/topic/secure-inputs",
                      .ok(#"{"items":[{"id":"sin_example","mode":"screen","label":"인증","origin":"현재 탭","expires":0}]}"#))
        server.plugin("POST", screen, .jsonWithHeaders(200, #"{"applied":true}"#, ["Cache-Control": "no-store"]))
        let gate = server.gate("POST", screen)
        defer { gate.open(); center.stop() }
        center.start(client: PluginClient(baseURL: URL(string: "https://example.com")!,
                                          credential: .sessionCookie("sample"), transport: transport), topicID: "topic")
        try #require(await waitUntil { center.items.count == 1 })
        let item = try #require(center.items.first)
        let loop = Task { await center.followScreen(item) }
        defer { loop.cancel() }
        transport.emit("frame0")
        try #require(await waitUntil { center.displayFrame(item)?.frameID == "frame0" })
        func input(_ text: String) -> Bool { center.directInput(.text(text), item: item, frameID: "frame0") }
        let longest = String(repeating: "나", count: 2000)
        #expect(input("앞"))
        try #require(await waitUntil { server.writes.count == 1 })
        // 앞의 전송이 끝나기 전에 타자·붙여넣기·타자가 이어진다. 합쳐서 2000자를 넘으면 나누어 보낸다.
        #expect(input("가"))
        #expect(input(longest))
        #expect(input("다"))
        #expect(input("\n라"))
        #expect(center.notice == nil)
        #expect(!input(longest + "나"))
        #expect(center.notice == SecureInputCenter.textTooLongNotice)
        #expect(!input("가\u{1B}"))
        #expect(center.notice == SecureInputCenter.textNotAllowedNotice)
        gate.open()
        for count in 2...4 {
            try #require(await waitUntil { center.controlling.isEmpty })
            transport.emit("frame\(count)")
            try #require(await waitUntil { server.writes.count == count })
        }
        try #require(await waitUntil { center.controlling.isEmpty })
        transport.emit("frame5")
        try #require(await waitUntil { center.displayFrame(item)?.frameID == "frame5" })
        #expect(server.writes.map { $0.json?["text"] } == ["앞", "가", longest, "다\n라"].map { .string($0) })
        // 기다리던 입력이 모두 나가도 안내는 남고, 다음 입력을 받으면 사라진다.
        #expect(center.notice == SecureInputCenter.textNotAllowedNotice)
        try #require(center.directInput(.key("Tab"), item: item, frameID: "frame5"))
        #expect(center.notice == nil)
    }

    @Test("보안 카드의 글자 값은 64자까지만 보낸다")
    func cardTextLimit() async {
        let request = item()
        let (center, client) = await loaded([request])
        await center.submit(request, value: String(repeating: "1", count: 65))
        #expect(center.notice == SecureInputCenter.invalidValueNotice)
        #expect(client.count("submit") == 0)
        await center.submit(request, value: String(repeating: "1", count: 64))
        #expect(client.count("submit") == 1)
    }

    private func item(_ id: String = "sin_1", mode: SecureInputMode = .text, expires: Int = 1_899_996_400,
                      image: Bool = false) -> SecureInputRequest {
        SecureInputRequest(id: id, mode: mode, label: "2단계 인증번호", origin: "https://example.com", expires: expires, image: image)
    }

    private func conflict(_ code: String) -> HejoError { .conflict(.other, ServerMessage(code: code, message: "m")) }
    private var notFound: HejoError { .http(status: 404, ServerMessage(code: "secure_input_not_found", message: "m")) }

    /// 폴링 없이(간격을 길게) 첫 목록만 읽은 센터.
    private func loaded(_ items: [SecureInputRequest], _ client: ScriptedSecureInputs = ScriptedSecureInputs(),
                        topic: String = "topic_twr") async -> (SecureInputCenter, ScriptedSecureInputs) {
        let center = SecureInputCenter()
        center.now = { Self.now }
        center.pollInterval = .seconds(3600)
        client.list = { items }
        center.start(client: client, topicID: topic)
        let ready = await waitUntil { center.items == items && client.count("list") >= 1 }
        if !ready { Issue.record("첫 목록을 읽지 못했다") }
        return (center, client)
    }

    private static func png() -> Data {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]
        bytes += Array("IHDR".utf8) + [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 0, 0, 0, 0]
        return Data(bytes)
    }

    private static func keys() -> [SecureInputPictureKey] {
        let positions = [(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2), (2, 0), (2, 1), (2, 2), (3, 1)]
        return positions.enumerated().map { index, position in
            SecureInputPictureKey(id: String(format: "%032x", index + 1), row: position.0, column: position.1, png: png())!
        }
    }

    // MARK: AC-UA-12 응답 뒤에만 닫기, 결과별 안내

    @Test("성공: 응답 전에는 카드가 남아 '보내는 중'이고, 응답 뒤 닫히며 입력 확인 안내")
    func closesOnlyAfterResponse() async {
        let request = item()
        let (center, client) = await loaded([request])
        let gate = SecureInputGate()
        client.submitValue = { _ in await gate.wait() }
        let task = Task { await center.submit(request, value: "000000") }
        #expect(await waitUntil { client.count("submit") == 1 })
        #expect(center.items == [request], "응답 전에 카드를 닫지 않는다")
        #expect(center.sending == ["sin_1"])
        // 서버가 선점해 목록에서 빠져도 응답 전에는 카드를 둔다.
        client.list = { [] }
        await center.refreshNow()
        #expect(center.items == [request])
        gate.open()
        await task.value
        #expect(center.items.isEmpty && center.sending.isEmpty)
        #expect(center.notice == SecureInputCenter.enteredNotice)
        #expect(!(center.notice ?? "").contains("000000"))
    }

    @Test("결과별 안내: 미입력 확정만 '전달되지 않았습니다', 404·결과 불명은 재시도 안내 없음")
    func noticesPerResult() async {
        let cases: [(Error, String)] = [
            (conflict("secure_input_stale"), SecureInputCenter.staleNotice),
            (conflict("secure_input_rejected"), SecureInputCenter.rejectedNotice),
            (conflict("keypad_not_found"), SecureInputCenter.keypadNotFoundNotice),
            (notFound, SecureInputCenter.alreadyClosedNotice),
            (conflict("secure_input_unconfirmed"), SecureInputCenter.unconfirmedNotice)
        ]
        for (error, expected) in cases {
            let request = item(mode: .keypad)
            let (center, client) = await loaded([request])
            client.submitValue = { _ in throw error }
            await center.submit(request, value: "000000")
            #expect(center.notice == expected, "\(error)")
            #expect(center.items.isEmpty, "응답을 받았으므로 카드를 닫는다: \(error)")
            #expect(client.count("submit") == 1 && client.count("list") == 1, "자동 재전송·목록 재확인 없음: \(error)")
            let definite = [SecureInputCenter.staleNotice,
                            SecureInputCenter.rejectedNotice, SecureInputCenter.keypadNotFoundNotice].contains(expected)
            #expect(expected.hasPrefix("전달되지 않았습니다") == definite)
            if !definite { #expect(!expected.contains("다시 보낼")) }
            // 늦은 목록이 닫은 카드를 되살리지 않는다.
            await center.refreshNow()
            #expect(center.items.isEmpty)
        }
    }

    @Test("400(선점 전 거부)은 '전달되지 않았습니다'이고 카드를 닫지 않아 고쳐 다시 보내거나 취소할 수 있다")
    func badRequestKeepsCard() async {
        let errors: [Error] = [
            HejoError.invalidRequest(ServerMessage(code: "invalid_request")),
            HejoError.http(status: 400, ServerMessage())
        ]
        for error in errors {
            let request = item(mode: .keypad)
            let (center, client) = await loaded([request])
            client.submitValue = { _ in throw error }
            await center.submit(request, value: "000000")
            #expect(center.notice == SecureInputCenter.notDeliveredNotice, "\(error)")
            #expect(center.notice?.hasPrefix("전달되지 않았습니다") == true)
            #expect(center.items == [request] && center.sending.isEmpty, "카드를 닫지 않는다: \(error)")
            #expect(client.count("submit") == 1 && client.count("list") == 1, "자동 재전송·목록 재확인 없음: \(error)")
            // 닫힘으로 기억하지 않으므로 다음 목록에도 남는다.
            await center.refreshNow()
            #expect(center.items == [request])
            // 사용자가 고쳐 다시 보낼 수 있다(누름 1번 = 요청 1건).
            client.submitValue = { _ in }
            await center.submit(request, value: "000000")
            #expect(client.count("submit") == 2 && center.items.isEmpty)
            #expect(center.notice == SecureInputCenter.pressedNotice)
        }
        // 400 뒤 취소도 된다.
        let request = item()
        let (center, client) = await loaded([request])
        client.submitValue = { _ in throw HejoError.http(status: 400, ServerMessage()) }
        await center.submit(request, value: "000000")
        await center.cancel(request)
        #expect(client.count("cancel") == 1 && center.items.isEmpty && center.notice == SecureInputCenter.cancelledNotice)
    }

    @Test("숫자판·그림·대기의 성공 안내")
    func successNoticesPerMode() async {
        let keypad = item("sin_k", mode: .keypad), wait = item("sin_w", mode: .wait)
        let (center, client) = await loaded([keypad, wait])
        await center.submit(keypad, value: "000000")
        #expect(center.notice == SecureInputCenter.pressedNotice)
        await center.finish(wait)
        #expect(center.notice == SecureInputCenter.doneNotice)
        #expect(client.count("finish:sin_w") == 1 && center.items.isEmpty)
    }

    // MARK: AC-UA-13 응답 유실 뒤 목록 재확인

    @Test("응답 유실 뒤 목록에 남아 있으면 카드를 두고, 사용자가 직접 다시 보낼 수 있다(자동 재전송 0회)")
    func transportFailureKeepsListedCard() async {
        let request = item()
        let (center, client) = await loaded([request])
        client.submitValue = { _ in throw HejoError.connectionFailed(.timeout) }
        await center.submit(request, value: "000000")
        #expect(center.items == [request])
        #expect(center.notice == SecureInputCenter.stillOpenNotice)
        #expect(client.count("submit") == 1, "자동 재전송 없음")
        #expect(client.count("list") == 2, "실패 뒤 목록을 새로 읽었다")
        client.submitValue = { _ in }
        await center.submit(request, value: "000000")
        #expect(client.count("submit") == 2 && center.items.isEmpty)
        #expect(center.notice == SecureInputCenter.enteredNotice)
    }

    @Test("응답 유실 뒤 목록에 없거나 목록을 못 읽으면 결과 불명")
    func transportFailureUnknown() async {
        for listFails in [false, true] {
            let request = item()
            let (center, client) = await loaded([request])
            client.submitValue = { _ in throw URLError(.networkConnectionLost) }
            client.list = { if listFails { throw HejoError.connectionFailed(.refused) } else { return [] } }
            await center.submit(request, value: "000000")
            #expect(center.items.isEmpty)
            #expect(center.notice == SecureInputCenter.unconfirmedNotice)
            #expect(client.count("submit") == 1)
            // 그 뒤 목록이 다시 카드를 보여도(지연된 응답) 되살리지 않는다.
            client.list = { [request] }
            await center.refreshNow()
            #expect(center.items.isEmpty)
        }
    }

    // MARK: AC-UA-21 다른 기기·늦은 요청·목록 지연

    @Test("다른 기기가 먼저 제출한 직후의 404는 '이미 닫혔습니다'이고 재시도 안내가 없다")
    func otherDeviceClaimedFirst() async {
        let request = item(mode: .keypad)
        let (center, client) = await loaded([request])
        client.submitValue = { _ in throw self.notFound }
        await center.submit(request, value: "000000")
        #expect(center.notice == SecureInputCenter.alreadyClosedNotice)
        #expect(!(center.notice ?? "").contains("다시 보낼"))
        #expect(center.items.isEmpty && client.count("submit") == 1)
        // 같은 카드를 다시 눌러도 보내지 않고 이유를 보인다.
        await center.submit(request, value: "000000")
        #expect(client.count("submit") == 1)
        #expect(center.notice == SecureInputCenter.alreadyClosedNotice)
    }

    @Test("응답 유실 + 늦게 도착한 첫 요청 + 목록 지연: 사용자 누름마다 요청 1건, 두 번째 404에 재시도 안내 없음")
    func lostResponseAndDelayedList() async {
        let request = item()
        let (center, client) = await loaded([request])
        // 첫 요청: 응답 유실. 재확인 목록은 지연돼 아직 대기 중으로 보인다.
        client.submitValue = { _ in throw HejoError.connectionFailed(.timeout) }
        client.list = { [request] }
        await center.submit(request, value: "000000")
        #expect(center.items == [request] && center.notice == SecureInputCenter.stillOpenNotice)
        // 사용자가 직접 다시 보냄: 그 사이 서버가 첫 요청을 늦게 받아 선점했으므로 404.
        client.submitValue = { _ in throw self.notFound }
        await center.submit(request, value: "000000")
        #expect(center.notice == SecureInputCenter.alreadyClosedNotice)
        #expect(center.items.isEmpty)
        // 더 늦은(지연된) 목록이 같은 카드를 다시 보여도 되살리지 않는다.
        await center.refreshNow()
        #expect(center.items.isEmpty)
        #expect(client.count("submit") == 2, "사용자 누름 2번 = 요청 2건, 자동 재전송 0")
    }

    // MARK: AC-UA-14 연타·교체·만료

    @Test("더블 클릭과 전송 중 취소는 요청을 더 내지 않고 '보내는 중'을 안내한다")
    func doubleClickSendsOnce() async {
        let request = item()
        let (center, client) = await loaded([request])
        let gate = SecureInputGate()
        client.submitValue = { _ in await gate.wait() }
        let first = Task { await center.submit(request, value: "000000") }
        #expect(await waitUntil { client.count("submit") == 1 })
        await center.submit(request, value: "000000")
        #expect(center.notice == SecureInputCenter.sendingNotice)
        await center.cancel(request)
        #expect(center.notice == SecureInputCenter.sendingNotice)
        gate.open()
        await first.value
        #expect(client.count("submit") == 1 && client.count("cancel") == 0)
        #expect(center.notice == SecureInputCenter.enteredNotice, "첫 요청의 결과가 안내된다")
    }

    @Test("화면 요청만 한 번 자동으로 열고 창을 닫거나 목록을 다시 받아도 반복하지 않는다")
    func autoOpenOnce() async {
        let request = item(mode: .screen), other = item("sin_next", mode: .screen), wait = item("sin_wait", mode: .wait)
        let (center, client) = await loaded([request, wait])
        defer { center.stop() }
        #expect(!center.claimAutoOpen(wait))
        #expect(!center.claimAutoOpen(other))
        #expect(center.claimAutoOpen(request))
        center.dismissScreen(request)
        client.list = { [] }
        await center.refreshNow()
        client.list = { [request, other] }
        await center.refreshNow()
        #expect(!center.claimAutoOpen(request))
        #expect(center.claimAutoOpen(other))
    }

    @Test("첫 조회와 직접 입력의 stale 뒤 화면만 한 번 재조회하고 휠 위치를 보존하며 완료를 직렬화한다",
          arguments: ["ready", "stale", "dismiss"])
    func screenConnection(_ outcome: String) async throws {
        let center = SecureInputCenter(), server = MockHejoServer()
        defer { center.stop() }
        let card = "/secure-inputs/sin_example", screen = card + "/screen"
        let list = #"{"items":[{"id":"sin_example","mode":"screen","label":"인증","origin":"현재 탭","expires":1899996400}]}"#
        server.plugin("GET", "/topics/topic/secure-inputs", .ok(list))
        let frame = MockReply.jsonWithHeaders(200, #"{"frame_id":"first","origin":"https://example.com","png":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==","width":1,"height":1}"#,
                                             ["Cache-Control": "no-store"])
        let stale = MockReply.error(409, code: "secure_input_stale")
        server.plugin("GET", screen) { [weak server] _ in
            if outcome == "stale" || server?.sent("GET", screen).count == 1 { return stale }
            return frame
        }
        center.now = { Self.now }
        center.pollInterval = .seconds(3600)
        center.start(client: PluginClient(baseURL: URL(string: "https://example.com")!,
                                          credential: .sessionCookie("sample"), transport: server), topicID: "topic")
        try #require(await waitUntil { !center.items.isEmpty })
        let request = try #require(center.items.first)
        let loading = Task { await center.loadScreen(request) }
        try #require(await waitUntil { !server.sent("GET", screen).isEmpty })
        if outcome == "dismiss" { center.dismissScreen(request) }
        await loading.value
        #expect(server.writes.isEmpty)
        #expect(server.sent("GET", screen).count == (outcome == "dismiss" ? 1 : 2))
        if outcome == "dismiss" {
            #expect(!center.holdsPictureData)
            return
        }
        if outcome == "stale" {
            guard case .message = center.screens[request.id] else { Issue.record("연결 실패 안내 누락"); return }
            #expect(center.screenDeadlines.isEmpty)
            #expect(!center.directInput(.key("Enter"), item: request, frameID: "first"))
            await center.finish(request)
            #expect(server.writes.isEmpty)
            return
        }
        server.plugin("POST", screen, stale)
        server.plugin("POST", card, .ok(#"{"state":"done"}"#))
        #expect(!center.directInput(.wheel(20, CGPoint(x: 1, y: 0)), item: request, frameID: "first"))
        try #require(center.directInput(.wheel(-40, CGPoint(x: 0.75, y: 0.25)), item: request, frameID: "first"))
        await center.finish(request)
        try #require(await waitUntil { center.controlling.isEmpty })
        #expect(server.writes.count == 1)
        #expect(server.writes.first?.json == ["frame_id": .string("first"), "scroll": .number(-40),
                                             "x": .number(0.75), "y": .number(0.25)])
        #expect(server.sent("GET", screen).count == 3)
        #expect(center.displayFrame(request)?.frameID == "first")
        let gate = server.gate("POST", card)
        defer { gate.open() }
        let finish = Task { await center.finish(request) }
        try #require(await waitUntil { !server.sent("POST", card).isEmpty })
        await center.finish(request)
        gate.open()
        await finish.value
        #expect(server.sent("POST", card).count == 1)
        #expect(center.items.isEmpty)
    }

    @Test("대기 카드 완료 연타도 요청 1건")
    func doubleFinishSendsOnce() async {
        let request = item(mode: .wait)
        let (center, client) = await loaded([request])
        let gate = SecureInputGate()
        client.finish = { _ in await gate.wait() }
        let first = Task { await center.finish(request) }
        #expect(await waitUntil { client.count("finish") == 1 })
        await center.finish(request)
        gate.open()
        await first.value
        #expect(client.count("finish") == 1)
    }

    @Test("교체된 카드·만료된 카드를 누르면 보내지 않고 사유를 안내한다")
    func replacedOrExpiredCard() async {
        let old = item("sin_old"), next = item("sin_new")
        let (center, client) = await loaded([old])
        client.list = { [next] }
        await center.refreshNow()
        await center.submit(old, value: "000000")
        #expect(center.notice == SecureInputCenter.replacedNotice)
        await center.finish(item("sin_old", mode: .wait))
        #expect(center.notice == SecureInputCenter.replacedNotice)
        #expect(client.count("submit") == 0 && client.count("finish") == 0)

        let expiring = item("sin_exp", expires: 1_899_996_200)
        let (late, lateClient) = await loaded([expiring])
        late.now = { Date(timeIntervalSince1970: 1_899_996_200) }
        await late.submit(expiring, value: "000000")
        #expect(late.notice == SecureInputCenter.expiredNotice)
        #expect(late.items.isEmpty && lateClient.count("submit") == 0)
    }

    @Test("만료로 카드가 사라지면 안내한다")
    func expiryIsAnnounced() async {
        let request = item(expires: 1_899_996_200)
        let (center, _) = await loaded([request])
        center.now = { Date(timeIntervalSince1970: 1_899_996_200) }
        await center.refreshNow()
        #expect(center.items.isEmpty && center.notice == SecureInputCenter.expiredNotice)
    }

    @Test("모드에 맞지 않는 동작과 틀린 값은 보내지 않고 안내한다")
    func wrongActionsAreAnnounced() async {
        let text = item("sin_t"), wait = item("sin_w", mode: .wait), picture = item("sin_p", mode: .picture)
        let (center, client) = await loaded([text, wait, picture])
        await center.finish(text)
        #expect(center.notice == SecureInputCenter.wrongActionNotice)
        await center.submit(wait, value: "000000")
        #expect(center.notice == SecureInputCenter.wrongActionNotice)
        await center.submit(text, keys: [])
        #expect(center.notice == SecureInputCenter.wrongActionNotice)
        await center.submit(text, value: "000\n000")
        #expect(center.notice == SecureInputCenter.invalidValueNotice)
        await center.submit(picture, keys: ["a"])
        #expect(center.notice == SecureInputCenter.incompleteKeysNotice)
        #expect(client.calls.filter { !$0.hasPrefix("list") }.isEmpty)
        #expect(center.items.count == 3)
    }

    @Test("늦은 목록 응답은 닫힌 카드를 되살리지 않는다(주제를 다시 열어도)")
    func lateListDoesNotResurrect() async {
        let request = item()
        let (center, client) = await loaded([request])
        let gate = SecureInputGate()
        client.list = {
            await gate.wait()
            return [request]
        }
        let late = Task { await center.refreshNow() }
        #expect(await waitUntil { client.count("list") == 2 })
        await center.submit(request, value: "000000")
        #expect(center.items.isEmpty)
        gate.open()
        await late.value
        #expect(center.items.isEmpty)
        center.stop()
        client.list = { [request] }
        center.start(client: client, topicID: "topic_twr")
        await center.refreshNow()
        #expect(center.items.isEmpty)
    }

    // MARK: 취소

    @Test("취소: 성공·404는 카드를 닫고 안내, 통신 실패는 카드를 두고 안내")
    func cancelResults() async {
        let request = item()
        var (center, client) = await loaded([request])
        await center.cancel(request)
        #expect(center.items.isEmpty && center.notice == SecureInputCenter.cancelledNotice && client.count("cancel") == 1)

        (center, client) = await loaded([request])
        client.cancel = { _ in throw self.notFound }
        await center.cancel(request)
        #expect(center.items.isEmpty && center.notice == SecureInputCenter.cancelClosedNotice)

        (center, client) = await loaded([request])
        client.cancel = { _ in throw URLError(.timedOut) }
        await center.cancel(request)
        #expect(center.items == [request] && center.notice == SecureInputCenter.cancelFailedNotice)
    }

    // MARK: 그림 숫자판·대기 그림과 AC-UA-23 폐기

    @Test("그림 숫자판: 키는 한 번만 받고, 여섯 개를 반복 포함 순서대로 보내며 보낸 뒤 그림·선택을 지운다")
    func pictureKeypadFlow() async {
        let request = item("sin_p", mode: .picture)
        let keys = Self.keys()
        let (center, client) = await loaded([request])
        client.picture = { _ in .keys(keys) }
        var sent: [String] = []
        client.submitKeys = { _, chosen in sent = chosen.map(\.id) }
        await center.loadPicture(request)
        await center.loadPicture(request)
        #expect(client.count("picture") == 1, "재조회로 배열을 바꾸지 않는다")
        #expect(center.pictureKeys(for: "sin_p") == keys)
        let order = [keys[9], keys[0], keys[0], keys[4], keys[2], keys[9]].map(\.id)
        for id in order { center.select(id, for: request) }
        center.select(keys[1].id, for: request)  // 일곱 번째는 받지 않는다
        center.select(String(repeating: "f", count: 32), for: request)  // 받지 않은 키
        #expect(center.selectionCount(for: "sin_p") == 6)
        center.deleteLast(for: request)
        #expect(center.selectionCount(for: "sin_p") == 5)
        center.select(keys[9].id, for: request)
        await center.submitSelection(request)
        #expect(sent == order)
        #expect(!center.holdsPictureData && center.pictureKeys(for: "sin_p") == nil)
        #expect(center.notice == SecureInputCenter.pressedNotice)
        #expect(!order.contains { (center.notice ?? "").contains($0) })
    }

    @Test("그림 숫자판: 여섯 개가 아니거나 이 카드의 키가 아니면 보내지 않는다")
    func pictureKeypadRejectsIncomplete() async {
        let request = item("sin_p", mode: .picture)
        let keys = Self.keys()
        let (center, client) = await loaded([request])
        client.picture = { _ in .keys(keys) }
        await center.loadPicture(request)
        await center.submit(request, keys: Array(keys.prefix(5)).map(\.id))
        #expect(center.notice == SecureInputCenter.incompleteKeysNotice)
        await center.submit(request, keys: Array(repeating: String(repeating: "f", count: 32), count: 6))
        #expect(center.notice == SecureInputCenter.incompleteKeysNotice)
        #expect(client.count("keys") == 0 && center.items == [request])
    }

    @Test("대기 그림: 부를 때마다 새로 받고(QR 갱신), 그림 없는 대기 카드는 조회하지 않는다")
    func waitImageReloads() async {
        let qr = item("sin_q", mode: .wait, image: true), plain = item("sin_w", mode: .wait)
        let (center, client) = await loaded([qr, plain])
        var version: UInt8 = 0
        client.picture = { _ in
            version += 1
            return .image(Self.png() + Data([version]))
        }
        await center.loadPicture(qr)
        #expect(center.image(for: "sin_q")?.last == 1)
        await center.loadPicture(qr)
        #expect(center.image(for: "sin_q")?.last == 2)
        await center.loadPicture(plain)
        #expect(client.count("picture:sin_w") == 0)
        // 404면 이전 그림을 버리고 카드별 실패 표시만 남긴다(카드는 서버 목록이 정한다).
        client.picture = { _ in throw self.notFound }
        await center.loadPicture(qr)
        #expect(center.image(for: "sin_q") == nil && center.pictureFailed(for: "sin_q"))
        #expect(center.notice == nil && center.items.count == 2)
        // 다시 받으면 실패 표시가 사라진다.
        client.picture = { _ in .image(Self.png()) }
        await center.loadPicture(qr)
        #expect(!center.pictureFailed(for: "sin_q") && center.image(for: "sin_q") != nil)
    }

    @Test("그림 형식이 카드 모드와 다르면 버리고 카드별 실패로 표시한다")
    func mismatchedPictureIsDropped() async {
        let request = item("sin_p", mode: .picture)
        let (center, client) = await loaded([request])
        client.picture = { _ in .image(Self.png()) }
        await center.loadPicture(request)
        #expect(!center.holdsPictureData && center.pictureFailed(for: "sin_p") && center.notice == nil)
    }

    @Test("그림 조회 실패는 결과 안내(notice)를 덮지 않는다")
    func pictureFailureKeepsResultNotice() async {
        let request = item("sin_p", mode: .picture)
        let (center, client) = await loaded([request])
        client.submitKeys = { _, _ in throw HejoError.connectionFailed(.timeout) }
        client.picture = { _ in .keys(Self.keys()) }
        await center.loadPicture(request)
        for key in Self.keys().prefix(6) { center.select(key.id, for: request) }
        await center.submitSelection(request)
        #expect(center.notice == SecureInputCenter.stillOpenNotice && center.items == [request])
        // 카드가 남아 그림을 다시 받다가 실패해도 결과 안내는 그대로다.
        client.picture = { _ in throw HejoError.connectionFailed(.timeout) }
        await center.loadPicture(request)
        #expect(center.pictureFailed(for: "sin_p"))
        #expect(center.notice == SecureInputCenter.stillOpenNotice)
        // 카드가 사라지면 실패 표시도 지운다.
        client.list = { [] }
        await center.refreshNow()
        #expect(!center.pictureFailed(for: "sin_p") && center.failedPictures.isEmpty)
    }

    @Test("조회 중에 폐기하면 늦게 온 키·그림을 저장하지 않고 읽는 중 표시도 지운다")
    func lateLoadAfterPurgeIsDiscarded() async {
        let picture = item("sin_p", mode: .picture), qr = item("sin_q", mode: .wait, image: true)
        let (center, client) = await loaded([picture, qr])
        let gate = SecureInputGate()
        client.picture = { id in
            await gate.wait()
            return id == "sin_p" ? .keys(Self.keys()) : .image(Self.png())
        }
        let keysLoad = Task { await center.loadPicture(picture) }
        let imageLoad = Task { await center.loadPicture(qr) }
        #expect(await waitUntil { client.count("picture") == 2 })
        #expect(center.loadingPictures == ["sin_p", "sin_q"])
        center.purgePictures()
        #expect(center.loadingPictures.isEmpty)
        gate.open()
        await keysLoad.value
        await imageLoad.value
        #expect(!center.holdsPictureData)
        #expect(center.pictureKeys(for: "sin_p") == nil && center.image(for: "sin_q") == nil)
        #expect(center.loadingPictures.isEmpty && center.items.count == 2)

        // 폐기 뒤 새로 시작한 조회는 정상 저장되고, 앞선(폐기된) 조회의 끝이 새 조회의 읽는 중 표시를 지우지 않는다.
        let slow = SecureInputGate(), fast = SecureInputGate()
        var calls = 0
        client.picture = { _ in
            calls += 1
            if calls == 1 { await slow.wait() } else { await fast.wait() }
            return .keys(Self.keys())
        }
        let stale = Task { await center.loadPicture(picture) }
        #expect(await waitUntil { calls == 1 })
        center.purgePictures()
        let fresh = Task { await center.loadPicture(picture) }
        #expect(await waitUntil { calls == 2 })
        slow.open()
        await stale.value
        #expect(center.loadingPictures == ["sin_p"] && center.pictureKeys(for: "sin_p") == nil)
        fast.open()
        await fresh.value
        #expect(center.pictureKeys(for: "sin_p") == Self.keys() && center.loadingPictures.isEmpty)
    }

    @Test("카드가 목록에서 빠지거나 stop하면 조회 중인 그림을 저장하지 않는다")
    func lateLoadAfterRemovalIsDiscarded() async {
        let qr = item("sin_q", mode: .wait, image: true)
        let (center, client) = await loaded([qr])
        let gate = SecureInputGate()
        client.picture = { _ in
            await gate.wait()
            return .image(Self.png())
        }
        let load = Task { await center.loadPicture(qr) }
        #expect(await waitUntil { client.count("picture") == 1 })
        client.list = { [] }
        await center.refreshNow()
        #expect(center.loadingPictures.isEmpty)
        gate.open()
        await load.value
        #expect(center.image(for: "sin_q") == nil && !center.holdsPictureData)
    }

    @Test("실패 표시는 다시 조회하는 동안 유지되고 성공해야 사라진다(깜박임 없음)")
    func failureMarkPersistsDuringReload() async {
        let qr = item("sin_q", mode: .wait, image: true)
        let (center, client) = await loaded([qr])
        client.picture = { _ in throw HejoError.connectionFailed(.timeout) }
        await center.loadPicture(qr)
        #expect(center.pictureFailed(for: "sin_q"))
        let gate = SecureInputGate()
        var succeed = false
        client.picture = { _ in
            await gate.wait()
            if succeed { return .image(Self.png()) }
            throw HejoError.connectionFailed(.timeout)
        }
        // 다시 실패하는 조회: 조회 중에도, 끝나도 실패 표시가 남는다.
        let failing = Task { await center.loadPicture(qr) }
        #expect(await waitUntil { center.loadingPictures.contains("sin_q") })
        #expect(center.pictureFailed(for: "sin_q"))
        gate.open()
        await failing.value
        #expect(center.pictureFailed(for: "sin_q"))
        // 성공하는 조회: 조회 중에는 남고, 성공하면 사라진다.
        succeed = true
        let gate2 = SecureInputGate()
        client.picture = { _ in
            await gate2.wait()
            return .image(Self.png())
        }
        let succeeding = Task { await center.loadPicture(qr) }
        #expect(await waitUntil { center.loadingPictures.contains("sin_q") })
        #expect(center.pictureFailed(for: "sin_q"))
        gate2.open()
        await succeeding.value
        #expect(!center.pictureFailed(for: "sin_q") && center.image(for: "sin_q") != nil)
    }

    @Test("purgePictures는 언제 불러도 안전하고 카드는 남으며 키는 다시 받는다")
    func purgePicturesIsSafe() async {
        let request = item("sin_p", mode: .picture)
        let (center, client) = await loaded([request])
        center.purgePictures()
        client.picture = { _ in .keys(Self.keys()) }
        await center.loadPicture(request)
        center.select(Self.keys()[0].id, for: request)
        center.purgePictures()
        center.purgePictures()
        #expect(!center.holdsPictureData && center.items == [request] && center.selectionCount(for: "sin_p") == 0)
        await center.loadPicture(request)
        #expect(client.count("picture") == 2 && center.pictureKeys(for: "sin_p") == Self.keys())
    }

    @Test("폐기: 취소·카드 소멸·만료·stop·주제 전환 때 그림·키·선택이 메모리에서 사라진다")
    func purgesPictureData() async {
        let picture = item("sin_p", mode: .picture), qr = item("sin_q", mode: .wait, image: true)
        let keys = Self.keys()

        func prepared() async -> (SecureInputCenter, ScriptedSecureInputs) {
            let (center, client) = await loaded([picture, qr])
            client.picture = { id in id == "sin_p" ? .keys(keys) : .image(Self.png()) }
            await center.loadPicture(picture)
            await center.loadPicture(qr)
            center.select(keys[0].id, for: picture)
            #expect(center.holdsPictureData && center.image(for: "sin_q") != nil && center.selectionCount(for: "sin_p") == 1)
            return (center, client)
        }

        // 취소
        var (center, client) = await prepared()
        await center.cancel(picture)
        #expect(center.pictureKeys(for: "sin_p") == nil && center.selectionCount(for: "sin_p") == 0)
        await center.cancel(qr)
        #expect(!center.holdsPictureData)

        // 카드 소멸(목록에서 빠짐)
        (center, client) = await prepared()
        client.list = { [] }
        await center.refreshNow()
        #expect(!center.holdsPictureData)

        // 만료
        (center, client) = await prepared()
        center.now = { Date(timeIntervalSince1970: 1_899_996_400) }
        await center.refreshNow()
        #expect(!center.holdsPictureData)

        // stop(연결 끊김·헤드 변경)
        (center, client) = await prepared()
        center.stop()
        #expect(!center.holdsPictureData && center.items.isEmpty && center.notice == nil && center.topicID == nil)

        // 주제 전환
        (center, client) = await prepared()
        center.start(client: client, topicID: "topic_other")
        #expect(!center.holdsPictureData && center.items.isEmpty && center.topicID == "topic_other")

        // 명시적 폐기
        (center, client) = await prepared()
        center.purgePictures()
        #expect(!center.holdsPictureData)
        _ = client
    }

    @Test("stop 뒤에 도착한 그림·제출 응답은 상태를 바꾸지 않는다")
    func lateResponsesAfterStopAreIgnored() async {
        let picture = item("sin_p", mode: .picture), text = item("sin_t")
        let (center, client) = await loaded([picture, text])
        let pictureGate = SecureInputGate(), submitGate = SecureInputGate()
        client.picture = { _ in
            await pictureGate.wait()
            return .keys(Self.keys())
        }
        client.submitValue = { _ in await submitGate.wait() }
        let loading = Task { await center.loadPicture(picture) }
        let sending = Task { await center.submit(text, value: "000000") }
        #expect(await waitUntil { client.count("picture") == 1 && client.count("submit") == 1 })
        center.stop()
        pictureGate.open()
        submitGate.open()
        await loading.value
        await sending.value
        #expect(!center.holdsPictureData && center.items.isEmpty && center.notice == nil)
    }

    @Test("그림·키는 UserDefaults에 쓰지 않는다")
    func neverWritesDefaults() async {
        let (defaults, _, cleanup) = TestDefaults.make("secure-input")
        defer { cleanup() }
        let before = defaults.dictionaryRepresentation().count
        let request = item("sin_p", mode: .picture)
        let (center, client) = await loaded([request])
        client.picture = { _ in .keys(Self.keys()) }
        await center.loadPicture(request)
        for key in Self.keys().prefix(6) { center.select(key.id, for: request) }
        #expect(defaults.dictionaryRepresentation().count == before)
        #expect(!UserDefaults.standard.dictionaryRepresentation().keys.contains { $0.localizedCaseInsensitiveContains("secureinput") })
        #expect(!String(describing: Self.keys()[0]).contains(Self.keys()[0].id))
    }

    // MARK: 폴링

    @Test("start는 간격마다 목록을 읽고, stop하면 멈춘다. 같은 주제의 start는 상태를 두고 클라이언트만 바꾼다")
    func pollsUntilStopped() async {
        let request = item()
        let first = ScriptedSecureInputs(), second = ScriptedSecureInputs()
        first.list = { [request] }
        second.list = { [request] }
        let center = SecureInputCenter()
        center.now = { Self.now }
        center.pollInterval = .milliseconds(10)
        center.start(client: first, topicID: "topic_twr")
        #expect(await waitUntil { first.count("list") >= 3 })
        #expect(center.items == [request])
        center.start(client: second, topicID: "topic_twr")
        #expect(await waitUntil { second.count("list") >= 2 })
        #expect(center.items == [request], "같은 주제면 카드를 지우지 않는다")
        await center.submit(request, value: "000000")
        #expect(second.count("submit") == 1 && first.count("submit") == 0, "지금의 클라이언트로 보낸다")
        center.stop()
        let calls = second.count("list")
        try? await Task.sleep(for: .milliseconds(80))
        #expect(second.count("list") == calls)
    }

    @Test("새 요청이 오면 지난 안내를 지운다")
    func newRequestClearsNotice() async {
        let request = item()
        let (center, client) = await loaded([request])
        client.submitValue = { _ in throw self.conflict("secure_input_stale") }
        await center.submit(request, value: "000000")
        #expect(center.notice == SecureInputCenter.staleNotice)
        client.list = { [] }
        await center.refreshNow()
        #expect(center.notice == SecureInputCenter.staleNotice)
        client.list = { [self.item("sin_2")] }
        await center.refreshNow()
        #expect(center.notice == nil && center.items.map(\.id) == ["sin_2"])
    }

    @Test("남은 시간 문구")
    func remainingText() {
        #expect(SecureInputCenter.remainingText(expires: 1_899_996_400, now: Self.now) == "남은 시간 5:00")
        #expect(SecureInputCenter.remainingText(expires: 1_899_996_159, now: Self.now) == "남은 시간 0:59")
        #expect(SecureInputCenter.remainingText(expires: 1_899_996_100, now: Self.now) == SecureInputCenter.expiredText)
    }
}

// MARK: - 헤드 전달 추적과 TerminalModel 소유 폴링

@Suite("헤드 전달 추적(보안 입력 목록 주제)")
struct HeadDeliveryWatchTests {
    private func message(_ id: String, topic: String, profile: String?, state: MessageState, delivery: String?) -> Message {
        // 계약 모양의 JSON을 디코드해 만든다(모델 생성자에 의존하지 않는다).
        let author = profile.map { "\"\($0)\"" } ?? "null"
        let deliveryText = delivery.map { "\"\($0)\"" } ?? "null"
        let json = #"{"id":"\#(id)","topic_id":"\#(topic)","seq":1,"author_kind":"\#(profile == nil ? "user" : "agent")","author_profile":\#(author),"delivery_id":\#(deliveryText),"text":"","state":"\#(state.rawValue)","recipients":null,"cleared":false,"error":null,"created_at":"2026-01-01T00:00:00Z","completed_at":null,"activities":[],"activities_truncated":false}"#
        return try! JSONDecoder().decode(Message.self, from: Data(json.utf8))
    }

    private func delivery(_ id: String, profile: String, state: DeliveryState) -> Delivery {
        Delivery(id: id, messageID: "msg_u", recipientProfile: profile, topicSessionID: "tsess", state: state)
    }

    @Test("헤드 전달이 시작·진행되면 그 주제, 끝나면 nil. 다른 직원은 무시")
    func tracksHeadDeliveries() {
        var watch = HeadDeliveryWatch()
        watch.reset(profile: "default")
        let user = message("msg_u", topic: "topic_1", profile: nil, state: .completed, delivery: nil)
        watch.observe(.messageCreated(MessageCreatedData(
            topicID: "topic_1", message: user,
            deliveries: [delivery("dlv_1", profile: "default", state: .queued), delivery("dlv_x", profile: "atlas", state: .queued)])))
        #expect(watch.activeTopicID == "topic_1")
        let activity = Activity(id: "act_1", kind: .tool, name: "hejo_secure_input", label: "보안 입력", context: nil,
                                state: .running, startedAt: "2026-01-01T00:00:00Z", endedAt: nil)
        let other = MessageActivityData(topicID: "topic_2", messageID: "m2", deliveryID: "dlv_2", authorProfile: "atlas", activity: activity)
        #expect(watch.observe(.messageActivity(other)) == false)
        #expect(watch.activeTopicID == "topic_1")
        let own = MessageActivityData(topicID: "topic_3", messageID: "m3", deliveryID: "dlv_3", authorProfile: "default", activity: activity)
        #expect(watch.observe(.messageActivity(own)) == true)
        #expect(watch.activeTopicID == "topic_3", "가장 최근에 움직인 헤드 주제")
        let reply = message("m3", topic: "topic_3", profile: "default", state: .completed, delivery: "dlv_3")
        watch.observe(.messageCompleted(MessageCompletedData(
            topicID: "topic_3", message: reply, delivery: delivery("dlv_3", profile: "default", state: .done))))
        #expect(watch.activeTopicID == "topic_1")
        watch.observe(.agentStatus(AgentStatusData(projectID: "proj_twr", profile: "default", status: .standby, previous: .boarding, topicID: "topic_1")))
        #expect(watch.activeTopicID == nil)
        watch.observe(.messageActivity(own))
        watch.reset(profile: "other")
        #expect(watch.activeTopicID == nil)
    }

    @Test("연결 직후 주제 상태로 더한 헤드 주제는 완료·상태 변화·헤드 대기에서 지운다")
    func seededTopics() throws {
        var watch = HeadDeliveryWatch()
        watch.seed(topicIDs: ["topic_1"])
        #expect(watch.activeTopicID == nil, "헤드가 없으면 더하지 않는다")
        watch.reset(profile: "default", projectID: "proj_twr")
        watch.seed(topicIDs: ["topic_1", "topic_2"])
        #expect(watch.activeTopicID == "topic_1")
        let reply = message("m1", topic: "topic_1", profile: "default", state: .completed, delivery: "dlv_1")
        watch.observe(.messageCompleted(MessageCompletedData(
            topicID: "topic_1", message: reply, delivery: delivery("dlv_1", profile: "default", state: .done))))
        #expect(watch.activeTopicID == "topic_2")
        func topic(_ id: String, project: String, status: String) throws -> Topic {
            let json = #"{"id":"\#(id)","project_id":"\#(project)","title":"t","flight_no":1,"flight_code":"HJ001","status":"\#(status)","archived":false,"agents":["default"],"default_recipient":null,"pending_count":0,"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z","last_message_at":"2026-01-01T00:00:00Z"}"#
            return try JSONDecoder().decode(Topic.self, from: Data(json.utf8))
        }
        func updated(_ topic: Topic) -> HejoEvent {
            .topicUpdated(TopicUpdatedData(topic: topic, previousStatus: nil, reason: .status, takeoff: false))
        }
        watch.observe(updated(try topic("topic_2", project: "proj_twr", status: "DEPARTED")))
        #expect(watch.activeTopicID == nil)
        watch.observe(updated(try topic("topic_9", project: "proj_other", status: "BOARDING")))
        #expect(watch.activeTopicID == nil, "관제실이 아닌 주제는 상태로 더하지 않는다")
        watch.observe(updated(try topic("topic_3", project: "proj_twr", status: "HOLDING")))
        #expect(watch.activeTopicID == "topic_3")
    }
}

@MainActor
@Suite("TerminalModel 소유 보안 입력 폴링", .serialized)
struct TerminalSecureInputPollingTests {
    private static let listPath = "/topics/\(ControlRoomScene.topicID)/secure-inputs"

    private static func activity(delivery: String = "dlv_head") -> String {
        #"{"topic_id":"\#(ControlRoomScene.topicID)","message_id":"msg_head","delivery_id":"\#(delivery)","author_profile":"default","activity":\#(Fixture.activity("act_1", name: "hejo_secure_input", state: "running", ended: nil))}"#
    }

    private static func completed(delivery: String = "dlv_head") -> String {
        let message = Fixture.message("msg_head", topic: ControlRoomScene.topicID, seq: 2, profile: "default", text: "끝", delivery: delivery)
        let done = Fixture.delivery(delivery, message: "msg_u", profile: "default", state: "done", reply: "msg_head")
        return #"{"topic_id":"\#(ControlRoomScene.topicID)","message":\#(message),"delivery":\#(done),"context":null}"#
    }

    @Test("채팅창이 관제실이 아니어도 헤드 전달 중에는 헤드 주제 목록을 읽고, 끝나면 멈추고 비운다")
    func pollsWhileHeadDeliveryRuns() async {
        let harness = await TerminalHarness.make {
            ControlRoomScene.install($0)
            $0.plugin("GET", Self.listPath, .ok(#"{"items":[{"id":"sin_w","mode":"wait","label":"휴대폰 앱에서 승인","origin":"https://example.com","expires":4102444800}]}"#))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.head?.isAssigned == true })
        #expect(!model.isHeadSelected)
        #expect(model.headSecureInputTopicID == nil && harness.server.sent("GET", Self.listPath).isEmpty)

        harness.server.emit("message.activity", id: "s-1", data: Self.activity())
        #expect(await waitUntil { model.secureInputs.items.map(\.id) == ["sin_w"] })
        #expect(model.headSecureInputTopicID == ControlRoomScene.topicID)
        #expect(model.secureInputs.topicID == ControlRoomScene.topicID)
        // 1.5초 간격으로 다시 읽는다.
        #expect(await waitUntil(timeout: .seconds(10)) { harness.server.sent("GET", Self.listPath).count >= 2 })

        harness.server.emit("message.completed", id: "s-2", data: Self.completed())
        #expect(await waitUntil { model.headSecureInputTopicID == nil })
        #expect(model.secureInputs.items.isEmpty && model.secureInputs.topicID == nil)
        let calls = harness.server.sent("GET", Self.listPath).count
        try? await Task.sleep(for: .milliseconds(1800))
        #expect(harness.server.sent("GET", Self.listPath).count == calls, "전달이 끝나면 읽지 않는다")
    }

    private static let waitList = #"{"items":[{"id":"sin_w","mode":"wait","label":"휴대폰 앱에서 승인","origin":"https://example.com","expires":4102444800}]}"#

    /// 관제실 주제 상태를 바꾼다(연결 직후 읽는 주제 목록).
    private static func headTopics(_ server: MockHejoServer, status: String) {
        server.plugin("GET", "/projects/\(ControlRoomScene.projectID)/topics", .ok(Fixture.page(
            [Fixture.topic(ControlRoomScene.topicID, project: ControlRoomScene.projectID, title: "오늘 할 일", no: 1,
                           status: status, recipient: "default")])))
    }

    @Test("카드 대기 중에 앱을 켜면(채팅창은 다른 주제, 이벤트 없음) 관제실 주제 상태로 카드를 찾는다")
    func startDuringWait() async {
        let harness = await TerminalHarness.make {
            ControlRoomScene.install($0)
            Self.headTopics($0, status: "BOARDING")
            $0.plugin("GET", Self.listPath, .ok(Self.waitList))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(!model.isHeadSelected)
        #expect(await waitUntil { model.secureInputs.items.map(\.id) == ["sin_w"] })
        #expect(model.headSecureInputTopicID == ControlRoomScene.topicID)
    }

    @Test("다시 연결하면 진행 중인 헤드 주제의 카드를 이벤트 없이 다시 찾는다")
    func reconnectDuringWait() async {
        let harness = await TerminalHarness.make {
            ControlRoomScene.install($0)
            $0.plugin("GET", Self.listPath, .ok(Self.waitList))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.head?.isAssigned == true })
        #expect(model.headSecureInputTopicID == nil && model.secureInputs.items.isEmpty)
        // 연결이 끊긴 사이 헤드가 카드를 띄우고 대기에 들어갔다.
        Self.headTopics(harness.server, status: "BOARDING")
        model.reconnect()
        #expect(await waitUntil { model.secureInputs.items.map(\.id) == ["sin_w"] })
        #expect(model.headSecureInputTopicID == ControlRoomScene.topicID)
    }

    @Test("카드가 보이던 헤드 주제를 떠나면 모델이 그림·키·선택을 지우고 카드는 남긴다")
    func leavingHeadTopicPurgesPictures() async {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8)
                       + [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 0, 0, 0, 0]).base64EncodedString()
        let positions = [(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2), (2, 0), (2, 1), (2, 2), (3, 1)]
        let keys = positions.enumerated().map { index, position in
            #"{"id":"\#(String(format: "%032x", index + 1))","row":\#(position.0),"column":\#(position.1),"png":"\#(png)"}"#
        }
        let harness = await TerminalHarness.make {
            ControlRoomScene.install($0)
            Self.headTopics($0, status: "BOARDING")
            $0.plugin("GET", Self.listPath, .ok(#"{"items":[{"id":"sin_p","mode":"picture","label":"결제 비밀번호","origin":"https://example.com","expires":4102444800}]}"#))
            $0.plugin("GET", "/secure-inputs/sin_p/picture", .ok(#"{"keys":[\#(keys.joined(separator: ","))]}"#))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await model.enterHead())
        #expect(await waitUntil { model.selectedTopicID == ControlRoomScene.topicID && !model.secureInputs.items.isEmpty })
        let card = model.secureInputs.items[0]
        await model.secureInputs.loadPicture(card)
        model.secureInputs.select(String(format: "%032x", 1), for: card)
        #expect(model.secureInputs.holdsPictureData && model.secureInputs.selectionCount(for: "sin_p") == 1)
        model.selectProject("proj_b")
        #expect(await waitUntil { model.selectedProjectID == "proj_b" })
        #expect(!model.secureInputs.holdsPictureData)
        #expect(model.secureInputs.items.map(\.id) == ["sin_p"], "카드는 남는다(헤드 전달은 계속 진행 중)")
    }

    @Test("완료는 지금의 연결로 보낸다")
    func finishUsesCurrentClient() async {
        let harness = await TerminalHarness.make {
            ControlRoomScene.install($0)
            $0.plugin("GET", Self.listPath, .ok(#"{"items":[{"id":"sin_w","mode":"wait","label":"휴대폰 앱에서 승인","origin":"https://example.com","expires":4102444800}]}"#))
            $0.plugin("POST", "/secure-inputs/sin_w", .ok(#"{"state":"done"}"#))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.head?.isAssigned == true })
        harness.server.emit("message.activity", id: "s-1", data: Self.activity())
        #expect(await waitUntil { !model.secureInputs.items.isEmpty })
        await model.secureInputs.finish(model.secureInputs.items[0])
        let posts = harness.server.sent("POST", "/secure-inputs/sin_w")
        #expect(posts.count == 1)
        #expect(model.secureInputs.notice == SecureInputCenter.doneNotice)
    }
}
