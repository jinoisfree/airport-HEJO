// 서버가 바라는 값을 받아 적용하고 보고하는 흐름(계약 6절 **맥 앱 설정**의 '맥이 하는 일'). 네트워크 없이 모의 서버로 돈다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

private let serverA = "https://a.example.com"
private let serverB = "https://b.example.com"

/// 시험이 열어 줄 때까지 붙잡는 문.
private final class Door: Sendable {
    private let reached = AsyncStream<Void>.makeStream()
    private let opened = AsyncStream<Void>.makeStream()
    func pass() async {
        reached.continuation.finish()
        for await _ in opened.stream {}
    }
    func waitUntilReached() async { for await _ in reached.stream {} }
    func open() { opened.continuation.finish() }
}

/// `/app-settings`만 아는 서버. 정해 둔 답을 주고 받은 보고를 적는다.
private final class Server: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var state = AppSettings()
    private var received: [AppSettingsReport] = []
    private var readCount = 0, refused = 0, inFlight = 0, mostInFlight = 0
    private var failures: [String: Int] = [:]
    private var doors: [String: Door] = [:]
    private var onReport: (@Sendable (inout AppSettings) -> Void)?

    var reports: [AppSettingsReport] { lock.withLock { received } }
    var reads: Int { lock.withLock { readCount } }
    var refusals: Int { lock.withLock { refused } }
    var maxInFlight: Int { lock.withLock { mostInFlight } }

    func want(_ key: String, _ value: JSONValue, _ revision: Int) {
        lock.withLock {
            state.values[key] = .init(value: value, revision: revision)
            state.revision = max(state.revision, revision)
        }
    }
    func ask(_ open: AppSettings.Open?) { lock.withLock { state.open = open } }
    /// 그 메서드의 답을 이 상태 코드로 바꾼다(`nil`이면 정상).
    func fail(_ method: String, _ status: Int?) { lock.withLock { failures[method] = status } }
    /// 그 메서드의 다음 요청 하나를 붙잡는다.
    func hold(_ method: String, _ door: Door) { lock.withLock { doors[method] = door } }
    /// 보고를 받을 때마다 서버의 값을 바꾼다.
    func afterReport(_ change: @escaping @Sendable (inout AppSettings) -> Void) { lock.withLock { onReport = change } }

    func client() -> PluginClient {
        PluginClient(
            baseURL: URL(string: "https://example.com")!, credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: self)
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let method = request.httpMethod ?? "GET"
        #expect(request.url?.path == "/api/plugins/hejo_app/app-settings")
        let door = lock.withLock {
            inFlight += 1
            mostInFlight = max(mostInFlight, inFlight)
            if method == "GET" { readCount += 1 }
            return doors.removeValue(forKey: method)
        }
        await door?.pass()
        defer { lock.withLock { inFlight -= 1 } }
        if let status = lock.withLock({ failures[method] }) {
            lock.withLock { refused += 1 }
            return HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: Data(#"{"detail":"Not Found"}"#.utf8))
        }
        let report = method == "PUT" ? try JSONDecoder().decode(AppSettingsReport.self, from: request.httpBody ?? Data()) : nil
        let answer = lock.withLock {
            if let report {
                received.append(report)
                onReport?(&state)
            }
            return state
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(answer))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        HTTPStream(status: 200, chunks: AsyncThrowingStream { _ in })
    }
}

/// 값 저장소의 대역. 설정처럼 `UserDefaults`에도 써서 바뀐 신호가 나게 한다.
@MainActor private final class Values: RemoteValuing {
    var now: [String: JSONValue] = ["app.theme": .string("system"), "app.pet_size": .number(100)]
    var applied: [String] = []
    var refuse: [String: String] = [:]
    var doors: [String: Door] = [:]
    func current() -> [String: JSONValue] { now }
    func apply(key: String, value: JSONValue) async -> RemoteOutcome {
        applied.append(key)
        await doors.removeValue(forKey: key)?.pass()
        if let reason = refuse[key] { return .failed(reason) }
        now[key] = value
        return .done
    }
}

