// 활주로 장면의 상태 쪽(REQ-HV11-22 AC-01·03–09): 주제 상태·이륙 이벤트·삭제 응답·스냅샷·다시 연결 때의 단건 조회 → 장면 명령.
// 장면 계산은 단계를 시험이 직접 정하는 가짜 엔진으로 바꾼다(실제 엔진의 시간·난수와 무관하게 명령만 본다).
// 모델 시험은 모의 서버(실제 포트·`~/.hermes`·키체인 없음)에 이벤트 스트림을 끊을 수 있는 전송을 씌워 돌린다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

// MARK: 가짜 장면 계산

/// 가짜 엔진이 받은 명령과 이륙을 기록하고, 시험이 단계를 넘긴다.
final class FakeRunwayScript: @unchecked Sendable {
    var applied: [RunwayCommand] = []
    /// 실제로 이륙한 주제(이륙 단계에 들어간 순서).
    var takeoffs: [String] = []
    /// 참이면 끝 신호를 받아도 기억만 하고 이륙하지 않는다(강도들이 아직 다 내리지 않음).
    var holdTakeoff = false
    /// 참이면 다음 걸음에서 이륙·도착·취소를 끝내고 평소로 돌아간다.
    var settleOnStep = false
    /// 쉬는 상태로 들어가며 장면을 곧바로 평소로 둔 횟수.
    var rests = 0

    /// 그 주제로 장면을 만든 명령 수(`start`·`startAndFinish`).
    func scenes(_ topicID: String) -> Int {
        applied.filter {
            switch $0 {
            case .start(let id, _, _), .startAndFinish(let id, _, _): return id == topicID
            default: return false
            }
        }.count
    }

    func cancels(_ topicID: String) -> Int { applied.filter { $0 == .cancel(topicID: topicID) }.count }
}

struct FakeRunwayEngine: RunwaySceneEngine {
    let script: FakeRunwayScript
    private(set) var scene = RunwayScene(width: RunwayMetrics.referenceWidth, time: 0)
    private(set) var topicID: String?
    private var pendingFinish = false

    init(script: FakeRunwayScript) { self.script = script }

    mutating func apply(_ command: RunwayCommand) {
        script.applied.append(command)
        switch command {
        case .start(let id, _, let code):
            guard topicID == nil, scene.phase == .idle else { return }
            topicID = id
            scene.flightCode = code
            scene.phase = .ready
        case .finish(let id):
            guard topicID == id else { return }
            pendingFinish = true
            tryTakeoff()
        case .startAndFinish(let id, _, let code):
            guard topicID == nil, scene.phase == .idle else { return }
            topicID = id
            scene.flightCode = code
            scene.phase = .ready
            pendingFinish = true
            tryTakeoff()
        case .cancel(let id):
            guard topicID == id else { return }
            topicID = nil
            scene.phase = .cancel
        }
    }

    mutating func resize(width: CGFloat) { scene.width = width }

    mutating func rest() {
        script.rests += 1
        topicID = nil
        pendingFinish = false
        scene.phase = .idle
        scene.flightCode = nil
    }

    mutating func step(dt: Double, reduceMotion: Bool) {
        scene.time += dt
        tryTakeoff()
        if script.settleOnStep, [.takeoff, .arrive, .cancel].contains(scene.phase) {
            scene.phase = .idle
            scene.flightCode = nil
            topicID = nil
        }
    }

    private mutating func tryTakeoff() {
        guard pendingFinish, !script.holdTakeoff, let topicID else { return }
        pendingFinish = false
        scene.phase = .takeoff
        script.takeoffs.append(topicID)
    }
}

/// 손으로 돌리는 쉬기 시계: `advance(by:)`로 시간을 흘려 때가 된 것만 울린다(실제로 기다리지 않는다).
@MainActor
final class ManualRestClock: RunwayRestClock {
    private(set) var now = 0.0
    private var alarms: [(id: Int, at: Double, fire: @MainActor () -> Void)] = []
    private var nextID = 0

    /// 걸려 있는 알람 수.
    var pending: Int { alarms.count }

    func schedule(after seconds: Double, _ fire: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let id = nextID
        nextID += 1
        alarms.append((id, now + seconds, fire))
        return { [weak self] in self?.alarms.removeAll { $0.id == id } }
    }

    func advance(by seconds: Double) {
        now += seconds
        while let index = alarms.firstIndex(where: { $0.at <= now }) {
            let alarm = alarms.remove(at: index)
            alarm.fire()
        }
    }
}

@MainActor
extension RunwayStage {
    /// 시험용 무대(가짜 엔진, 손으로 돌리는 쉬기 시계).
    static func fake(_ script: FakeRunwayScript, clock: ManualRestClock = ManualRestClock()) -> RunwayStage {
        RunwayStage(engine: FakeRunwayEngine(script: script), restClock: clock)
    }

    /// 그 주제 하나만 대상으로 단건 조회 차례를 새로 시작하고 곧바로 결과를 반영한다(규칙 시험이 결과만 볼 때).
    func verified(topicID: String, _ result: RunwayDirector.Lookup) {
        verified(topicID: topicID, round: beginVerification([topicID]), result)
    }

