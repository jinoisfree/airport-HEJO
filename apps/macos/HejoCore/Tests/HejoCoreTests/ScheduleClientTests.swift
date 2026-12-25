import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: docs/api-contract.md 1.1절 예약 경로와 6절 **예약**(앱이 Hermes 경로를 쓰는 규칙),
// docs/changes/3997026e-896a-4f57-8cc1-223e15a7888d/handoff.md 4.2절·7절 T1.
// 오류 글은 Hermes `web_routers/cron.py`·`web_server_cron.py`·`web_server_dashboard.py`(v1.0.2와 v1.0.6이 같다)의 것이다.

/// 요청을 그대로 기록하고 정해 둔 응답을 주는 가짜 전송. 제한 시간까지 본다.
final class ScheduleFakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let responder: @Sendable (URLRequest) throws -> HTTPResponse

    init(_ responder: @escaping @Sendable (URLRequest) throws -> HTTPResponse) { self.responder = responder }

    convenience init(status: Int = 200, json: String) {
        self.init { _ in HTTPResponse(status: status, body: Data(json.utf8)) }
    }

    /// 계약 예시의 응답을 준다.
    convenience init(_ example: Example) throws {
        let body = try JSONEncoder().encode(example.response)
        self.init { _ in HTTPResponse(status: example.status, body: body) }
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        lock.withLock { recorded.append(request) }
        return try responder(request)
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }

    /// 요청이 하나뿐이고 예시의 메서드·경로·쿼리·본문과 같은지 본다.
    func expectOnlyRequest(matches example: Example) throws {
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.httpMethod == example.method, "\(example.name)")
        #expect(request.url?.path == example.path, "\(example.name)")
        #expect(request.queryPairs == example.query, "\(example.name)")
        #expect(request.jsonBody == example.body, "\(example.name)")
    }
}

extension URLRequest {
    fileprivate var queryPairs: [String: String] {
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
    fileprivate var jsonBody: JSONValue? { httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) } }
}

private let jobID = "a1b2c3d4e5f6"

private func scheduleClient(_ transport: ScheduleFakeTransport) -> ScheduleClient {
    ScheduleClient(hermes: HermesClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: transport))
}

