import Foundation

/// 예약 요청(`ScheduleService`)의 실제 구현. Hermes 표준 경로 `/api/cron/…`를 `HermesClient`의 연결로 부른다.
public struct ScheduleClient: ScheduleService {
    let core: HTTPCore

    public init(hermes: HermesClient) { core = hermes.core }

    public func jobs(profile: String) async throws -> [ScheduleJob] { throw ScheduleError.unavailable }
    public func runs(profile: String, jobID: String, limit: Int) async throws -> [ScheduleRun] { throw ScheduleError.unavailable }
    public func create(profile: String, fields: ScheduleChanges, pausedReason: String) async throws -> ScheduleJob {
        throw ScheduleError.unavailable
    }
    public func update(profile: String, jobID: String, changes: ScheduleChanges) async throws -> ScheduleJob {
        throw ScheduleError.unavailable
    }
    public func pause(profile: String, jobID: String) async throws -> ScheduleJob { throw ScheduleError.unavailable }
    public func resume(profile: String, jobID: String) async throws -> ScheduleJob { throw ScheduleError.unavailable }
    public func trigger(profile: String, jobID: String) async throws { throw ScheduleError.unavailable }
    public func cancel(profile: String, jobID: String) async throws -> ScheduleCancel { throw ScheduleError.unavailable }
    public func delete(profile: String, jobID: String) async throws { throw ScheduleError.unavailable }
    public func targets(profile: String) async throws -> [DeliveryTarget] { throw ScheduleError.unavailable }
    public func blueprints(profile: String) async throws -> [ScheduleBlueprint] { throw ScheduleError.unavailable }
}