    /// 이륙·새 기체 도착(또는 취소)을 끝내 장면을 평소로 돌린다.
    func settle(_ script: FakeRunwayScript) {
        script.settleOnStep = true
        step(dt: 0.1, reduceMotion: false)
        script.settleOnStep = false
    }
}

// MARK: 이벤트 스트림을 끊을 수 있는 모의 서버

/// `MockHejoServer`를 감싸 이벤트 스트림을 시험이 끊을 수 있게 한다(다시 연결 흉내).
final class DroppableStreamServer: HTTPTransport, @unchecked Sendable {
    let inner: MockHejoServer
    private let lock = NSLock()
    private var current: AsyncThrowingStream<Data, Error>.Continuation?
    private var openCount = 0

    init(inner: MockHejoServer) { self.inner = inner }

    /// 이벤트 스트림을 연 횟수.
    var opens: Int { lock.withLock { openCount } }

    func send(_ request: URLRequest) async throws -> HTTPResponse { try await inner.send(request) }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        let upstream = try await inner.openStream(request)
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let pump = Task {
            do { for try await chunk in upstream.chunks { continuation.yield(chunk) } } catch {}
        }
        continuation.onTermination = { _ in pump.cancel() }
        lock.withLock {
            current = continuation
            openCount += 1
        }
        return HTTPStream(status: upstream.status, headers: upstream.headers, chunks: stream)
    }

    /// 서버가 스트림을 정상으로 닫는다: 앱은 1초 뒤 마지막 `id`로 다시 구독한다(목록은 다시 불러오지 않는다).
    func drop() { lock.withLock { current }?.finish() }

    /// 커서 만료로 끊는다: 앱은 목록을 다시 불러온 뒤(새 스냅샷) 곧바로 다시 구독한다.
    func expire() {
        lock.withLock { current }?.finish(throwing: HejoError.cursorExpired(reason: .ttl, ServerMessage(code: "cursor_expired")))
    }
}

