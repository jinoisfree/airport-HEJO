import Foundation

/// 플러그인 예약 경로(`ScheduleLinkService`)의 실제 구현. 계약 6절 **예약**.
public struct ScheduleLinkClient: ScheduleLinkService {
    let core: HTTPCore

    public init(plugin: PluginClient) { core = plugin.core }

    public func links() async throws -> ScheduleLinks { throw ScheduleError.unavailable }
    public func setLink(profile: String, jobID: String, changes: ScheduleLinkChanges) async throws -> ScheduleLink {
        throw ScheduleError.unavailable
    }
    public func notes(profile: String, jobID: String) async throws -> [ScheduleNote] { throw ScheduleError.unavailable }
    public func setNote(profile: String, jobID: String, key: String, value: String?) async throws -> [ScheduleNote] {
        throw ScheduleError.unavailable
    }
    public func cancel(profile: String, jobID: String, reason: String) async throws -> Bool { throw ScheduleError.unavailable }
    public func rearm(profile: String, jobID: String, at: Date) async throws -> Date? { throw ScheduleError.unavailable }
    public func incidents(profile: String) async throws -> [ScheduleIncident] { throw ScheduleError.unavailable }
    public func acknowledge(profile: String, incidentID: String) async throws { throw ScheduleError.unavailable }
}