private func instant(_ text: String) throws -> Date { try #require(Timestamp.date(from: text)) }

/// 예약 한 건을 돌려주는 응답. `extra`는 앞에 쉼표를 붙인 나머지 칸이다.
private func jobJSON(id: String = jobID, profile: String = "atlas", _ extra: String = "") -> String {
    #"{"id":"\#(id)","profile":"\#(profile)","name":"이름","schedule":{"kind":"cron","expr":"0 9 * * *","display":"0 9 * * *"}\#(extra)}"#
}

private typealias ScheduleCall = @Sendable (ScheduleClient) async throws -> Void

/// 예약 하나를 바꾸거나 실행하는 호출 전부.
private let writes: [(name: String, call: ScheduleCall)] = [
    ("create", { _ = try await $0.create(profile: "atlas", fields: [.schedule: "0 9 * * *"], pausedReason: "HEJO app:1") }),
    ("update", { _ = try await $0.update(profile: "atlas", jobID: jobID, changes: [.name: "새 이름"]) }),
    ("pause", { _ = try await $0.pause(profile: "atlas", jobID: jobID) }),
    ("resume", { _ = try await $0.resume(profile: "atlas", jobID: jobID) }),
    ("trigger", { try await $0.trigger(profile: "atlas", jobID: jobID) }),
    ("cancel", { _ = try await $0.cancel(profile: "atlas", jobID: jobID) }),
    ("delete", { try await $0.delete(profile: "atlas", jobID: jobID) }),
]
private let reads: [(name: String, call: ScheduleCall)] = [
    ("jobs", { _ = try await $0.jobs(profile: "atlas") }),
    ("runs", { _ = try await $0.runs(profile: "atlas", jobID: jobID, limit: 20) }),
    ("targets", { _ = try await $0.targets(profile: "atlas") }),
    ("blueprints", { _ = try await $0.blueprints(profile: "atlas") }),
]

@Suite("예약 통신: 계약 예시")
struct ScheduleClientExampleTests {
    @Test("목록 예시를 보내고 읽는다")
    func jobs() async throws {
        let example = try ExampleFiles.load("hermes", "cron-jobs-ok.json")
        let transport = try ScheduleFakeTransport(example)
        let jobs = try await scheduleClient(transport).jobs(profile: "atlas")
        try transport.expectOnlyRequest(matches: example)

        var news = ScheduleJob(
            id: jobID, profile: "atlas", name: "아침 뉴스 정리", prompt: "어제 나온 AI 소식을 세 줄로 정리해 줘",
            timing: ScheduleTiming(kind: .cron, expr: "0 9 * * *", display: "0 9 * * *"))
        news.skills = ["news"]
        news.contextFrom = ["self"]
        news.repeatCompleted = 4
        news.createdAt = try instant("2026-01-01T00:00:00Z")
        news.nextRunAt = try instant("2026-01-03T00:00:00Z")
        news.lastRunAt = try instant("2026-01-02T00:01:10Z")
        news.lastStatus = "ok"
        news.timezone = "Asia/Seoul"
        news.graceMinutes = 60
        news.catchUp = true
        news.heartbeatAge = 12.5
        news.latest = ScheduleExecution(
            id: "exec_example_2", source: "scheduler", status: "completed", claimedAt: try instant("2026-01-02T00:00:02Z"),
            startedAt: try instant("2026-01-02T00:00:03Z"), finishedAt: try instant("2026-01-02T00:01:10Z"),
            scheduledInstant: try instant("2026-01-02T00:00:00Z"), deliveryOutcome: "suppressed")
        #expect(jobs.count == 2)
        #expect(jobs.first == news)

        let check = try #require(jobs.last)
        #expect(check.timing == ScheduleTiming(kind: .interval, minutes: 30, display: "every 30m"))
        #expect(check.monitorURL == "https://example.com/status")
        #expect(check.enabledToolsets == ["web"])
        #expect(check.deliver == "telegram" && check.failureDeliver == "local")
        #expect(check.attachToSession && check.reasoningEffort == "low")
        #expect(check.latest?.status == "failed" && check.latest?.error == "provider timeout")
        #expect(check.live?.id == "exec_example_5" && check.live?.status == "running" && check.live?.finishedAt == nil)
    }

    @Test("실행 기록 예시를 보내고 읽는다: 세션이 있는 실행과 놓친 실행")
    func runs() async throws {
        let example = try ExampleFiles.load("hermes", "cron-runs-ok.json")
        let transport = try ScheduleFakeTransport(example)
        let runs = try await scheduleClient(transport).runs(profile: "atlas", jobID: jobID, limit: 20)
        try transport.expectOnlyRequest(matches: example)

        var done = ScheduleRun(
            id: "cron_example_session_2", source: "cron", title: "아침 뉴스 정리", preview: "어제 나온 뉴스를 세 줄로 정리해 줘",
            startedAt: Date(timeIntervalSince1970: 1767312003.2))
        done.endedAt = Date(timeIntervalSince1970: 1767312070.4)
        done.executionID = "exec_example_2"
        done.outcome = "completed"
        done.deliveryOutcome = "suppressed"
        var missed = ScheduleRun(
            id: "cron_output:a1b2c3d4e5f6:exec:0", source: "cron_output", title: "MISSED · skipped, catch-up off",
            startedAt: Date(timeIntervalSince1970: 1767225600))
        missed.endedAt = missed.startedAt
        #expect(runs == [done, missed])
    }

    @Test("실행의 답 예시: 그 세션의 마지막 답만 읽는다")
    func answer() async throws {
        let example = try ExampleFiles.load("hermes", "cron-run-answer-ok.json")
        let transport = try ScheduleFakeTransport(example)
        #expect(try await scheduleClient(transport).answer(profile: "atlas", runID: "cron_example_session_2")
            == "어제 소식 세 가지입니다.\n1. 예시 소식")
        try transport.expectOnlyRequest(matches: example)

        let none = ScheduleFakeTransport(json: #"{"profile":"atlas","messages":[{"role":"user","content":"할 일"},{"role":"assistant","content":null}]}"#)
        #expect(try await scheduleClient(none).answer(profile: "atlas", runID: "s1") == nil)
        let failed = ScheduleFakeTransport(json: #"{"messages":[{"role":"assistant","content":"찾아볼게요"},{"role":"assistant","content":"This turn did not complete.","display_kind":"failed_turn"}]}"#)
        #expect(try await scheduleClient(failed).answer(profile: "atlas", runID: "s1") == nil, "실패를 닫은 안내문은 답이 아니다")
        for (content, shown) in [(#"[CRON_FAILURE]\n메일을 열지 못했어요"#, "메일을 열지 못했어요"), ("[CRON_FAILURE]", nil), ("[SILENT]", nil)] {
            let marked = ScheduleFakeTransport(json: #"{"messages":[{"role":"assistant","content":"\#(content)"}]}"#)
            #expect(try await scheduleClient(marked).answer(profile: "atlas", runID: "s1") == shown, "직원이 남긴 표시: \(content)")
        }
        let other = ScheduleFakeTransport(json: #"{"profile":"beta","messages":[{"role":"assistant","content":"남의 답"}]}"#)
        await #expect(throws: ScheduleError.profileMismatch) { try await scheduleClient(other).answer(profile: "atlas", runID: "s1") }
    }

    @Test("예약 실패 표식은 첫 줄에만 떼고 나머지 줄바꿈을 보존한다", arguments: [#"\r\n"#, #"\r"#])
    func failureMarkerWithCarriageReturn(newline: String) async throws {
        let transport = ScheduleFakeTransport(json: #"{"messages":[{"role":"assistant","content":"[CRON_FAILURE]\#(newline)첫째\r\n둘째"}]}"#)
        #expect(try await scheduleClient(transport).answer(profile: "atlas", runID: "s1") == "첫째\r\n둘째")
    }

    @Test("만들기 예시: 언제나 멈춘 채, 이유와 함께 보낸다")
    func create() async throws {
        let example = try ExampleFiles.load("hermes", "cron-create-ok.json")
        let transport = try ScheduleFakeTransport(example)
        let job = try await scheduleClient(transport).create(
            profile: "atlas", fields: Self.draft(schedule: "0 9 * * *"), pausedReason: "HEJO app:draft_example_1")
        try transport.expectOnlyRequest(matches: example)
        #expect(job.id == jobID && !job.enabled && job.state == "paused" && job.nextRunAt == nil)
        #expect(job.pausedReason == "HEJO app:draft_example_1")
        #expect(job.pausedAt == (try instant("2026-01-01T00:00:00Z")))
    }

    @Test("저장은 됐지만 등록을 확인하지 못한 424는 예약 번호와 함께 구별한다")
    func createSaved() async throws {
        let example = try ExampleFiles.load("hermes", "cron-create-saved-424.json")
        let transport = try ScheduleFakeTransport(example)
        await #expect(throws: ScheduleError.savedNotRegistered(jobID: jobID)) {
            _ = try await scheduleClient(transport).create(
                profile: "atlas", fields: Self.draft(schedule: "0 9 * * *"), pausedReason: "HEJO app:draft_example_1")
        }
        try transport.expectOnlyRequest(matches: example)
    }

    @Test("잘못된 일정의 400은 Hermes의 글을 그대로 올린다")
    func createInvalid() async throws {
        let example = try ExampleFiles.load("hermes", "cron-create-invalid-400.json")
        let transport = try ScheduleFakeTransport(example)
        await #expect(throws: HejoError.http(
            status: 400, ServerMessage(message: "Invalid cron expression '99 9 * * *': minute out of range"))
        ) {
            _ = try await scheduleClient(transport).create(
                profile: "atlas", fields: Self.draft(schedule: "99 9 * * *"), pausedReason: "HEJO app:draft_example_1")
        }
        try transport.expectOnlyRequest(matches: example)
    }

    @Test("고치기 예시: 바꾼 칸만 `updates`에 넣는다")
    func update() async throws {
        let example = try ExampleFiles.load("hermes", "cron-update-ok.json")
        let transport = try ScheduleFakeTransport(example)
        let job = try await scheduleClient(transport).update(
            profile: "atlas", jobID: jobID, changes: [.reasoningEffort: "low", .failureDeliver: "local"])
        try transport.expectOnlyRequest(matches: example)
        #expect(job.reasoningEffort == "low" && job.failureDeliver == "local" && job.latest == nil)
    }

    @Test("켜기, 중지, 지우기 예시는 본문 없이 보낸다")
    func actions() async throws {
        let resumed = try ExampleFiles.load("hermes", "cron-resume-ok.json")
        var transport = try ScheduleFakeTransport(resumed)
        #expect(try await scheduleClient(transport).resume(profile: "atlas", jobID: jobID).enabled)
        try transport.expectOnlyRequest(matches: resumed)

        let cancelled = try ExampleFiles.load("hermes", "cron-cancel-ok.json")
        transport = try ScheduleFakeTransport(cancelled)
        #expect(try await scheduleClient(transport).cancel(profile: "atlas", jobID: jobID)
            == ScheduleCancel(cancelled: true, executionID: "exec_example_5"))
        try transport.expectOnlyRequest(matches: cancelled)

        let deleted = try ExampleFiles.load("hermes", "cron-delete-ok.json")
        transport = try ScheduleFakeTransport(deleted)
        try await scheduleClient(transport).delete(profile: "atlas", jobID: jobID)
        try transport.expectOnlyRequest(matches: deleted)
    }

    @Test("이미 실행 중인 409는 충돌로, 지워진 예약은 `jobGone`으로, 경로가 없으면 `unavailable`로 올린다")
    func refusals() async throws {
        let busy = try ExampleFiles.load("hermes", "cron-trigger-busy-409.json")
        var transport = try ScheduleFakeTransport(busy)
        await #expect(throws: HejoError.conflict(
            .other, ServerMessage(message: "Job is already running or was claimed by another scheduler"))
        ) { try await scheduleClient(transport).trigger(profile: "atlas", jobID: jobID) }
        try transport.expectOnlyRequest(matches: busy)

        let gone = try ExampleFiles.load("hermes", "cron-job-gone-404.json")
        transport = try ScheduleFakeTransport(gone)
        await #expect(throws: ScheduleError.jobGone) {
            _ = try await scheduleClient(transport).pause(profile: "atlas", jobID: jobID)
        }
        try transport.expectOnlyRequest(matches: gone)

        let missing = try ExampleFiles.load("hermes", "cron-jobs-404.json")
        transport = try ScheduleFakeTransport(missing)
        await #expect(throws: ScheduleError.unavailable) { _ = try await scheduleClient(transport).jobs(profile: "atlas") }
        try transport.expectOnlyRequest(matches: missing)
    }

    @Test("받을 곳과 견본 예시를 보내고 읽는다")
    func targetsAndBlueprints() async throws {
        let targets = try ExampleFiles.load("hermes", "cron-targets-ok.json")
        var transport = try ScheduleFakeTransport(targets)
        #expect(try await scheduleClient(transport).targets(profile: "atlas") == [
            DeliveryTarget(id: "local", name: "Local (save only)", ready: true),
            DeliveryTarget(id: "telegram", name: "Telegram", ready: false),
        ])
        try transport.expectOnlyRequest(matches: targets)

        let blueprints = try ExampleFiles.load("hermes", "cron-blueprints-ok.json")
        transport = try ScheduleFakeTransport(blueprints)
        #expect(try await scheduleClient(transport).blueprints(profile: "atlas") == [
            ScheduleBlueprint(
                key: "morning-brief", title: "Morning brief", summary: "A short daily brief.", category: "daily",
                fields: [.init(name: "time", type: "time", label: "Time", defaultValue: "08:00")], scheduleHuman: "every day",
                prefill: .init(name: "Morning brief", prompt: "Write a short brief.", schedule: "0 8 * * *")),
        ])
        try transport.expectOnlyRequest(matches: blueprints)
    }

    private static func draft(schedule: String) -> ScheduleChanges {
        [
            .name: "아침 뉴스 정리", .prompt: "어제 나온 AI 소식을 세 줄로 정리해 줘", .schedule: .string(schedule),
            .timezone: "Asia/Seoul", .deliver: "local",
        ]
    }
}