/// 시험이 바꿀 수 있는 서버 주소(주소 바꾸기 흉내. 실제 연결은 같은 모의 서버로 간다).
final class HarnessAddress: @unchecked Sendable {
    private let lock = NSLock()
    private var current = "http://127.0.0.1:9119"
    var value: String {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

/// 활주로 상태 시험의 틀: 모의 서버 + 끊을 수 있는 스트림 + 가짜 장면 계산을 넣은 모델.
@MainActor
struct RunwayHarness {
    let terminal: TerminalHarness
    let link: DroppableStreamServer
    let script: FakeRunwayScript
    /// 무대의 쉬기 시계.
    let clock: ManualRestClock
    var model: TerminalModel { terminal.model }
    var server: MockHejoServer { terminal.server }
    var stage: RunwayStage { terminal.model.runway }

    static func make(
        _ customize: (MockHejoServer) -> Void = { _ in }, configure: (TerminalModel) -> Void = { _ in }
    ) async -> RunwayHarness {
        let server = MockHejoServer()
        Fixture.installStandard(server)
        customize(server)
        let link = DroppableStreamServer(inner: server)
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: link,
            credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        let name = "hejo.test.runway." + UUID().uuidString
        let settings = UserDefaults(suiteName: name)!
        let center = NotificationCenter()
        let address = HarnessAddress()
        let model = TerminalModel(dependencies: TerminalDependencies(
            connect: { await connector.connect() },
            login: { provider, username, password in try await connector.login(provider: provider, username: username, password: password) },
            currentAddress: { address.value },
            changeAddress: { new in
                address.value = new
                return await connector.connect()
            }), settingsDefaults: settings, settingsCenter: center)
        let script = FakeRunwayScript()
        let clock = ManualRestClock()
        model.runway = .fake(script, clock: clock)
        model.clipboard = RecordingClipboard()
        model.fileRevealer = RecordingRevealer()
        configure(model)
        model.start()
        let terminal = TerminalHarness(
            server: server, model: model, settings: settings, center: center,
            cleanup: { settings.removePersistentDomain(forName: name) })
        await terminal.waitReady()
        // 서버 요약(3)이 반영된 뒤에 시작한다(늦게 온 요약이 시험 중의 이륙 수를 되돌리지 않게).
        if !(await waitUntil { model.takeoff.todayCount == 3 }) { Issue.record("오늘 이륙 수를 읽지 못했다") }
        return RunwayHarness(terminal: terminal, link: link, script: script, clock: clock)
    }

    /// 주제 JSON(모의 서버 응답·이벤트 공용).
    static func topicJSON(_ id: String, project: String = "proj_a", no: Int, status: String, archived: Bool = false) -> String {
        Fixture.topic(id, project: project, title: "주제 \(id)", no: no, status: status, archived: archived)
    }

    /// `topic.updated` 하나를 보내고 모델이 처리할 때까지 기다린다(관측 상태가 그 값이 될 때까지).
    /// 같은 id의 재생처럼 처리 흔적이 남지 않는 이벤트는 `wait: false`로 보내고 뒤이어 다른 이벤트로 기다린다.
    func emit(
        _ eventID: String, _ id: String, project: String = "proj_a", no: Int, status: String, from previous: String?,
        takeoff: Bool = false, archived: Bool = false, wait: Bool = true
    ) async {
        let previousText = previous.map { "\"\($0)\"" } ?? "null"
        let data = #"{"topic":\#(Self.topicJSON(id, project: project, no: no, status: status, archived: archived)),"previous_status":\#(previousText),"reason":"status","takeoff":\#(takeoff)}"#
        server.emit("topic.updated", id: eventID, data: data)
        guard wait else { return }
        let model = model
        let expected = TopicStatus(rawValue: status)
        let done = await waitUntil { model.takeoff.knownStatus[id] == expected }
        if !done { Issue.record("이벤트 \(eventID)가 처리되지 않았다") }
    }

    /// 앞선 이벤트가 모두 처리됐음을 확인하는 표시 이벤트(다른 주제의 상태 바꿈, 장면에 영향 없음: DEPARTED → DEPARTED).
    func flush(_ eventID: String) async {
        await emit(eventID, "topic_flush_\(eventID)", project: "proj_zz", no: 900, status: "DEPARTED", from: "DEPARTED")
    }

    /// 스트림을 끊고 다시 열릴 때까지 기다린다. `expire`면 목록을 다시 불러온 스냅샷이 반영될 때까지도 기다린다.
    func reconnect(expire: Bool = false) async {
        let before = link.opens
        let generation = model.topics.generation
        if expire { link.expire() } else { link.drop() }
        let model = model
        let link = link
        let reopened = await waitUntil { link.opens > before && model.eventStream == .live }
        if !reopened { Issue.record("이벤트 스트림이 다시 열리지 않았다") }
        if expire, !(await waitUntil { model.topics.generation > generation }) { Issue.record("목록을 다시 불러오지 않았다") }
    }

    func lookups(_ topicID: String) -> Int { server.sent("GET", "/topics/\(topicID)").count }
}

// MARK: 규칙 시험(모델 없이 무대만)

@Suite @MainActor struct RunwayDirectorTests {
    private func topic(_ id: String, project: String = "proj_1", status: TopicStatus, archived: Bool = false) -> Topic {
        Topic(
            id: id, projectID: project, title: "주제 \(id)", flightNo: 1, flightCode: "HJ-\(id)", status: status, archived: archived,
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z")
    }

    private func make() -> (RunwayStage, FakeRunwayScript) {
        let script = FakeRunwayScript()
        return (.fake(script), script)
    }

    // ① DEPARTED → BOARDING(평소 상태)에서 그 주제를 맡는다. 깃발 제목과 편명이 명령에 실린다.
    @Test func startClaimsTheTopicWhenIdle() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        #expect(script.applied == [.start(topicID: "a", title: "주제 a", flightCode: "HJ-a")])
        #expect(stage.director.claim?.topicID == "a")
    }

    // ② BOARDING ↔ HOLDING ↔ PAGING 사이에서는 그대로다(명령 없음).
    @Test func workingStatesKeepTheScene() {
        let (stage, script) = make()
        for status in [TopicStatus.boarding, .holding, .paging, .boarding, .paging] { stage.topicUpdated(topic("a", status: status), takeoff: false) }
        #expect(script.applied.count == 1)
        #expect(script.cancels("a") == 0)
    }

    // ③ 맡은 주제의 이륙에서 `finish` 한 번. 같은 주제의 이륙 표시를 다시 받아도 두 번째 `finish`는 없다.
    @Test func takeoffFinishesOnce() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("a", status: .departed), takeoff: true)
        stage.topicUpdated(topic("a", status: .departed), takeoff: true)
        #expect(script.applied.filter { $0 == .finish(topicID: "a") }.count == 1)
        #expect(script.takeoffs == ["a"])
        stage.settle(script)
        #expect(stage.director.claim == nil)
    }

    // ④ 맡은 주제가 이륙 없이 DELAYED·보관되면 취소되어 평소로(이륙 없음).
    @Test func delayedOrArchivedCancels() {
        for ended in [topic("a", status: .delayed), topic("a", status: .holding, archived: true)] {
            let (stage, script) = make()
            stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
            stage.topicUpdated(ended, takeoff: false)
            #expect(script.applied.last == .cancel(topicID: "a"))
            #expect(script.takeoffs.isEmpty)
            #expect(stage.director.claim == nil)
        }
    }

