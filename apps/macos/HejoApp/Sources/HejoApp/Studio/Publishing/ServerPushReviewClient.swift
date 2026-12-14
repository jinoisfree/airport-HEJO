import Foundation
import HejoCore

/// 푸시 확인 결과의 분류. 재시도 판단은 하지 않는다.
enum PushConfirmError: Error, Equatable, Sendable {
    /// 요청을 보내기 전에 멈췄다(동의 중계 없음, 서버 바뀜, 지문 형식 오류 등). 실행 0회.
    case notSent
    /// 준비 이후 대상·revision이 바뀌었거나 이미 소비된 승인(409). 실행 0회. 다시 준비해야 한다.
    case invalidated
    /// 서버가 거절했다(동의 없음·만료·불일치 403, 입력 422 등). 실행 0회.
    case rejected(status: Int)
    /// 보낸 뒤 결과를 확인하지 못했다. 다시 확인(recheck)만 허용한다.
    case unknown

    /// 보낸 뒤의 오류를 분류한다. 4xx만 실행 0회로 확정하고 나머지는 모두 결과 불명이다.
    static func classify(_ error: any Error) -> Self {
        if let error = error as? Self { return error }
        guard let error = error as? HejoError else { return .unknown }
        switch error {
        case .conflict: return .invalidated
        case .forbidden: return .rejected(status: 403)
        case .unauthorized: return .rejected(status: 401)
        case .notFound: return .rejected(status: 404)
        case .invalidRequest, .invalidValue: return .rejected(status: 422)
        case .http(let status, _) where status == 409: return .invalidated
        case .http(let status, _) where (400..<500).contains(status): return .rejected(status: status)
        default: return .unknown
        }
    }
}

/// PushReviewClient의 실제 구현. 서버 판정을 그대로 따르고 어떤 경우에도 재시도하지 않는다.
struct ServerPushReviewClient: PushReviewClient {
    let server: PluginClient
    /// 신원 검증을 마친 일회 동의 세션(StudioRuntimeTrust.session() 등). 없으면 보내지 않는다.
    let consent: @MainActor @Sendable () -> StudioConsentSession?

    init(server: PluginClient, consent: @escaping @MainActor @Sendable () -> StudioConsentSession?) {
        self.server = server
        self.consent = consent
    }

    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioDevPrepared {
        try await server.prepareStudioJobPush(requestID: requestID, jobID: job.jobID, revision: job.revision)
    }

    func recheck(job: StudioDevJob) async throws -> StudioDevPushResult {
        try await server.recheckStudioJobPush(jobID: job.jobID)
    }

    /// 지문을 한 번 등록하고 전용 경로를 한 번 호출한다. 보낸 뒤 오류는 PushConfirmError로만 알린다.
    func confirm(requestID: String, job: StudioDevJob, push: StudioDevPush) async throws -> StudioDevPushResult {
        let approval = StudioPushConsent(job: job, requestID: requestID, push: push)
        let server = server, provider = consent
        let sent = SendMarker()
        do {
            return try await Self.send(approval, server: server, provider: provider, sent: sent) {
                try await server.confirmStudioJobPush(requestID: requestID, jobID: job.jobID, revision: job.revision, push: push)
            }
        } catch {
            guard await sent.value else { throw PushConfirmError.notSent }
            throw PushConfirmError.classify(error)
        }
    }

    @MainActor
    private static func send(_ approval: StudioPushConsent, server: PluginClient,
                             provider: @MainActor () -> StudioConsentSession?, sent: SendMarker,
                             request: @escaping @Sendable () async throws -> StudioDevPushResult) async throws -> StudioDevPushResult {
        guard let session = provider() else { throw PushConfirmError.notSent }
        let result = try await session.performPush(approval, serverID: server.studioServerID, current: { true }) {
            sent.mark()
            return try await request()
        }
        guard result.job.jobID == approval.jobID else { throw PushConfirmError.unknown }
        return result
    }
}

/// 전송 시작 여부만 기록한다. 시작한 뒤의 실패는 결과 불명으로 다룬다.
@MainActor
private final class SendMarker: Sendable {
    private(set) var value = false
    func mark() { value = true }
}