@MainActor private final class Actions: RemoteActing {
    let keys: Set<String> = ["app.server_switch", "app.logout"]
    var runs: [String] = []
    var outcome: RemoteOutcome?
    var waiting: [String: [AppSettingsReport.Result]] = [:]
    var screens: [String] = []
    var knowsScreen = true
    func run(key: String, value: JSONValue, revision: Int, server: String) async -> RemoteOutcome? {
        runs.append("\(key) \(revision) \(server)")
        return outcome
    }
    func settled(server: String) -> [AppSettingsReport.Result] { waiting.removeValue(forKey: server) ?? [] }
    func open(screen: String) -> Bool {
        screens.append(screen)
        return knowsScreen
    }
}

/// 앱 하나. `restart()`는 같은 저장소로 앱을 다시 켠 것이다.
@MainActor private final class Mac {
    let defaults: UserDefaults
    let values = Values(), actions = Actions()
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    var client: PluginClient?
    var address = serverA
    /// 사용자가 바꾼 값을 모으는 시간. 기본은 이 시험에서 끝나지 않는다.
    var settle: @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(3600)) }
    private(set) var sync: RemoteSettingsSync!

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        restart()
    }

    func restart() {
        sync = RemoteSettingsSync(
            client: { [weak self] in self?.client }, server: { [weak self] in self?.address }, values: values, actions: actions,
            defaults: defaults, now: { [weak self] in self?.clock ?? Date() }, settle: { [weak self] in await self?.settle() })
    }

    /// 새로 연결하고 첫 보고가 닿을 때까지 기다린다.
    func connect(_ server: Server, _ address: String = serverA) async throws {
        let before = server.reports.count
        open(server, address)
        try await petWait("연결 뒤 보고") { server.reports.count > before }
    }

    func open(_ server: Server, _ address: String = serverA) {
        client = server.client()
        self.address = address
        sync.connectionChanged(connected: true)
    }

    func disconnect() {
        client = nil
        sync.connectionChanged(connected: false)
    }

    func topicUpdated(appRequest: Bool = true) {
        sync.handle(.topicUpdated(TopicUpdatedData(
            topic: Topic(id: "topic_example_1", projectID: "proj_example_1", title: "예시", flightNo: 1, flightCode: "HJ001",
                         status: .departed, createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z", appRequest: appRequest),
            previousStatus: nil, reason: .status, takeoff: false)))
    }

    /// 앞의 처리가 모두 끝난 뒤의 새 보고 하나를 받아 온다. 처리는 차례로 하므로 앞에서 하지 않은 일은 이때도 없다.
    func nextReport(_ server: Server) async throws -> AppSettingsReport {
        let before = server.reports.count
        clock += RemoteSettingsSync.foregroundGap
        sync.appBecameActive()
        try await petWait("다음 보고") { server.reports.count > before }
        return server.reports.last!
    }
}

@MainActor
@Suite struct RemoteSettingsSyncTests {
    private func mac() -> (Mac, () -> Void) {
        let made = TestDefaults.make("remote-settings")
        return (Mac(made.defaults), made.cleanup)
    }