    // ⑤ 맡고 있는 동안 다른 주제의 시작·이륙은 장면을 만들지 않고 평소로 돌아온 뒤에도 나오지 않는다. 새 일은 다시 맡는다.
    @Test func overlappingTopicIsExcludedForThatJob() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("b", project: "proj_2", status: .boarding), takeoff: false)
        #expect(stage.director.exclusions["b"]?.endConfirmed == false)
        stage.topicUpdated(topic("a", status: .departed), takeoff: true)
        stage.settle(script)
        stage.topicUpdated(topic("b", project: "proj_2", status: .departed), takeoff: true)
        #expect(script.scenes("b") == 0)
        #expect(stage.director.exclusions["b"] == nil)
        stage.topicUpdated(topic("b", project: "proj_2", status: .boarding), takeoff: false)
        #expect(script.scenes("b") == 1)
    }

    // ⑤ 바쁜 동안에는 시작을 보지 못한 주제의 이륙도 장면을 만들지 않는다(기다렸다 나중에 보여 주지 않는다).
    @Test func unseenTakeoffWhileBusyMakesNoScene() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("c", status: .departed), takeoff: true)
        stage.topicUpdated(topic("a", status: .departed), takeoff: true)
        stage.settle(script)
        stage.step(dt: 0.1, reduceMotion: false)
        #expect(script.scenes("c") == 0)
        #expect(script.takeoffs == ["a"])
    }

    // ⑥ 평소 상태에서 시작을 보지 못한 주제의 이륙은 곧바로 이륙한다.
    @Test func unseenTakeoffWhileIdleStartsAndFinishes() {
        let (stage, script) = make()
        stage.topicUpdated(topic("c", status: .departed), takeoff: true)
        #expect(script.applied == [.startAndFinish(topicID: "c", title: "주제 c", flightCode: "HJ-c")])
        #expect(script.takeoffs == ["c"])
    }

    // ⑦ 목록을 새로 불러온 스냅샷은 장면을 만들지 않는다(진행 중인 주제가 있어도).
    @Test func snapshotNeverCreatesAScene() {
        let (stage, script) = make()
        stage.snapshot([topic("a", status: .boarding), topic("b", status: .holding), topic("c", status: .departed)])
        #expect(script.applied.isEmpty)
        #expect(stage.director.claim == nil)
    }

    // 취소 중(평소로 돌아가는 중)에도 장면은 바쁘다: 그때 시작한 주제는 제외된다.
    @Test func cancellingSceneIsStillBusy() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("a", status: .delayed), takeoff: false)
        stage.topicUpdated(topic("b", status: .boarding), takeoff: false)
        #expect(script.scenes("b") == 0)
        #expect(stage.director.exclusions["b"] != nil)
    }

    // ⑨ 프로젝트 삭제 성공 → 취소(이륙 없음). 다른 프로젝트의 삭제는 영향 없음. 그 프로젝트의 제외 기록은 지운다.
    @Test func projectDeletionReleases() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("b", project: "proj_2", status: .boarding), takeoff: false)
        stage.projectDeleted("proj_3")
        #expect(script.cancels("a") == 0)
        stage.projectDeleted("proj_2")
        #expect(stage.director.exclusions["b"] == nil)
        stage.projectDeleted("proj_1")
        #expect(script.applied.last == .cancel(topicID: "a"))
        #expect(script.takeoffs.isEmpty)
    }

    // ⑩ 스냅샷에 맡은 주제가 들어 있고 끝난 상태면 놓는다. 진행 중이면 유지. 제외 주제는 "끝남 확인"으로 표시한다.
    @Test func snapshotWithEndedTopicReleases() {
        for status in [TopicStatus.departed, .delayed] {
            let (stage, script) = make()
            stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
            stage.topicUpdated(topic("b", status: .holding), takeoff: false)
            stage.snapshot([topic("a", status: .boarding), topic("b", status: .holding)])
            #expect(script.cancels("a") == 0)
            stage.snapshot([topic("a", status: status), topic("b", status: status)])
            #expect(script.cancels("a") == 1)
            #expect(stage.director.exclusions["b"]?.endConfirmed == true)
        }
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.snapshot([topic("a", status: .boarding, archived: true)])
        #expect(script.cancels("a") == 1)
    }

    // ⑪ 목록에 없다는 것만으로는 놓지 않는다. 다시 연결할 때 확인할 주제는 목록에 없는 맡은·제외 주제뿐이다.
    @Test func absenceIsNeverAReason() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("b", project: "proj_2", status: .boarding), takeoff: false)
        stage.snapshot([topic("x", project: "proj_2", status: .departed)])
        stage.snapshot([])
        #expect(script.cancels("a") == 0)
        #expect(stage.director.exclusions["b"]?.endConfirmed == false)
        #expect(stage.topicsToVerify(listed: []) == ["a", "b"])
        #expect(stage.topicsToVerify(listed: ["a"]) == ["b"])
        #expect(stage.topicsToVerify(listed: ["a", "b"]).isEmpty)
    }

    // ⑪ 단건 조회 결과: 진행 중 → 유지, 실패 → 유지(다음에 다시 확인), 404 → 놓음, 끝난 상태 → 놓음.
    @Test func lookupResults() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.verified(topicID: "a", .found(topic("a", status: .paging)))
        stage.verified(topicID: "a", .failed)
        #expect(script.cancels("a") == 0)
        #expect(stage.topicsToVerify(listed: []) == ["a"])
        stage.verified(topicID: "a", .notFound)
        #expect(script.cancels("a") == 1)
        #expect(stage.director.exclusions["a"] == nil)

        let (other, otherScript) = make()
        other.topicUpdated(topic("a", status: .boarding), takeoff: false)
        other.verified(topicID: "a", .found(topic("a", status: .departed)))
        #expect(otherScript.cancels("a") == 1)
        #expect(otherScript.takeoffs.isEmpty)
    }

    // ⑪(제외) 끝남이 확인된 제외 주제: 늦게 온 같은 일의 이륙은 장면 없이 기록만 지우고, 새로 시작한 일은 다시 맡는다. 404면 곧바로 지운다.
    @Test func confirmedEndedExclusion() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("b", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("c", status: .boarding), takeoff: false)
        stage.verified(topicID: "b", .found(topic("b", status: .departed)))
        stage.verified(topicID: "c", .notFound)
        #expect(stage.director.exclusions["b"]?.endConfirmed == true)
        #expect(stage.director.exclusions["c"] == nil)
        #expect(stage.topicsToVerify(listed: []) == ["a"])
        stage.topicUpdated(topic("a", status: .departed), takeoff: true)
        stage.settle(script)
        stage.topicUpdated(topic("b", status: .departed), takeoff: true)
        #expect(script.scenes("b") == 0)
        #expect(stage.director.exclusions["b"] == nil)
        stage.topicUpdated(topic("b", status: .boarding), takeoff: false)
        #expect(script.scenes("b") == 1)
    }

    // 놓은 주제는 "끝남 확인"으로 남아 같은 일의 늦은 이륙이 곧바로 이륙을 만들지 않는다. 새 일은 다시 맡는다.
    @Test func releasedTopicDoesNotTakeOffLate() {
        let (stage, script) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("a", status: .delayed), takeoff: false)
        stage.settle(script)
        stage.topicUpdated(topic("a", status: .departed), takeoff: true)
        #expect(script.scenes("a") == 1)
        #expect(script.takeoffs.isEmpty)
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        #expect(script.scenes("a") == 2)
    }

    // ⑫ 이륙 신호를 받은 뒤(강도 하차 대기 중·이륙 중·새 기체 도착 중)에는 스냅샷·단건 조회·삭제·끝난 상태 이벤트 어느 것도 취소하지 않는다.
    @Test func receivedTakeoffIsNeverCancelled() {
        let (stage, script) = make()
        script.holdTakeoff = true
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("a", status: .departed), takeoff: true)
        #expect(script.takeoffs.isEmpty)
        stage.snapshot([topic("a", status: .departed)])
        stage.verified(topicID: "a", .found(topic("a", status: .departed)))
        stage.verified(topicID: "a", .notFound)
        stage.projectDeleted("proj_1")
        stage.topicUpdated(topic("a", status: .delayed), takeoff: false)
        #expect(stage.topicsToVerify(listed: []).isEmpty)
        #expect(script.cancels("a") == 0)
        script.holdTakeoff = false
        stage.step(dt: 0.1, reduceMotion: false)
        #expect(script.takeoffs == ["a"])
        // 이륙 중에도 같은 것이 와도 끊기지 않는다.
        stage.snapshot([topic("a", status: .departed)])
        stage.projectDeleted("proj_1")
        #expect(script.cancels("a") == 0)
        stage.settle(script)
        #expect(script.takeoffs == ["a"])
    }

    // "끝남 확인" 기록은 상한이 있다(진행 중인 제외는 지우지 않는다).
    @Test func confirmedEndRecordsAreBounded() {
        let (stage, _) = make()
        stage.topicUpdated(topic("a", status: .boarding), takeoff: false)
        stage.topicUpdated(topic("live", status: .boarding), takeoff: false)
        for index in 0..<(RunwayDirector.confirmedEndLimit + 5) {
            stage.topicUpdated(topic("t\(index)", status: .boarding), takeoff: false)
            stage.topicUpdated(topic("t\(index)", status: .delayed), takeoff: false)
        }
        #expect(stage.director.exclusions.values.filter(\.endConfirmed).count == RunwayDirector.confirmedEndLimit)
        #expect(stage.director.exclusions["live"]?.endConfirmed == false)
        #expect(stage.director.exclusions["t0"] == nil)
    }
}

