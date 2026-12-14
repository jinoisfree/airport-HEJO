import Foundation
import HejoCore

/// 개발실 화면이 서버의 개발 작업을 다루는 유일한 경계다. 구현은 HejoCore의 /studio/jobs 호출만 쓴다.
/// 앱은 세션 식별자·경로·명령·자격을 만들거나 보내지 않는다.
protocol StudioSessionClient: Sendable {
    func jobs(developer: String) async throws -> [StudioDevJob]
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?) async throws -> StudioDevJob
    func status(jobID: String) async throws -> StudioDevStatus
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?) async throws -> StudioDevJob
    /// 유휴 세션에서 한 번만 요청한다. 완료·실패는 status의 timeline과 usage로 확인한다.
    func compact(requestID: String, job: StudioDevJob) async throws -> StudioDevJob
    func control(_ command: StudioJobControl, requestID: String, job: StudioDevJob) async throws -> StudioDevJob
    /// 요구 사항으로 선언해야 `any StudioSessionClient`에서도 구현체의 값이 쓰인다(기본 구현은 아래 확장).
    func catalog(developer: String) async throws -> [StudioDevModel]
    func overview(developer: String) async throws -> StudioDevCatalog
}

extension StudioSessionClient {
    /// 작업이 아직 없는 담당도 고를 수 있게 서버가 목록 응답에 함께 싣는 실제 모델 목록. 기본 구현은 모른다고 답한다.
    func catalog(developer: String) async throws -> [StudioDevModel] { [] }
    /// 목록·모델·개발 준비 상태. 기본 구현은 준비 상태를 모른다(nil)고 답한다.
    func overview(developer: String) async throws -> StudioDevCatalog {
        StudioDevCatalog(jobs: try await jobs(developer: developer), models: try await catalog(developer: developer), readiness: nil)
    }
}

enum StudioJobControl: String, Sendable { case pause, resume, cancel, complete, reopen }

/// 푸시 검토 경계. prepare와 recheck는 아무것도 보내지 않는다.
/// confirm은 사용자가 검토 화면의 최종 버튼을 누른 직후에만 호출하며, 같은 값의 지문을
/// StudioConsentSession에 한 번 등록한 뒤 전용 경로를 한 번 호출한다. 자동 재시도하지 않는다.
protocol PushReviewClient: Sendable {
    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioDevPrepared
    func confirm(requestID: String, job: StudioDevJob, push: StudioDevPush) async throws -> StudioDevPushResult
    func recheck(job: StudioDevJob) async throws -> StudioDevPushResult
}

/// 푸시 동의 지문의 입력. 서버(plugin studio/consent.py의 operation "push")와 같은 필드·같은 순서로 만든다.
struct StudioPushConsent: Equatable, Sendable {
    let developer, jobID, requestID, approvalID, target, remote, branch, commit, base, checksSHA256: String
    let revision: Int

    init(job: StudioDevJob, requestID: String, push: StudioDevPush) {
        developer = job.developer; jobID = job.jobID; self.requestID = requestID; approvalID = push.approvalID
        target = push.target; remote = push.remote; branch = push.branch; commit = push.commit; base = push.base
        checksSHA256 = push.checksSHA256; revision = job.revision
    }
}

/// PluginClient를 그대로 감싼 기본 구현. 판정과 재시도는 서버가 한다.
struct ServerStudioSessionClient: StudioSessionClient {
    let server: PluginClient
    func jobs(developer: String) async throws -> [StudioDevJob] { try await server.studioJobs(developer: developer) }
    func catalog(developer: String) async throws -> [StudioDevModel] { try await server.studioJobCatalog(developer: developer).models }
    func overview(developer: String) async throws -> StudioDevCatalog { try await server.studioJobOverview(developer: developer) }
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?) async throws -> StudioDevJob {
        try await server.createStudioJob(requestID: requestID, developer: developer, beneficiary: beneficiary, target: target,
                                         title: title, prompt: prompt, model: model, reasoning: reasoning)
    }
    func status(jobID: String) async throws -> StudioDevStatus { try await server.studioJobStatus(jobID: jobID) }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?) async throws -> StudioDevJob {
        try await server.sendStudioJobMessage(requestID: requestID, jobID: job.jobID, revision: job.revision, text: text, model: model, reasoning: reasoning)
    }
    func compact(requestID: String, job: StudioDevJob) async throws -> StudioDevJob {
        try await server.controlStudioJob("compact", requestID: requestID, jobID: job.jobID, revision: job.revision)
    }
    func control(_ command: StudioJobControl, requestID: String, job: StudioDevJob) async throws -> StudioDevJob {
        try await server.controlStudioJob(command.rawValue, requestID: requestID, jobID: job.jobID, revision: job.revision)
    }
}

/// 설정 화면의 현재 서버 연결로 푸시 검토를 수행한다. 연결이 없으면 아무것도 보내지 않는다.
struct SettingsPushReviewClient: PushReviewClient {
    let resolve: @Sendable () async -> PluginClient?

    @MainActor init(model: AgentSettingsModel) {
        resolve = { [weak model] in await model?.studioClient() }
    }

    private func server() async throws -> ServerPushReviewClient {
        guard let client = await resolve() else { throw HejoError.unexpected("개발 서버 연결 없음") }
        return ServerPushReviewClient(server: client, consent: { StudioRuntimeTrust.session() })
    }
    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioDevPrepared {
        try await server().prepare(requestID: requestID, job: job)
    }
    func confirm(requestID: String, job: StudioDevJob, push: StudioDevPush) async throws -> StudioDevPushResult {
        try await server().confirm(requestID: requestID, job: job, push: push)
    }
    func recheck(job: StudioDevJob) async throws -> StudioDevPushResult { try await server().recheck(job: job) }
}
