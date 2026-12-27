import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: docs/api-contract.md 4절의 예약 경로 8행과 6절 **예약**(연결 정보·메모장·중지와 되살리기·문제 기록·오류).

private let jobID = "a1b2c3d4e5f6"

private func linkClient(_ transport: ScheduleFakeTransport) -> ScheduleLinkClient {
    var client = ScheduleLinkClient(
        plugin: PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: transport))
    client.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
    return client
}

private func instant(_ text: String) throws -> Date { try #require(Timestamp.date(from: text)) }

private typealias LinkCall = @Sendable (ScheduleLinkClient) async throws -> Void

/// 예약 하나를 가리키는 호출.
private let jobCalls: [(name: String, call: LinkCall)] = [
    ("setLink", { _ = try await $0.setLink(profile: "atlas", jobID: jobID, changes: ScheduleLinkChanges(name: "이름")) }),
    ("notes", { _ = try await $0.notes(profile: "atlas", jobID: jobID) }),
    ("setNote", { _ = try await $0.setNote(profile: "atlas", jobID: jobID, key: "k", value: "v") }),
    ("cancel", { _ = try await $0.cancel(profile: "atlas", jobID: jobID, reason: "") }),
    ("rearm", { _ = try await $0.rearm(profile: "atlas", jobID: jobID, at: Date(timeIntervalSince1970: 1767571200)) }),
]
private let otherCalls: [(name: String, call: LinkCall)] = [
    ("links", { _ = try await $0.links() }),
    ("incidents", { _ = try await $0.incidents(profile: "atlas") }),
    ("acknowledge", { try await $0.acknowledge(profile: "atlas", incidentID: "inc_example_1") }),
]

@Suite("예약 연결 통신: 계약 예시")
struct ScheduleLinkExampleTests {
    /// 예시를 돌려주는 서버에 부르고, 보낸 요청이 예시와 같은지 본 뒤 결과를 돌려준다.
    private func replay<T>(_ file: String, _ call: (ScheduleLinkClient) async throws -> T) async throws -> T {
        let example = try ExampleFiles.load("plugin", file)
        let transport = try ScheduleFakeTransport(example)
        let result: Result<T, any Error>
        do { result = .success(try await call(linkClient(transport))) } catch { result = .failure(error) }
        try transport.expectOnlyRequest(matches: example)
        return try result.get()
    }

    @Test("연결 정보를 읽고 받을 대화를 정한다")
    func links() async throws {
        // 정상일 때와 옛 서버의 응답에는 `unread_since`가 없다.
        let news = ScheduleLink(
            profile: "atlas", jobID: jobID, name: "아침 뉴스 정리", destination: .topic, topicID: "topic_example_1")
        var unread = news
        unread.unreadSince = "2026-01-02T00:00:00Z"
        let check = ScheduleLink(
            profile: "atlas", jobID: "b1b2c3d4e5f6", name: "서버 점검", pauseNote: "점검 기간이라 쉬는 중",
            pausedAt: "2026-01-02T03:00:00Z", seenExecutionID: "exec_example_4")
        #expect(try await replay("schedules-list-ok.json") { try await $0.links() }
            == ScheduleLinks(schedules: [unread, check], moving: 0))
        #expect(try await replay("schedules-put-ok.json") {
            try await $0.setLink(
                profile: "atlas", jobID: jobID, changes: ScheduleLinkChanges(name: "아침 뉴스 정리", topicID: "topic_example_1"))
        } == news)
    }

    @Test("메모장을 읽고 적는다")
    func notes() async throws {
        #expect(try await replay("schedules-notepad-ok.json") { try await $0.notes(profile: "atlas", jobID: jobID) }
            == [ScheduleNote(key: "last_topic", value: "어제는 반도체 소식을 다뤘다", updatedAt: "2026-01-02T00:01:00Z")])
        #expect(try await replay("schedules-notepad-put-ok.json") {
            try await $0.setNote(profile: "atlas", jobID: jobID, key: "last_topic", value: "오늘은 로봇 소식부터")
        } == [ScheduleNote(key: "last_topic", value: "오늘은 로봇 소식부터", updatedAt: "2026-01-02T00:05:00Z")])
    }

    @Test("이유를 적어 중지하고, 끝난 한 번짜리를 되살린다")
    func cancelAndRearm() async throws {
        #expect(try await replay("schedules-cancel-ok.json") {
            try await $0.cancel(profile: "atlas", jobID: jobID, reason: "자료가 바뀌어 다시 할게요")
        })
        let at = try instant("2026-01-05T00:00:00Z")
        #expect(try await replay("schedules-rearm-ok.json") { try await $0.rearm(profile: "atlas", jobID: jobID, at: at) } == at)
        await #expect(throws: HejoError.conflict(
            .other, ServerMessage(code: "conflict", message: "끝난 한 번짜리 예약만 되살릴 수 있습니다."))
        ) {
            _ = try await replay("schedules-rearm-conflict.json") { try await $0.rearm(profile: "atlas", jobID: jobID, at: at) }
        }
    }

    @Test("문제 기록을 읽고 확인함으로 바꾼다")
    func incidents() async throws {
        #expect(try await replay("schedules-incidents-ok.json") { try await $0.incidents(profile: "atlas") } == [
            ScheduleIncident(
                id: "inc_example_1", state: "alerted", jobID: jobID, failureType: "timeout",
                firstSeenAt: "2026-01-01T00:00:00Z", lastSeenAt: "2026-01-02T00:00:00Z", error: "provider timeout"),
        ])
        try await replay("schedules-incident-ack-ok.json") {
            try await $0.acknowledge(profile: "atlas", incidentID: "inc_example_1")
        }
    }

    @Test("거절을 계약의 코드로 가른다")
    func refusals() async throws {
        await #expect(throws: ScheduleError.jobGone) {
            _ = try await replay("schedules-cancel-not-found.json") {
                try await $0.cancel(profile: "atlas", jobID: "000000000000", reason: "")
            }
        }
        // 없는 것은 문제 기록이다. 예약이 지워졌다고 알리지 않는다.
        await #expect(throws: HejoError.http(
            status: 404, ServerMessage(code: "not_found", message: "문제 기록을 찾을 수 없거나 이미 확인했습니다."))
        ) {
            try await replay("schedules-incident-ack-not-found.json") {
                try await $0.acknowledge(profile: "atlas", incidentID: "inc_example_9")
            }
        }
        await #expect(throws: HejoError.notFound(.profile, ServerMessage(
            code: "profile_not_found", message: "Hermes에 없는 프로필입니다.", details: ["profiles": .array(["ghost"])]))
        ) {
            _ = try await replay("schedules-incidents-profile-not-found.json") { try await $0.incidents(profile: "ghost") }
        }
        await #expect(throws: HejoError.conflict(.topicArchived, ServerMessage(
            code: "topic_archived", message: "보관된 주제에는 보낼 수 없습니다.", details: ["topic_id": "topic_example_archived"]))
        ) {
            _ = try await replay("schedules-put-topic-archived.json") {
                try await $0.setLink(
                    profile: "atlas", jobID: jobID, changes: ScheduleLinkChanges(topicID: "topic_example_archived"))
            }
        }
        await #expect(throws: HejoError.hermesError(
            ServerMessage(code: "hermes_error", message: "이 Hermes에서는 지원하지 않습니다."))
        ) {
            _ = try await replay("schedules-notepad-hermes-error.json") { try await $0.notes(profile: "atlas", jobID: jobID) }
        }
        await #expect(throws: HejoError.invalidRequest(ServerMessage(
            code: "invalid_request", message: "메모 이름을 1~128자로 적어 주세요.", details: ["field": "key"]))
        ) {
            _ = try await replay("schedules-notepad-put-invalid.json") {
                try await $0.setNote(profile: "atlas", jobID: jobID, key: "", value: "내용")
            }
        }
        await #expect(throws: HejoError.databaseUnavailable(
            ServerMessage(code: "db_unavailable", message: "플러그인 DB를 열 수 없습니다."))
        ) { _ = try await replay("schedules-list-db-unavailable.json") { try await $0.links() } }
    }
}