// MARK: 모델 시험(모의 서버, 가짜 장면 계산)

@Suite(.serialized) @MainActor struct RunwayDirectorModelTests {
    // ③ 같은 이벤트 id 재생은 무시, ⑦ 처음 불러온 스냅샷(진행 중인 topic_a 포함)은 장면을 만들지 않는다.
    @Test func replayAndSnapshotMakeNoExtraScene() async {
        let h = await RunwayHarness.make()
        defer { h.terminal.cleanup() }
        #expect(h.script.applied.isEmpty)
        await h.emit("e1-1", "topic_q", no: 11, status: "BOARDING", from: "DEPARTED")
        await h.emit("e1-2", "topic_q", no: 11, status: "DEPARTED", from: "BOARDING", takeoff: true)
        await h.emit("e1-2", "topic_q", no: 11, status: "DEPARTED", from: "BOARDING", takeoff: true, wait: false)
        await h.flush("e1-3")
        #expect(h.script.scenes("topic_q") == 1)
        #expect(h.script.applied.filter { $0 == .finish(topicID: "topic_q") }.count == 1)
        #expect(h.model.takeoff.todayCount == 4)
    }

    // ⑧ A를 맡은 동안 B가 시작 → A 이륙 → 평소 → B 이륙: B의 장면 0, TODAY는 A·B 각 1 증가. 그 뒤 B의 새 일은 맡는다. A·B는 다른 프로젝트.
    @Test func overlapAcrossProjects() async {
        let h = await RunwayHarness.make()
        defer { h.terminal.cleanup() }
        let today = h.model.takeoff.todayCount
        await h.emit("e1-1", "topic_a1", project: "proj_a", no: 21, status: "BOARDING", from: "DEPARTED")
        await h.emit("e1-2", "topic_b1", project: "proj_b", no: 22, status: "BOARDING", from: "DEPARTED")
        await h.emit("e1-3", "topic_a1", project: "proj_a", no: 21, status: "DEPARTED", from: "BOARDING", takeoff: true)
        h.stage.settle(h.script)
        await h.emit("e1-4", "topic_b1", project: "proj_b", no: 22, status: "DEPARTED", from: "BOARDING", takeoff: true)
        #expect(h.script.scenes("topic_a1") == 1)
        #expect(h.script.scenes("topic_b1") == 0)
        #expect(h.script.takeoffs == ["topic_a1"])
        #expect(h.model.takeoff.todayCount == today + 2)
        await h.emit("e1-5", "topic_b1", project: "proj_b", no: 22, status: "HOLDING", from: "DEPARTED")
        #expect(h.script.scenes("topic_b1") == 1)
    }

