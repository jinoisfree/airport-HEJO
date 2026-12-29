import Foundation

/// 플러그인 예약 경로(`ScheduleLinkService`)의 실제 구현. 계약 6절 **예약**. 어떤 요청도 자동으로 다시 보내지 않는다.
/// 옛 플러그인의 404·405는 `HejoError.isUnsupportedByServer`로 구별하도록 그대로 올린다.
public struct ScheduleLinkClient: ScheduleLinkService {
    /// 플러그인이 `hermes cron …` 명령을 실행하는 요청의 제한 시간(초). 메모장은 메모마다 명령을 한 번씩 실행한다.
    static let commandTimeout: TimeInterval = 60

    let core: HTTPCore
    /// 되살릴 시각에 붙일 오프셋. Hermes가 일정 글자(`once at …`)를 보낸 오프셋의 시각으로 적으므로 사용자의 시간대로 보낸다.
    var timeZone: TimeZone = .autoupdatingCurrent

    public init(plugin: PluginClient) { core = plugin.core }

    // MARK: 대화 연결

    public func links() async throws -> ScheduleLinks {
        struct Reply: Decodable { let schedules: [Lenient<ScheduleLink>]; let moving: Int }
        let reply = try await core.getJSON(Reply.self, path: "/schedules")
        return ScheduleLinks(schedules: reply.schedules.compactMap(\.value), moving: reply.moving)
    }

    public func setLink(profile: String, jobID: String, changes: ScheduleLinkChanges) async throws -> ScheduleLink {
        var body: [String: JSONValue] = [:]
        if let name = changes.name { body["name"] = .string(name) }
        for (key, change) in [
            ("topic_id", changes.topicID), ("pause_note", changes.pauseNote), ("paused_at", changes.pausedAt),
            ("seen_execution_id", changes.seenExecutionID),
        ] {
            if let value = change { body[key] = value.map(JSONValue.string) ?? .null }
        }
        let link = try await send(
            ScheduleLink.self, "PUT", try Self.path(profile, jobID), body: body, timeout: HTTPCore.requestTimeout)
        guard link.profile == profile, link.jobID == jobID else { throw ScheduleError.profileMismatch }
        return link
    }

    // MARK: 메모장

    private struct Notes: Decodable { let notes: [ScheduleNote] }

    public func notes(profile: String, jobID: String) async throws -> [ScheduleNote] {
        try await send(Notes.self, "GET", try Self.path(profile, jobID, "/notepad")).notes
    }

    public func setNote(profile: String, jobID: String, key: String, value: String?) async throws -> [ScheduleNote] {
        try await send(
            Notes.self, "PUT", try Self.path(profile, jobID, "/notepad"),
            body: ["key": .string(key), "value": value.map(JSONValue.string) ?? .null]).notes
    }

    // MARK: 중지, 다시 켜기와 되살리기

    public func cancel(profile: String, jobID: String, reason: String) async throws -> Bool {
        struct Reply: Decodable { let cancelled: Bool }
        return try await send(
            Reply.self, "POST", try Self.path(profile, jobID, "/cancel"), body: ["reason": .string(reason)]).cancelled
    }

    public func resume(profile: String, jobID: String) async throws -> Date {
        struct Reply: Decodable {
            let nextRunAt: String
            enum CodingKeys: String, CodingKey { case nextRunAt = "next_run_at" }
        }
        let reply = try await send(Reply.self, "POST", try Self.path(profile, jobID, "/resume"))
        guard let at = Timestamp.date(from: reply.nextRunAt) else {
            throw HejoError.unexpected("다음 실행 시각을 읽지 못했어요.")
        }
        return at
    }

    public func rearm(profile: String, jobID: String, at: Date) async throws -> Date? {
        struct Reply: Decodable {
            let nextRunAt: String?
            enum CodingKeys: String, CodingKey { case nextRunAt = "next_run_at" }
        }
        return try await send(
            Reply.self, "POST", try Self.path(profile, jobID, "/rearm"),
            body: ["at": .string(PluginClient.isoTimestamp(at, timeZone: timeZone))]
        ).nextRunAt.flatMap(Timestamp.date(from:))
    }

    // MARK: 문제 기록

    public func incidents(profile: String) async throws -> [ScheduleIncident] {
        struct Reply: Decodable { let incidents: [ScheduleIncident] }
        let response = try await core.execute(
            method: "GET", path: "/schedules/\(try scheduleSegment(profile))/incidents", timeout: Self.commandTimeout)
        return try core.decode(Reply.self, from: response).incidents
    }

    /// 여기의 `not_found`는 예약이 아니라 문제 기록이 없다는 뜻이라 `HejoError` 그대로 올린다.
    public func acknowledge(profile: String, incidentID: String) async throws {
        struct Reply: Decodable { let id: String; let state: String }
        let response = try await core.execute(
            method: "POST",
            path: "/schedules/\(try scheduleSegment(profile))/incidents/\(try scheduleSegment(incidentID))/ack",
            timeout: Self.commandTimeout)
        let reply = try core.decode(Reply.self, from: response)
        guard reply.id == incidentID, reply.state == "closed" else {
            throw HejoError.unexpected("문제 기록이 확인함으로 바뀌지 않았다")
        }
    }

    // MARK: 전송

    private static func path(_ profile: String, _ jobID: String, _ action: String = "") throws -> String {
        "/schedules/\(try scheduleSegment(profile))/\(try scheduleSegment(jobID))\(action)"
    }

    /// 예약 하나를 가리키는 요청. 404 `not_found`는 Hermes에 그 예약이 없다는 뜻이다.
    private func send<T: Decodable>(
        _ type: T.Type, _ method: String, _ path: String, body: [String: JSONValue]? = nil,
        timeout: TimeInterval = ScheduleLinkClient.commandTimeout
    ) async throws -> T {
        do {
            let response = try await core.execute(
                method: method, path: path, body: try body.map(HTTPCore.encodeBody), timeout: timeout)
            return try core.decode(type, from: response)
        } catch HejoError.http(status: 404, let message) where message.code == "not_found" {
            throw ScheduleError.jobGone
        }
    }
}