@Suite("예약 연결 통신: 규칙")
struct ScheduleLinkRuleTests {
    private static let link = #"{"profile":"atlas","job_id":"a1b2c3d4e5f6","name":"n","destination":"none","topic_id":null,"pause_note":null,"paused_at":null,"seen_execution_id":null}"#

    private func body(of transport: ScheduleFakeTransport) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: try #require(transport.requests.first?.httpBody))
    }

    @Test("연결 정보는 넣은 값만 보내고, 비우기는 `null`로 보낸다")
    func linkChanges() async throws {
        var transport = ScheduleFakeTransport(json: Self.link)
        _ = try await linkClient(transport).setLink(
            profile: "atlas", jobID: jobID,
            changes: ScheduleLinkChanges(topicID: .some(nil), pauseNote: "쉬는 중", pausedAt: "2026-01-02T03:00:00Z"))
        #expect(try body(of: transport) == ["topic_id": .null, "pause_note": "쉬는 중", "paused_at": "2026-01-02T03:00:00Z"])

        transport = ScheduleFakeTransport(json: Self.link)
        _ = try await linkClient(transport).setLink(
            profile: "atlas", jobID: jobID,
            changes: ScheduleLinkChanges(pauseNote: .some(nil), pausedAt: .some(nil), seenExecutionID: "exec_example_4"))
        #expect(try body(of: transport) == ["pause_note": .null, "paused_at": .null, "seen_execution_id": "exec_example_4"])
    }

    @Test("메모 지우기는 값에 `null`을 넣어 보내고, 여러 줄 값은 그대로 보낸다")
    func noteValues() async throws {
        let reply = #"{"notes":[]}"#
        var transport = ScheduleFakeTransport(json: reply)
        #expect(try await linkClient(transport).setNote(profile: "atlas", jobID: jobID, key: "a/b ?", value: nil).isEmpty)
        #expect(try body(of: transport) == ["key": "a/b ?", "value": .null])

        transport = ScheduleFakeTransport(json: reply)
        _ = try await linkClient(transport).setNote(profile: "atlas", jobID: jobID, key: "k", value: "첫 줄\n= 둘째\n")
        #expect(try body(of: transport) == ["key": "k", "value": "첫 줄\n= 둘째\n"])
    }

    @Test("다른 예약이나 다른 직원의 연결 정보가 돌아오면 쓰지 않는다")
    func mismatchedLink() async throws {
        for (profile, id) in [("beta", jobID), ("atlas", "b1b2c3d4e5f6")] {
            let transport = ScheduleFakeTransport(json: Self.link)
            await #expect(throws: ScheduleError.profileMismatch) {
                _ = try await linkClient(transport).setLink(
                    profile: profile, jobID: id, changes: ScheduleLinkChanges(name: "n"))
            }
        }
    }

    @Test("모르는 모양의 연결 한 줄이 나머지를 막지 않는다. 목록이 없으면 해석 실패다")
    func brokenLinkIsSkipped() async throws {
        let odd = Self.link.replacingOccurrences(of: #""none""#, with: #""moon""#)
        let transport = ScheduleFakeTransport(json: #"{"schedules":[\#(odd),\#(Self.link)],"moving":2}"#)
        let links = try await linkClient(transport).links()
        #expect(links.schedules.map(\.jobID) == [jobID] && links.moving == 2)

        for (name, call) in otherCalls + jobCalls where name != "rearm" {
            await #expect("\(name)") { try await call(linkClient(ScheduleFakeTransport(json: "{}"))) } throws: {
                if case HejoError.decoding = $0 { return true }
                return false
            }
        }
    }

    @Test("닫히지 않은 문제 기록은 성공으로 보지 않는다")
    func acknowledgeChecksState() async throws {
        let transport = ScheduleFakeTransport(json: #"{"id":"inc_example_1","state":"alerted"}"#)
        await #expect(throws: HejoError.self) {
            try await linkClient(transport).acknowledge(profile: "atlas", incidentID: "inc_example_1")
        }
    }

    @Test("옛 플러그인의 404·405와 꺼진 플러그인을 구별한다")
    func oldPlugin() async throws {
        for (name, call) in otherCalls + jobCalls {
            for (status, text) in [(404, "Not Found"), (404, "No such API endpoint: /api/plugins/hejo_app/schedules"),
                                   (405, "Method Not Allowed")] {
                let transport = ScheduleFakeTransport(status: status, json: #"{"detail":"\#(text)"}"#)
                await #expect("\(name) \(text)") { try await call(linkClient(transport)) } throws: {
                    ($0 as? HejoError)?.isUnsupportedByServer == true
                }
            }
            let off = ScheduleFakeTransport(status: 404, json: #"{"detail":"Plugin not found"}"#)
            await #expect(throws: HejoError.pluginNotEnabled, "\(name)") { try await call(linkClient(off)) }
        }
    }

    @Test("없는 예약은 `jobGone`, 없는 직원과 없는 대화는 그대로 올린다")
    func notFoundCodes() async throws {
        for (name, call) in jobCalls {
            let gone = ScheduleFakeTransport(status: 404, json: #"{"error":{"code":"not_found","message":"m"}}"#)
            await #expect(throws: ScheduleError.jobGone, "\(name)") { try await call(linkClient(gone)) }
            let ghost = ScheduleFakeTransport(status: 404, json: #"{"error":{"code":"profile_not_found","message":"m"}}"#)
            await #expect(
                throws: HejoError.notFound(.profile, ServerMessage(code: "profile_not_found", message: "m")), "\(name)"
            ) { try await call(linkClient(ghost)) }
        }
        let topic = ScheduleFakeTransport(status: 404, json: #"{"error":{"code":"topic_not_found","message":"m"}}"#)
        await #expect(throws: HejoError.notFound(.topic, ServerMessage(code: "topic_not_found", message: "m"))) {
            try await jobCalls[0].call(linkClient(topic))
        }
    }

    @Test("실패해도 다시 보내지 않고, 명령을 실행하는 요청은 더 오래 기다린다")
    func noRetryAndTimeouts() async throws {
        for (name, call) in otherCalls + jobCalls {
            let late = ScheduleFakeTransport { _ in throw URLError(.timedOut) }
            await #expect(throws: HejoError.connectionFailed(.timeout), "\(name)") { try await call(linkClient(late)) }
            #expect(late.requests.count == 1, "\(name)")
            let timeout = try #require(late.requests.first?.timeoutInterval)
            #expect(timeout == (["links", "setLink"].contains(name) ? 15 : 60), "\(name)")

            let down = ScheduleFakeTransport(status: 503, json: #"{"error":{"code":"hermes_unavailable","message":"m"}}"#)
            await #expect(
                throws: HejoError.hermesUnavailable(ServerMessage(code: "hermes_unavailable", message: "m")), "\(name)"
            ) { try await call(linkClient(down)) }
            #expect(down.requests.count == 1, "\(name)")
        }
    }

    @Test("직원 이름과 번호는 경로 한 칸으로만 들어간다")
    func pathSegments() async throws {
        let transport = ScheduleFakeTransport(json: #"{"incidents":[]}"#)
        #expect(try await linkClient(transport).incidents(profile: "가 ?#").isEmpty)
        let url = try #require(transport.requests.first?.url)
        #expect(url.absoluteString.hasSuffix("/api/plugins/hejo_app/schedules/%EA%B0%80%20%3F%23/incidents"))

        let blocked = ScheduleFakeTransport(json: "{}")
        for unsafe in ["", ".", "..", "a/b"] {
            await #expect(throws: HejoError.self) { _ = try await linkClient(blocked).incidents(profile: unsafe) }
            await #expect(throws: HejoError.self) { _ = try await linkClient(blocked).notes(profile: "atlas", jobID: unsafe) }
            await #expect(throws: HejoError.self) {
                try await linkClient(blocked).acknowledge(profile: "atlas", incidentID: unsafe)
            }
        }
        #expect(blocked.requests.isEmpty)
    }
}
