import Foundation
import HejoCore

/// 푸시 승인 결과의 분류. 재시도 판단은 하지 않는다.
enum PushConfirmError: Error, Equatable, Sendable {
    /// 승인을 보내기 전에 멈췄다(승인 기록 없음, 서버 바뀜, 번호를 받지 못함 등). 실행 0회.
    case notSent
    /// 서버가 이 Mac의 서명을 받지 않아 보내지 않았다. 실행 0회.
    case notEnrolled(StudioEnrollment)
    /// 검토한 뒤 대상이 바뀌었거나, 만료됐거나, 이미 쓴 승인이다(409). 실행 0회. 다시 검토해야 한다.
    /// 서버가 다시 한 검사에서 막혔으면 그 이유가 함께 온다.
    case invalidated([StudioDevPushReason])
    /// 서버가 거절했다(서명 확인 실패 403, 입력 422 등). 실행 0회.
    case rejected(status: Int)
    /// 보낸 뒤 결과를 확인하지 못했다. status로 확인만 한다.
    case unknown

    /// 보낸 뒤의 오류를 분류한다. 4xx만 실행 0회로 확정하고 나머지는 모두 결과 불명이다.
    static func classify(_ error: any Error) -> Self {
        if let error = error as? Self { return error }
        guard let error = error as? HejoError else { return .unknown }
        switch error {
        case .conflict(_, let message): return .invalidated(reasons(message))
        case .forbidden: return .rejected(status: 403)
        case .unauthorized: return .rejected(status: 401)
        case .notFound: return .rejected(status: 404)
        case .invalidRequest, .invalidValue: return .rejected(status: 422)
        case .http(let status, _) where status == 409: return .invalidated([])
        case .http(let status, _) where (400..<500).contains(status): return .rejected(status: status)
        default: return .unknown
        }
    }

    private static func reasons(_ message: ServerMessage) -> [StudioDevPushReason] {
        guard let value = message.details["reasons"], let data = try? JSONEncoder().encode(value) else { return [] }
        return (try? JSONDecoder().decode([StudioDevPushReason].self, from: data)) ?? []
    }
}

/// PushReviewClient의 실제 구현. 서버 판정을 그대로 따르고 어떤 경우에도 승인을 다시 보내지 않는다.
struct ServerPushReviewClient: PushReviewClient {
    let server: PluginClient
    let signer: StudioConsentSigner

    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioPushReview {
        let prepared = try await server.prepareStudioJobPush(requestID: requestID, jobID: job.jobID, revision: job.revision)
        guard Self.shows(prepared) else { throw HejoError.unexpected("승인 기록이 검토 내용과 다름") }
        let ticket = try await server.studioConsent()
        // 등록부에 모양이 틀린 파일이 섞이면 한도를 넘어도 devices의 수로는 알 수 없다.
        let full = prepared.push.reasons.contains { $0.code == "too_many_devices" }
        let enrollment = full ? .tooManyDevices : StudioEnrollment(device: try await signer.device(), ticket: ticket)
        return StudioPushReview(job: prepared.job, push: prepared.push, enrollment: enrollment, serverID: server.studioServerID)
    }

    /// 서명할 기록이 화면에 보일 푸시 내용과 같다. 기록이 없으면 서명할 것도 없다.
    private static func shows(_ prepared: StudioDevPrepared) -> Bool {
        guard let approval = prepared.push.approval else { return true }
        let push = prepared.push
        return approval.jobID == prepared.job.jobID && approval.target == push.target && approval.remote == push.remote
            && approval.branch == push.branch && approval.commit == push.commit && approval.base == push.base
            && approval.checksSHA256 == push.checksSHA256
    }

    func confirm(_ review: StudioPushReview) async throws -> StudioDevPushResult {
        guard let approval = review.push.approval, review.serverID == server.studioServerID else { throw PushConfirmError.notSent }
        return try await approve(approval, messageID: nil)
    }

    /// 화면에 보인 승인 기록에 서명해 한 번 보낸다. messageID는 말로 지시한 푸시의 그 글이고, 최종 버튼이면 nil이다.
    func approve(_ approval: StudioApproval, messageID: String?) async throws -> StudioDevPushResult {
        guard approval.kind == StudioConsent.Operation.push.rawValue else { throw PushConfirmError.notSent }
        guard Date() < approval.expiresAt else { throw PushConfirmError.invalidated([]) }
        let proof: StudioConsentProof
        do {
            proof = try await signer.proof(.push, profile: approval.developer, body: .push(approval, messageID: messageID), server: server)
            try Task.checkCancellation()
        } catch StudioConsentError.notEnrolled(let enrollment) {
            throw PushConfirmError.notEnrolled(enrollment)
        } catch {
            throw PushConfirmError.notSent
        }
        do {
            let result = try await server.approveStudioPush(approvalID: approval.approvalID, consent: proof, messageID: messageID)
            guard result.job.jobID == approval.jobID else { throw PushConfirmError.unknown }
            return result
        } catch {
            throw PushConfirmError.classify(error)
        }
    }

    func status(jobID: String) async throws -> StudioDevJob { try await server.studioJobStatus(jobID: jobID).job }
}