    // ⑨ 맡은 주제의 프로젝트 삭제 성공 → 취소(이륙·TODAY 증가 없음). 409 거절 → 장면 유지.
    @Test func projectDeleteSuccessReleasesAndConflictKeeps() async {
        let h = await RunwayHarness.make {
            $0.plugin("DELETE", "/projects/proj_b", .error(409, code: "project_busy", message: "진행 중"))
            $0.plugin("DELETE", "/projects/proj_c", .ok(#"{"id":"proj_c","deleted":true}"#))
        }
        defer { h.terminal.cleanup() }
        let today = h.model.takeoff.todayCount
        await h.emit("e1-1", "topic_b1", project: "proj_b", no: 31, status: "BOARDING", from: "DEPARTED")
        #expect(await h.model.deleteProject(id: "proj_b") == false)
        #expect(h.script.cancels("topic_b1") == 0)
        h.server.plugin("DELETE", "/projects/proj_b", .ok(#"{"id":"proj_b","deleted":true}"#))
        #expect(await h.model.deleteProject(id: "proj_b") == true)
        #expect(h.script.cancels("topic_b1") == 1)
        #expect(h.script.takeoffs.isEmpty)
        #expect(h.model.takeoff.todayCount == today)
    }

    // ⑩ 이륙 이벤트 없이 다시 연결한 뒤의 스냅샷에 맡은 주제가 들어 있고 끝난 상태 → 취소(이륙·TODAY 증가 없음). 진행 중이면 유지.
    @Test func reconnectSnapshotReleasesEndedTopic() async {
        let h = await RunwayHarness.make()
        defer { h.terminal.cleanup() }
        await h.emit("e1-1", "topic_a", no: 1, status: "HOLDING", from: "BOARDING")
        #expect(h.script.scenes("topic_a") == 1)
        // 다시 연결 1: 목록에서 여전히 진행 중 → 유지, 단건 조회 없음.
        await h.reconnect(expire: true)
        #expect(h.script.cancels("topic_a") == 0)
        // 다시 연결 2: 목록에서 DEPARTED(보관) → 취소.
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
            [RunwayHarness.topicJSON("topic_a", no: 1, status: "DEPARTED"), RunwayHarness.topicJSON("topic_b", no: 2, status: "DEPARTED")],
            counts: Fixture.counts)))
        await h.reconnect(expire: true)
        let script = h.script
        #expect(await waitUntil { script.cancels("topic_a") == 1 })
        #expect(h.script.takeoffs.isEmpty)
        #expect(h.lookups("topic_a") == 0)
        #expect(h.model.takeoff.todayCount == 3)    // 서버 요약 값 그대로(이륙으로 세지 않음)
    }

    // ⑪ 목록에 없는 것만으로는 놓지 않는다: 프로젝트·필터 전환에서는 단건 조회 0회. 다시 연결하면 정확히 1회씩:
    // 실패 → 유지하고 다음 다시 연결 때 다시 1회, 진행 중 → 유지, 404 → 취소(이륙·TODAY 없음). 제외 주제도 같다.
    @Test func absenceTriggersOneLookupPerReconnect() async {
        let h = await RunwayHarness.make {
            $0.plugin("GET", "/topics/topic_m", .failure(.notConnectedToInternet))
            $0.plugin("GET", "/topics/topic_n", .failure(.notConnectedToInternet))
            $0.plugin("GET", "/projects/proj_m/topics", .ok(Fixture.page([], counts: Fixture.counts)))
        }
        defer { h.terminal.cleanup() }
        let model = h.model
        let script = h.script
        await h.emit("e1-1", "topic_m", project: "proj_m", no: 41, status: "BOARDING", from: "DEPARTED")
        await h.emit("e1-2", "topic_n", project: "proj_m", no: 42, status: "BOARDING", from: "DEPARTED")
        #expect(h.script.scenes("topic_m") == 1)
        #expect(h.stage.director.exclusions["topic_n"] != nil)
        // 프로젝트 전환·필터 전환: 스냅샷에 없지만 그대로, 단건 조회 없음.
        model.selectProject("proj_b")
        _ = await waitUntil { model.topics.hasLoadedInitialPage && model.topics.items.contains { $0.id == "topic_z" } }
        model.setFilter(.active)
        _ = await waitUntil { model.topics.hasLoadedInitialPage }
        #expect(h.lookups("topic_m") == 0 && h.lookups("topic_n") == 0)
        #expect(h.script.cancels("topic_m") == 0)
        #expect(h.stage.director.exclusions["topic_n"]?.endConfirmed == false)
        // 다시 연결 1: 조회 실패 → 유지.
        await h.reconnect(expire: true)
        #expect(await waitUntil { h.lookups("topic_m") == 1 && h.lookups("topic_n") == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(h.script.cancels("topic_m") == 0)
        #expect(h.stage.director.exclusions["topic_n"]?.endConfirmed == false)
        // 다시 연결 2: topic_m은 여전히 진행 중, topic_n은 404.
        h.server.plugin("GET", "/topics/topic_m", .ok(RunwayHarness.topicJSON("topic_m", project: "proj_m", no: 41, status: "PAGING")))
        h.server.plugin("GET", "/topics/topic_n", .error(404, code: "topic_not_found", message: "없음"))
        await h.reconnect(expire: true)
        #expect(await waitUntil { h.lookups("topic_m") == 2 && h.lookups("topic_n") == 2 })
        #expect(await waitUntil { h.stage.director.exclusions["topic_n"] == nil })
        #expect(h.script.cancels("topic_m") == 0)
        // 다시 연결 3: topic_m 404 → 취소, 이륙·TODAY 없음.
        let today = model.takeoff.todayCount
        h.server.plugin("GET", "/topics/topic_m", .error(404, code: "topic_not_found", message: "없음"))
        await h.reconnect(expire: true)
        #expect(await waitUntil { script.cancels("topic_m") == 1 })
        #expect(h.lookups("topic_m") == 3 && h.lookups("topic_n") == 2)
        #expect(h.script.takeoffs.isEmpty)
        #expect(model.takeoff.todayCount == today)
    }

    // ⑪(제외, G2-R8-01) B가 제외된 채 다시 연결 → 단건 조회 DEPARTED → B의 이륙 이벤트가 뒤늦게 옴 → 장면 0, 펫 알림 1. 그 뒤 B의 새 시작은 맡는다.
    @Test func excludedTopicConfirmedEndedThenLateTakeoff() async {
        let h = await RunwayHarness.make {
            $0.plugin("GET", "/topics/topic_y", .ok(RunwayHarness.topicJSON("topic_y", project: "proj_y", no: 52, status: "DEPARTED")))
        }
        defer { h.terminal.cleanup() }
        await h.emit("e1-1", "topic_x", project: "proj_x", no: 51, status: "BOARDING", from: "DEPARTED")
        await h.emit("e1-2", "topic_y", project: "proj_y", no: 52, status: "BOARDING", from: "DEPARTED")
        await h.reconnect()
        let stage = h.stage
        #expect(await waitUntil { stage.director.exclusions["topic_y"]?.endConfirmed == true })
        #expect(h.lookups("topic_y") == 1)
        let noticesBefore = h.model.takeoff.lastNotice?.id ?? 0
        await h.emit("e1-3", "topic_x", project: "proj_x", no: 51, status: "DEPARTED", from: "BOARDING", takeoff: true)
        h.stage.settle(h.script)
        await h.emit("e1-4", "topic_y", project: "proj_y", no: 52, status: "DEPARTED", from: "BOARDING", takeoff: true)
        #expect(h.script.scenes("topic_y") == 0)
        #expect(h.model.takeoff.lastNotice?.topicID == "topic_y")
        #expect(h.model.takeoff.lastNotice?.id == noticesBefore + 2)
        await h.emit("e1-5", "topic_y", project: "proj_y", no: 52, status: "BOARDING", from: "DEPARTED")
        #expect(h.script.scenes("topic_y") == 1)
    }

    // ⑫ 강도 하차를 기다리는 중에 이륙 신호를 받음 → DEPARTED 스냅샷·단건 조회·삭제 성공이 와도 취소되지 않음 → 전원 하차 뒤 이륙 정확히 1회.
    @Test func receivedTakeoffSurvivesReleasePaths() async {
        let h = await RunwayHarness.make {
            $0.plugin("DELETE", "/projects/proj_a", .ok(#"{"id":"proj_a","deleted":true}"#))
        }
        defer { h.terminal.cleanup() }
        h.script.holdTakeoff = true
        await h.emit("e1-1", "topic_a", no: 1, status: "HOLDING", from: "BOARDING")
        await h.emit("e1-2", "topic_a", no: 1, status: "DEPARTED", from: "HOLDING", takeoff: true)
        #expect(h.script.takeoffs.isEmpty)
        h.server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
            [RunwayHarness.topicJSON("topic_a", no: 1, status: "DEPARTED")], counts: Fixture.counts)))
        await h.reconnect(expire: true)
        #expect(h.model.topics.items.first { $0.id == "topic_a" }?.status == .departed)
        #expect(await h.model.deleteProject(id: "proj_a"))
        #expect(h.script.cancels("topic_a") == 0)
        #expect(h.lookups("topic_a") == 0)
        h.script.holdTakeoff = false
        h.stage.step(dt: 0.1, reduceMotion: false)
        #expect(h.script.takeoffs == ["topic_a"])
        h.stage.settle(h.script)
        #expect(h.script.takeoffs == ["topic_a"])
        #expect(h.script.cancels("topic_a") == 0)
    }
}