    @Test func appliesNewNumbersInOrderAndReports() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        server.want("app.theme", .string("dark"), 3)
        server.want("app.pet_size", .number(80), 2)
        server.want("app.three_tap", .bool(true), 5)
        mac.values.refuse["app.three_tap"] = String(repeating: "가", count: 250)
        try await mac.connect(server)
        #expect(mac.values.applied == ["app.pet_size", "app.theme", "app.three_tap"])
        let report = server.reports[0]
        #expect(report.seenRevision == 5)
        #expect(report.values == mac.values.now)
        #expect(report.results == [
            .init(key: "app.pet_size", revision: 2, ok: true), .init(key: "app.theme", revision: 3, ok: true),
            .init(key: "app.three_tap", revision: 5, ok: false, reason: String(repeating: "가", count: 200)),
        ])
        #expect(report.deviceID == RemoteDevice.id(defaults: mac.defaults))
        // 받아들여진 결과는 다시 보내지 않고, 같은 연결 신호가 또 와도 아무 일도 없다.
        mac.sync.connectionChanged(connected: true)
        #expect(try await mac.nextReport(server).results.isEmpty)
        #expect(server.reads == 1 && server.reports.count == 2)
    }

    @Test func oldNumbersNeverOverwriteWhatTheUserChose() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        server.want("app.theme", .string("dark"), 4)
        try await mac.connect(server)
        #expect(mac.values.now["app.theme"] == .string("dark"))
        mac.values.now["app.theme"] = .string("light")
        // 다시 연결해도, 새 요청이 와도, 앱을 다시 켜도 본 번호는 적용하지 않는다.
        mac.disconnect()
        try await mac.connect(server)
        server.want("app.pet_size", .number(80), 3)
        mac.topicUpdated()
        #expect(try await mac.nextReport(server).seenRevision == 4)
        mac.disconnect()
        mac.restart()
        try await mac.connect(server)
        #expect(mac.values.applied == ["app.theme"])
        #expect(server.reports.last?.values["app.theme"] == .string("light"))
        #expect(server.reports.flatMap(\.results).count == 1)
    }

    @Test func requestMadeWhileAwayIsAppliedOnConnect() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        try await mac.connect(server)
        mac.disconnect()
        server.want("app.theme", .string("dark"), 1)
        mac.topicUpdated()
        #expect(mac.values.applied.isEmpty)
        try await mac.connect(server)
        #expect(mac.values.applied == ["app.theme"])
        #expect(server.reports.last?.results == [.init(key: "app.theme", revision: 1, ok: true)])
    }

    @Test func readsOnlyWhenTheTopicSaysSo() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        try await mac.connect(server)
        mac.topicUpdated(appRequest: false)
        _ = try await mac.nextReport(server)
        #expect(server.reads == 1)
        server.want("app.theme", .string("dark"), 1)
        mac.topicUpdated()
        try await petWait("적용 결과 보고") { server.reports.last?.results.isEmpty == false }
        #expect(server.reads == 2 && mac.values.applied == ["app.theme"])
    }

    @Test func unsentResultsWaitForTheNextConnection() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        server.want("app.theme", .string("dark"), 1)
        server.fail("PUT", 503)
        mac.open(server)
        try await petWait("거절된 보고") { server.refusals == 1 }
        mac.disconnect()
        mac.restart()
        server.fail("PUT", nil)
        try await mac.connect(server)
        #expect(mac.values.applied == ["app.theme"])
        #expect(server.reports.map(\.results) == [[.init(key: "app.theme", revision: 1, ok: true)]])
        #expect(try await mac.nextReport(server).results.isEmpty)
    }

    // 번호를 저장한 뒤 적용하다가 앱이 꺼졌다. 끝났는지 모르므로 다시 적용하지 않고 결과도 지어내지 않는다.
    @Test func quittingWhileApplyingDoesNotRepeat() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server(), door = Door()
        server.want("app.theme", .string("dark"), 7)
        mac.values.doors["app.theme"] = door
        mac.open(server)
        await door.waitUntilReached()
        mac.restart()
        try await mac.connect(server)
        #expect(mac.values.applied == ["app.theme"])
        #expect(server.reports.map(\.seenRevision) == [7] && server.reports[0].results.isEmpty)
        door.open()
    }

    @Test func eachServerHasItsOwnNumbersAndResults() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let a = Server(), b = Server()
        a.want("app.theme", .string("dark"), 9)
        b.want("app.pet_size", .number(80), 2)
        a.fail("PUT", 503)
        mac.open(a, serverA)
        try await petWait("첫 서버의 적용") { mac.values.applied == ["app.theme"] }
        try await mac.connect(b, serverB)
        #expect(mac.values.applied == ["app.theme", "app.pet_size"])
        #expect(b.reports.map(\.seenRevision) == [2])
        #expect(b.reports[0].results == [.init(key: "app.pet_size", revision: 2, ok: true)])
        a.fail("PUT", nil)
        try await mac.connect(a, serverA)
        #expect(a.reports.map(\.seenRevision) == [9])
        #expect(a.reports[0].results == [.init(key: "app.theme", revision: 9, ok: true)])
    }

    @Test func changingServersStopsTheRest() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let a = Server(), b = Server(), door = Door()
        a.want("app.theme", .string("dark"), 1)
        a.want("app.pet_size", .number(80), 2)
        mac.values.doors["app.theme"] = door
        mac.open(a, serverA)
        await door.waitUntilReached()
        mac.open(b, serverB)
        door.open()
        try await petWait("새 서버에 보고") { !b.reports.isEmpty }
        #expect(mac.values.applied == ["app.theme"])
        #expect(a.reports.isEmpty)
        #expect(b.reports[0].seenRevision == 0 && b.reports[0].results.isEmpty)
        // 멈춘 뒤의 것은 그 서버에 돌아왔을 때 이어서 한다.
        try await mac.connect(a, serverA)
        #expect(mac.values.applied == ["app.theme", "app.pet_size"])
        #expect(a.reports[0].results.map(\.revision) == [1, 2])
    }

    @Test func macOnlyActionsReportLater() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        server.want("app.server_switch", .string("https://secret.example.com"), 1)
        try await mac.connect(server)
        #expect(mac.actions.runs == ["app.server_switch 1 \(serverA)"] && mac.values.applied.isEmpty)
        #expect(server.reports[0].seenRevision == 1 && server.reports[0].results.isEmpty)
        for (key, value) in mac.defaults.dictionaryRepresentation() where key.hasPrefix("hejo.") {
            let text = (value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
            #expect(!text.contains("secret"), "\(key)")
        }
        // 다시 연결됐을 때 확정된 결과를 보관함에 합쳐 보낸다. 보내지 못하면 남는다.
        let done = AppSettingsReport.Result(key: "app.server_switch", revision: 1, ok: true)
        mac.actions.waiting[serverA] = [done]
        mac.disconnect()
        server.fail("GET", 503)
        mac.open(server)
        try await petWait("결과 꺼내기") { mac.actions.waiting.isEmpty }
        mac.disconnect()
        server.fail("GET", nil)
        mac.actions.outcome = .failed("할 수 없어요.")
        server.want("app.logout", .bool(true), 2)
        try await mac.connect(server)
        #expect(server.reports.last?.results == [done, .init(key: "app.logout", revision: 2, ok: false, reason: "할 수 없어요.")])
    }

    /// 전환·업데이트가 실패하면 연결이 끊기지 않는다. 실행 기록이 저장된 신호만으로 결과를 보낸다.
    @Test func failedActionsReportWithoutReconnecting() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        mac.settle = {}
        try await mac.connect(server)
        let failed = AppSettingsReport.Result(key: "app.server_switch", revision: 1, ok: false, reason: "바꾸지 못했어요.")
        mac.actions.waiting[serverA] = [failed]
        mac.defaults.set(1, forKey: "example")
        try await petWait("실패 보고") { server.reports.count == 2 }
        #expect(server.reports[1].results == [failed] && server.reads == 1)
    }

    // MARK: 화면 열기

    private func ask(_ mac: Mac, _ id: String, _ screen: String = "vault", in seconds: TimeInterval) -> AppSettings.Open {
        .init(id: id, screen: screen, expiresAt: (mac.clock + seconds).ISO8601Format())
    }

    @Test func opensAScreenOnce() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        server.ask(ask(mac, "open_example_1", in: 60))
        try await mac.connect(server)
        #expect(mac.actions.screens == ["vault"] && server.reports.map(\.opened) == ["open_example_1"])
        // 서버가 같은 요청을 또 줘도, 앱을 다시 켜도 다시 열지 않는다.
        mac.topicUpdated()
        mac.disconnect()
        mac.restart()
        try await mac.connect(server)
        #expect(mac.actions.screens == ["vault"] && server.reports.last?.opened == nil)
        // 모르는 화면은 열었다고 알리지 않는다.
        mac.actions.knowsScreen = false
        server.ask(ask(mac, "open_example_2", "unknown", in: 60))
        mac.topicUpdated()
        try await petWait("모르는 화면") { mac.actions.screens == ["vault", "unknown"] }
        #expect(try await mac.nextReport(server).opened == nil)
    }

    @Test func expiredScreensStayClosed() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server(), door = Door()
        server.ask(ask(mac, "open_example_1", in: 0))
        try await mac.connect(server)
        // 받을 때는 남아 있었지만 앞의 적용이 길어져 지났다.
        server.ask(ask(mac, "open_example_2", in: 60))
        server.want("app.theme", .string("dark"), 1)
        mac.values.doors["app.theme"] = door
        mac.topicUpdated()
        await door.waitUntilReached()
        mac.clock += 61
        door.open()
        try await petWait("적용 결과 보고") { server.reports.last?.results.isEmpty == false }
        server.ask(.init(id: "open_example_3", screen: "vault", expiresAt: "곧"))
        _ = try await mac.nextReport(server)
        #expect(mac.actions.screens.isEmpty)
        #expect(server.reports.allSatisfy { $0.opened == nil })
    }

    // MARK: 보고하는 때

    @Test func followsNewNumbersInTheAnswerButNotForever() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        server.afterReport { state in
            state.revision += 1
            state.values["app.theme"] = .init(value: .string("dark"), revision: state.revision)
        }
        mac.open(server)
        try await petWait("이어진 보고") { server.reports.count == RemoteSettingsSync.maxRounds }
        #expect(server.reports.map(\.seenRevision) == Array(0..<RemoteSettingsSync.maxRounds))
        // 다음 신호가 올 때까지 멈춰 있다. 적용한 것의 결과는 모두 보냈다.
        try await Task.sleep(for: .milliseconds(100))
        #expect(server.reports.count == RemoteSettingsSync.maxRounds)
        #expect(server.reports.flatMap(\.results).map(\.revision) == Array(1..<RemoteSettingsSync.maxRounds))
    }

    @Test func activeTimeMovesOnlyWhenTheUserComesBack() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        try await mac.connect(server)
        #expect(server.reports.last?.activeAt == "1970-01-01T00:00:00Z")
        let first = try await mac.nextReport(server).activeAt
        #expect(first == mac.clock.ISO8601Format())
        // 1분 안에 다시 앞으로 오면 시각만 적어 두고 보내지 않는다.
        let count = server.reports.count
        mac.clock += 59
        mac.sync.appBecameActive()
        let latest = mac.clock.ISO8601Format()
        mac.clock += 3600
        mac.disconnect()
        mac.restart()
        try await mac.connect(server)
        #expect(server.reports.count == count + 1)
        #expect(server.reports.last?.activeAt == latest)
    }

    @Test func gathersTheUsersEdits() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server()
        var doors: [Door] = []
        mac.settle = {
            let door = Door()
            doors.append(door)
            await door.pass()
        }
        try await mac.connect(server)
        mac.values.now["app.theme"] = .string("dark")
        mac.values.now["app.pet_size"] = .number(50)
        for number in 0..<5 { mac.defaults.set(number, forKey: "example") }
        try await petWait("모으기 시작") { doors.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(doors.count == 1 && server.reports.count == 1)
        doors[0].open()
        try await petWait("바뀐 값 보고") { server.reports.count == 2 }
        #expect(server.reports[1].values == mac.values.now)
        // 보고하며 저장한 것 때문에 온 신호는 값이 그대로라 보고하지 않는다.
        mac.defaults.set(9, forKey: "example")
        try await petWait("다시 모으기") { doors.count == 2 }
        doors[1].open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.reports.count == 2 && server.reads == 1)
    }

    @Test func signalsDuringWorkRunOnceMore() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let server = Server(), door = Door()
        server.hold("GET", door)
        mac.open(server)
        await door.waitUntilReached()
        server.want("app.theme", .string("dark"), 1)
        for _ in 0..<5 { mac.topicUpdated() }
        mac.sync.appBecameActive()
        door.open()
        try await petWait("이어진 처리") { server.reads == 2 && server.reports.count >= 2 }
        _ = try await mac.nextReport(server)
        #expect(server.reads == 2 && server.maxInFlight == 1)
        #expect(mac.values.applied == ["app.theme"])
        #expect(server.reports.flatMap(\.results).count == 1)
    }

    @Test func oldServersAreLeftAlone() async throws {
        let (mac, cleanup) = mac(); defer { cleanup() }
        let old = Server()
        old.fail("GET", 404)
        old.fail("PUT", 404)
        mac.open(old)
        try await petWait("첫 읽기") { old.reads == 1 }
        try await Task.sleep(for: .milliseconds(50))
        mac.topicUpdated()
        mac.sync.appBecameActive()
        try await Task.sleep(for: .milliseconds(50))
        #expect(old.reads == 1 && old.reports.isEmpty)
        // 서버를 새 판으로 바꾸고 다시 연결하면 쓴다.
        old.fail("GET", nil)
        old.fail("PUT", nil)
        mac.disconnect()
        try await mac.connect(old)
        #expect(old.reads == 2)
    }
}