@Suite("예약 통신: 규칙과 실패")
struct ScheduleClientRuleTests {
    @Test("모든 요청에 직원을 쿼리로 넣고, 비어 있으면 보내지 않는다")
    func profileIsAlwaysAQuery() async throws {
        for (name, call) in reads + writes {
            let transport = ScheduleFakeTransport(status: 500, json: "{}")
            await #expect(throws: HejoError.self, "\(name)") { try await call(scheduleClient(transport)) }
            #expect(transport.requests.first?.queryPairs["profile"] == "atlas", "\(name)")
        }
        let transport = ScheduleFakeTransport(json: "[]")
        await #expect(throws: HejoError.self) { _ = try await scheduleClient(transport).jobs(profile: "") }
        await #expect(throws: HejoError.self) { try await scheduleClient(transport).delete(profile: "", jobID: jobID) }
        #expect(transport.requests.isEmpty)
    }

    @Test("다른 직원의 예약은 목록에서 빼고, 한 건이면 받은 값을 쓰지 않는다")
    func otherProfilesAreRefused() async throws {
        let mixed = ScheduleFakeTransport(json: "[\(jobJSON(id: "b1", profile: "beta")),\(jobJSON(id: "a1"))]")
        #expect(try await scheduleClient(mixed).jobs(profile: "atlas").map(\.id) == ["a1"])

        for (name, call) in writes where name != "delete" {
            let other = ScheduleFakeTransport(json: jobJSON(profile: "beta", #","cancelled":true"#))
            await #expect(throws: ScheduleError.profileMismatch, "\(name)") { try await call(scheduleClient(other)) }
        }
        // 세션이 없는 행에는 직원이 없다. 같은 응답의 다른 행이 남의 것이면 그 행도 남의 것이다.
        let runs = ScheduleFakeTransport(json: """
            {"runs":[{"id":"s1","source":"cron","profile":"beta"},{"id":"cron_output:x:latest","source":"cron_output"}],"limit":20}
            """)
        await #expect(throws: ScheduleError.profileMismatch) {
            _ = try await scheduleClient(runs).runs(profile: "atlas", jobID: jobID, limit: 20)
        }
    }

    @Test("404를 넷으로 가른다: 경로 없음, 예약 없음, 없는 직원, 그 밖")
    func notFoundKinds() async throws {
        for text in ["Not Found", "No such API endpoint: /api/cron/jobs"] {
            let transport = ScheduleFakeTransport(status: 404, json: #"{"detail":"\#(text)"}"#)
            await #expect(throws: ScheduleError.unavailable, "\(text)") {
                _ = try await scheduleClient(transport).jobs(profile: "atlas")
            }
        }
        // 없는 경로로 보낸 쓰기는 웹앱의 GET 경로에 걸려 405가 된다.
        let method = ScheduleFakeTransport(status: 405, json: #"{"detail":"Method Not Allowed"}"#)
        await #expect(throws: ScheduleError.unavailable) { try await writes[0].call(scheduleClient(method)) }

        for (name, call) in writes {
            let gone = ScheduleFakeTransport(status: 404, json: #"{"detail":"Job not found"}"#)
            await #expect(throws: ScheduleError.jobGone, "\(name)") { try await call(scheduleClient(gone)) }
        }
        for (name, call) in reads + writes {
            let ghost = ScheduleFakeTransport(status: 404, json: #"{"detail":"Profile 'atlas' does not exist."}"#)
            await #expect(
                throws: HejoError.http(status: 404, ServerMessage(message: "Profile 'atlas' does not exist.")), "\(name)"
            ) { try await call(scheduleClient(ghost)) }
        }
        let bare = ScheduleFakeTransport(status: 404, json: "")
        await #expect(throws: HejoError.http(status: 404, ServerMessage())) {
            _ = try await scheduleClient(bare).jobs(profile: "atlas")
        }
    }

    @Test("503, 시간 초과, 취소를 구별해 올리고 어느 쓰기도 다시 보내지 않는다")
    func failuresAreNotRetried() async throws {
        let text = "gateway_unavailable: control_socket_no_answer"
        for (name, call) in writes {
            let down = ScheduleFakeTransport(status: 503, json: #"{"detail":"\#(text)"}"#)
            await #expect(throws: HejoError.http(status: 503, ServerMessage(message: text)), "\(name)") {
                try await call(scheduleClient(down))
            }
            #expect(down.requests.count == 1, "\(name)")

            let late = ScheduleFakeTransport { _ in throw URLError(.timedOut) }
            await #expect(throws: HejoError.connectionFailed(.timeout), "\(name)") { try await call(scheduleClient(late)) }
            #expect(late.requests.count == 1, "\(name)")

            let stopped = ScheduleFakeTransport { _ in throw URLError(.cancelled) }
            await #expect(throws: CancellationError.self, "\(name)") { try await call(scheduleClient(stopped)) }
        }
        let signedOut = ScheduleFakeTransport(status: 401, json: #"{"detail":"Unauthorized"}"#)
        await #expect(throws: HejoError.unauthorized(ServerMessage(message: "Unauthorized"))) {
            _ = try await scheduleClient(signedOut).jobs(profile: "atlas")
        }
    }

    @Test("쓰기는 Hermes가 잠금을 기다리는 30초보다, 지금 실행은 그보다 더 기다린다")
    func timeouts() async throws {
        for (name, call) in writes {
            let transport = ScheduleFakeTransport(json: jobJSON(#","cancelled":false"#))
            try await call(scheduleClient(transport))
            let timeout = try #require(transport.requests.first?.timeoutInterval)
            #expect(timeout > (name == "trigger" ? 60 : 30), "\(name)")
        }
    }

    @Test("지금 실행의 200은 본문을 읽지 못해도 실패가 아니다")
    func triggerAcceptsAnyBody() async throws {
        for body in ["", "null", "{}", #"{"state":"completed"}"#] {
            try await scheduleClient(ScheduleFakeTransport(json: body)).trigger(profile: "atlas", jobID: jobID)
        }
    }

    @Test("중지할 실행이 없으면 거짓이다")
    func cancelWithoutARun() async throws {
        let transport = ScheduleFakeTransport(
            json: #"{"success":true,"cancelled":false,"execution_id":null,"detail":"No run of this job is in flight","job_id":"a1b2c3d4e5f6","profile":"atlas"}"#)
        #expect(try await scheduleClient(transport).cancel(profile: "atlas", jobID: jobID) == ScheduleCancel(cancelled: false))
    }

    @Test("만들 때 버려지는 일곱 칸은 보내지 않고 던진다", arguments: ScheduleField.updateOnly)
    func createRefusesUpdateOnlyFields(field: ScheduleField) async throws {
        let transport = ScheduleFakeTransport(json: jobJSON())
        await #expect(throws: HejoError.self) {
            _ = try await scheduleClient(transport).create(
                profile: "atlas", fields: [.schedule: "0 9 * * *", field: .null], pausedReason: "HEJO app:1")
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("Hermes가 잘못 저장하는 조합은 보내지 않는다")
    func refusesUnsafeChanges() async throws {
        let transport = ScheduleFakeTransport(json: jobJSON())
        let unsafe: [ScheduleChanges] = [[.schedule: .null], [.repeatTimes: .number(0)],[.pinned: true, .model: "model-example-1"]]
        for changes in unsafe {
            await #expect(throws: HejoError.self, "\(changes)") {
                _ = try await scheduleClient(transport).update(profile: "atlas", jobID: jobID, changes: changes)
            }
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("비우기는 `null`과 빈 목록 그대로 보낸다")
    func clearingValues() async throws {
        let transport = ScheduleFakeTransport(json: jobJSON())
        _ = try await scheduleClient(transport).update(
            profile: "atlas", jobID: jobID,
            changes: [.skills: .array([]), .graceMinutes: .null, .repeatTimes: .null, .schedule: "every 30m"])
        #expect(transport.requests.first?.jsonBody == [
            "updates": ["skills": .array([]), "grace_minutes": .null, "repeat": .null, "schedule": "every 30m"],
        ])
    }

    @Test("기록 수는 1~100으로 보낸다", arguments: [(0, "1"), (20, "20"), (500, "100")])
    func runLimit(asked: Int, sent: String) async throws {
        let transport = ScheduleFakeTransport(json: #"{"runs":[],"limit":1}"#)
        #expect(try await scheduleClient(transport).runs(profile: "atlas", jobID: jobID, limit: asked).isEmpty)
        #expect(transport.requests.first?.queryPairs == ["profile": "atlas", "limit": sent])
    }

    @Test("예약 번호는 경로 한 칸으로만 들어간다")
    func jobIDStaysInItsSegment() async throws {
        let transport = ScheduleFakeTransport(json: jobJSON(profile: "a&b=c"))
        _ = try await scheduleClient(transport).pause(profile: "a&b=c", jobID: "가 ?#%")
        let url = try #require(transport.requests.first?.url)
        #expect(url.absoluteString.contains("/api/cron/jobs/%EA%B0%80%20%3F%23%25/pause?profile=a%26b%3Dc"))
    }

    @Test("다른 경로를 가리킬 수 있는 번호는 보내지 않는다", arguments: ["", ".", "..", "a/b"])
    func unsafeJobID(id: String) async throws {
        let transport = ScheduleFakeTransport(json: jobJSON())
        await #expect(throws: HejoError.self) { try await scheduleClient(transport).delete(profile: "atlas", jobID: id) }
        await #expect(throws: HejoError.self) { _ = try await scheduleClient(transport).pause(profile: "atlas", jobID: id) }
        #expect(transport.requests.isEmpty)
    }
}

@Suite("예약 통신: 해독")
struct ScheduleClientDecodingTests {
    private func only(_ json: String) async throws -> ScheduleJob {
        let jobs = try await scheduleClient(ScheduleFakeTransport(json: "[\(json)]")).jobs(profile: "atlas")
        return try #require(jobs.first)
    }

    @Test("모양이 깨진 예약 하나가 나머지를 막지 않는다")
    func brokenJobIsSkipped() async throws {
        let transport = ScheduleFakeTransport(
            json: #"[null,3,{"name":"번호 없음"},{"id":"no-profile"},\#(jobJSON(id: "a1")),\#(jobJSON(id: "a2"))]"#)
        #expect(try await scheduleClient(transport).jobs(profile: "atlas").map(\.id) == ["a1", "a2"])
    }

    @Test("모양이 다른 칸은 그 칸만 비운다")
    func oddFieldsFallBack() async throws {
        let job = try await only(jobJSON(
            #","enabled":"yes","repeat":"forever","skills":5,"failure_streak":null,"next_run_at":"곧","catch_up":"x","latest_execution":{"id":1},"scheduler_heartbeat_age_s":null,"last_fire_error":"x""#))
        #expect(job.name == "이름" && job.enabled && job.skills.isEmpty && job.failureStreak == 0)
        #expect(job.repeatTimes == nil && job.repeatCompleted == 0 && job.nextRunAt == nil && job.catchUp == nil)
        #expect(job.latest == nil && job.heartbeatAge == nil && job.lastFireError == nil)
    }

    @Test("모르는 상태, 받을 곳, 일정 종류는 그대로 둔다")
    func unknownValuesSurvive() async throws {
        let job = try await only(#"""
            {"id":"a1","profile":"atlas","state":"dreaming","deliver":"room:1,pigeon","last_status":"odd",
             "schedule":{"kind":"lunar","display":"보름마다"},"schedule_display":"보름마다",
             "latest_execution":{"id":"e1","status":"napping","delivery_outcome":"lost"}}
            """#)
        #expect(job.state == "dreaming" && job.deliver == "room:1,pigeon" && job.lastStatus == "odd")
        #expect(job.timing == ScheduleTiming(kind: .other("lunar"), display: "보름마다"))
        #expect(job.latest == ScheduleExecution(id: "e1", status: "napping", deliveryOutcome: "lost"))
    }

    @Test("한 번짜리의 시각, 횟수, 도구 없음과 직원 설정 그대로를 구별해 읽는다")
    func onceAndToolsets() async throws {
        let job = try await only(#"""
            {"id":"a1","profile":"atlas","schedule":{"kind":"once","run_at":"2026-01-05T09:00:00+09:00","display":"once at 2026-01-05 09:00"},
             "repeat":{"times":1,"completed":0},"enabled_toolsets":[],"context_from":"self","wrap_response":false,
             "last_fire_error":{"at":"2026-01-02T00:00:00+00:00","detail":"connection refused"}}
            """#)
        #expect(job.timing.kind == .once)
        #expect(job.timing.runAt == (try instant("2026-01-05T00:00:00Z")))
        #expect(job.repeatTimes == 1 && job.enabledToolsets == [] && job.contextFrom == ["self"])
        #expect(job.wrapResponse == false && job.catchUp == nil && job.lastFireError == "connection refused")
        #expect(try await only(jobJSON(#","enabled_toolsets":null"#)).enabledToolsets == nil)
    }

    @Test("시각은 소수점 여섯 자리와 오프셋이 있는 ISO 글자도, 초 단위 숫자도 읽는다")
    func dateShapes() async throws {
        let job = try await only(jobJSON(
            #","last_run_at":"2026-01-02T09:01:10.123456+09:00","created_at":1767225600.5,"next_run_at":"2026-01-03T00:00:00Z""#))
        let last = try #require(job.lastRunAt).timeIntervalSince(try instant("2026-01-02T00:01:10Z"))
        #expect(abs(last - 0.123) < 0.001)
        #expect(job.createdAt == Date(timeIntervalSince1970: 1767225600.5))
        #expect(job.nextRunAt == (try instant("2026-01-03T00:00:00Z")))
    }

    @Test("`origin`은 있는지만 보고, 읽지 않기로 한 칸은 결과에 남지 않는다")
    func privateFieldsAreNotRead() async throws {
        let hidden = "숨긴값"
        let job = try await only(jobJSON(#","hermes_home":"\#(hidden)","origin":{"platform":"telegram","chat_id":"\#(hidden)"}"#))
        #expect(job.hasOrigin)
        #expect(!"\(job)".contains(hidden))
        #expect(try await only(jobJSON(#","origin":null"#)).hasOrigin == false)
        #expect(try await only(jobJSON()).hasOrigin == false)

        let keys = ["system_prompt", "model_config", "cwd", "origin_json", "user_id", "chat_id", "hermes_home"]
        let extra = keys.map { #","\#($0)":"\#(hidden)""# }.joined()
        let transport = ScheduleFakeTransport(json: #"{"runs":[{"id":"s1","source":"cron","profile":"atlas"\#(extra)}],"limit":20}"#)
        let runs = try await scheduleClient(transport).runs(profile: "atlas", jobID: jobID, limit: 20)
        #expect(runs == [ScheduleRun(id: "s1", source: "cron")])
    }

    @Test("Hermes 1.0.2의 실행에는 결과가 없고 끝난 까닭만 있다")
    func olderRuns() async throws {
        let transport = ScheduleFakeTransport(json: """
            {"runs":[{"id":"s1","source":"cron","profile":"atlas","end_reason":"cron_complete","is_active":true},7],"limit":20}
            """)
        let run = try #require(try await scheduleClient(transport).runs(profile: "atlas", jobID: jobID, limit: 20).first)
        #expect(run.outcome == nil && run.endReason == "cron_complete" && run.isActive)
    }

    @Test("견본의 숫자 기본값은 글자로 읽고, 채우지 못한 견본은 `prefill` 없이 남는다")
    func blueprintShapes() async throws {
        let transport = ScheduleFakeTransport(json: #"""
            {"blueprints":[{"key":"a","fields":[{"name":"hours","type":"enum","label":"몇 시간","default":6,"options":[1,"6"],"optional":true}],"prefill":null},
                           {"key":"b","fields":[{"label":"이름 없음"}]},{"title":"번호 없음"}]}
            """#)
        #expect(try await scheduleClient(transport).blueprints(profile: "atlas") == [
            ScheduleBlueprint(key: "a", title: "a", fields: [
                .init(name: "hours", type: "enum", label: "몇 시간", defaultValue: "6", options: ["1", "6"], optional: true),
            ]),
        ])
    }

    @Test("응답 전체의 모양이 다르면 빈 목록으로 바꾸지 않고 해석 실패로 던진다")
    func malformedRepliesThrow() async throws {
        for (name, call) in reads + writes.filter({ !["trigger", "delete"].contains($0.name) }) {
            let transport = ScheduleFakeTransport(json: #"{"unexpected":true}"#)
            await #expect("\(name)") { try await call(scheduleClient(transport)) } throws: {
                if case HejoError.decoding = $0 { return true }
                return false
            }
        }
    }

    @Test("번호를 읽을 수 없는 424는 저장된 것으로 꾸미지 않는다")
    func unreadableSavedReply() async throws {
        let transport = ScheduleFakeTransport(status: 424, json: #"{"detail":"External scheduler registration failed"}"#)
        await #expect(throws: HejoError.http(status: 424, ServerMessage(message: "External scheduler registration failed"))) {
            try await writes[0].call(scheduleClient(transport))
        }
    }
}