// MARK: 오늘 토큰 값의 읽는 시점(2차 REQ-HV11-19 AC-04의 모델 쪽)

/// 모델이 부른 것을 기록하는 토큰 값 대역.
@MainActor
final class RecordingBeltUsage: BeltUsageProviding {
    private(set) var selected: [String?] = []
    private(set) var finished: [String] = []
    var todayTokens: Int? { nil }
    func selectProject(_ projectID: String?) { selected.append(projectID) }
    func deliveryFinished(projectID: String) { finished.append(projectID) }
}

@Suite(.serialized) @MainActor struct BeltUsageWiringTests {
    // 프로젝트를 고를 때마다 한 번 알리고, 고른 프로젝트의 전달 완료 이벤트만 알린다(다른 프로젝트의 완료는 알리지 않는다).
    @Test func modelTellsTheUsageStoreWhenToRead() async {
        let usage = RecordingBeltUsage()
        let h = await RunwayHarness.make(configure: { $0.beltUsage = usage })
        defer { h.terminal.cleanup() }
        #expect(usage.selected == ["proj_a"])
        let model = h.model
        model.selectProject("proj_b")
        _ = await waitUntil { model.topics.items.contains { $0.id == "topic_z" } }
        model.selectProject("proj_b")
        #expect(usage.selected == ["proj_a", "proj_b"])
        let delivery = Fixture.delivery("dlv_z1", message: "msg_z1", profile: "nova", state: "done", reply: "msg_z1")
        let completedZ = #"{"topic_id":"topic_z","message":\#(Fixture.message("msg_z1", topic: "topic_z", seq: 1, profile: "nova", text: "끝", delivery: "dlv_z1")),"delivery":\#(delivery)}"#
        let completedA = #"{"topic_id":"topic_a","message":\#(Fixture.message("msg_a9", topic: "topic_a", seq: 9, text: "끝", delivery: "dlv_a9")),"delivery":\#(Fixture.delivery("dlv_a9", message: "msg_a9", state: "done", reply: "msg_a9"))}"#
        h.server.emit("message.completed", id: "e1-1", data: completedA)
        h.server.emit("message.completed", id: "e1-2", data: completedZ)
        #expect(await waitUntil { usage.finished == ["proj_b"] })
        await h.flush("e1-3")
        #expect(usage.finished == ["proj_b"])
    }
}

@Suite(.serialized) @MainActor struct BeltUsageStoreWiringTests {
    // 모델의 기본 토큰 값은 실제 `BeltUsageStore`이고 읽기는 그때의 연결로 `GET /projects/{id}/usage`를 부른다.
    // 프로젝트를 고를 때 1회 읽고 `total_tokens`가 `todayTokens`에 들어간다. 연결이 바뀐 뒤에도(새 세션) 다시 고르면 새 연결로 읽는다.
    @Test func selectingAProjectReadsTodayTokensThroughTheCurrentConnection() async {
        let h = await RunwayHarness.make {
            $0.plugin("GET", "/projects/proj_a/usage", .ok(#"{"project_id":"proj_a","since":"2026-01-01T00:00:00Z","total_tokens":420000,"turns":3}"#))
            $0.plugin("GET", "/projects/proj_b/usage", .ok(#"{"project_id":"proj_b","since":"2026-01-01T00:00:00Z","total_tokens":1200000,"turns":9}"#))
        }
        defer { h.terminal.cleanup() }
        let model = h.model
        #expect(model.beltUsage is BeltUsageStore)
        #expect(await waitUntil { model.beltUsage.todayTokens == 420_000 })
        let first = h.server.sent("GET", "/projects/proj_a/usage")
        #expect(first.count == 1)
        #expect(first.first?.query["since"]?.isEmpty == false)

        model.selectProject("proj_b")
        #expect(await waitUntil { model.beltUsage.todayTokens == 1_200_000 })
        #expect(h.server.sent("GET", "/projects/proj_b/usage").count == 1)

        // 새 세션(연결이 바뀜): 첫 프로젝트를 다시 고르면 새 연결로 한 번 더 읽는다.
        await model.connectAndLoad()
        #expect(await waitUntil { model.selectedProjectID == "proj_a" && h.server.sent("GET", "/projects/proj_a/usage").count == 2 })
        #expect(await waitUntil { model.beltUsage.todayTokens == 420_000 })
    }
}
