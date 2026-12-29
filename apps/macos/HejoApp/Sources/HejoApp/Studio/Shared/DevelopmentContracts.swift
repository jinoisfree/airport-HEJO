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
    func deletionConnectionID() async -> UUID?
    /// 연결한 서버의 DB 번호(계약 `GET /health`의 db_epoch). 연결이 바뀌어도 이 값이 같으면 같은 서버다.
    func dbEpoch() async throws -> String
    /// 작업에 이어진 일반 대화를 지워도 남는 고정 아티팩트 안내. 없으면 `nil`.
    func keptArtifactsText(topicID: String) async -> String?
    func delete(requestID: String, job: StudioDevJob, connectionID: UUID?) async throws
    /// 요구 사항으로 선언해야 `any StudioSessionClient`에서도 구현체의 값이 쓰인다(기본 구현은 아래 확장).
    func catalog(developer: String) async throws -> [StudioDevModel]
    func overview(developer: String) async throws -> StudioDevCatalog
    /// 권한 모드(approve, auto)를 함께 싣는 생성·전송. 기본 구현은 권한 모드 없이 보낸다.
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?, access: String?) async throws -> StudioDevJob
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, access: String?) async throws -> StudioDevJob
    /// 권한 칩 변경. 이미 확정된 범위는 그대로다.
    func setAccess(requestID: String, job: StudioDevJob, access: String) async throws -> StudioDevJob
    /// 사용자가 승인 카드의 버튼을 누른 직후에만 부른다. job.scope.proposalSHA256을 그대로 보낸다.
    func approveScope(requestID: String, job: StudioDevJob) async throws -> StudioDevJob
    /// Paseo 개발 흐름 카드 조작(계약 flow). 사용자가 카드 버튼을 누른 직후에만 부른다. 서버가 workflow id를 채운다.
    func flow(requestID: String, job: StudioDevJob, action: String, input: [String: JSONValue]) async throws -> (job: StudioDevJob, result: StudioDevFlowResult)
    /// 카드 선택지(계약 flow_options). what은 models 또는 review_options. 읽기 전용이다.
    func flowOptions(job: StudioDevJob, what: String, provider: String?) async throws -> StudioDevFlowOptions
    /// 개발 기본값(계약 **개발 기본값**). 읽기 전용이다.
    func defaults() async throws -> StudioDevDefaults
    /// 세션의 질문·권한 요청에 답한다(계약 question). answers와 actionID 중 하나만 보낸다.
    func answer(requestID: String, job: StudioDevJob, questionID: String, answers: [String: String]?, actionID: String?) async throws -> StudioDevJob
    /// 지정된 개발팀장(계약 lead). 없으면 nil.
    func lead() async throws -> StudioDevLead?
    /// 기존 직원을 개발팀장으로 지정(계약 lead_set). 새로 고용은 기존 고용 화면(POST /hire, 템플릿 dev_lead)으로 한다.
    func setLead(requestID: String, profile: String) async throws -> StudioDevLead?
    /// 팀장 제안 수락·닫기(계약 proposal). action은 accept 또는 dismiss.
    func proposal(requestID: String, job: StudioDevJob, proposalID: String, action: String) async throws -> StudioDevJob
    /// lead 작업의 전송. to는 lead(팀장) 또는 paseo(세션에 직접).
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, to: String) async throws -> StudioDevJob
    // 세션 탭(계약 job.tabs). tab은 그 주제의 job.tabs 중 하나의 id이고, 주 세션이 아닌 탭에는 글만 보낸다.
    /// 탭 하나의 진행 기록과 그 세션의 대기 요청(StudioDevStatus.tabQuestions).
    func status(jobID: String, tab: String) async throws -> StudioDevStatus
    func send(requestID: String, job: StudioDevJob, text: String, tab: String) async throws -> StudioDevJob
    func answer(requestID: String, job: StudioDevJob, questionID: String, answers: [String: String]?, actionID: String?, tab: String) async throws -> StudioDevJob
    /// 그 주제의 작업 공간에 새 세션을 만든다(계약 tab_create). 새 탭 id를 함께 돌려준다.
    func createTab(requestID: String, job: StudioDevJob, prompt: String, model: String?, reasoning: String?) async throws -> (job: StudioDevJob, tab: String)
    /// 주 세션이 아닌 탭의 실행을 멈춘다(계약 tab_stop).
    func stopTab(requestID: String, job: StudioDevJob, tab: String) async throws -> StudioDevJob
    // 개발실 사진(계약 **개발실 사진**). images가 비면 위의 같은 이름 호출과 같다. 사진은 Paseo 세션으로 가는 글에만 싣는다.
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?, access: String?,
                images: [StudioDevImageUpload]) async throws -> StudioDevJob
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, to: String,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob
    func send(requestID: String, job: StudioDevJob, text: String, tab: String,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob
    func createTab(requestID: String, job: StudioDevJob, prompt: String, model: String?, reasoning: String?,
                   images: [StudioDevImageUpload]) async throws -> (job: StudioDevJob, tab: String)
    /// 세션 기록의 사진 하나(읽기 전용). tab이 nil이면 주 세션이다.
    func image(job: StudioDevJob, imageID: String, tab: String?) async throws -> StudioDevImage
}

/// 작업 VM 실행 조정자가 쓰는 서버 경계. 앱만 부르며 모델에는 노출되지 않는다.
protocol StudioExecutionClient: Sendable {
    /// 확정 범위 파일의 현재 내용(generation은 job.scope.generation).
    func seed(jobID: String, generation: String) async throws -> StudioDevSeed
    /// 도구 호출자 확인. 배정 ID(work) 또는 nil(실행 안 함).
    func caller(jobID: String, generation: String, session: String, toolUse: String) async throws -> String?
    /// 반출물 커밋. 같은 requestID는 같은 커밋이다. 실패하면 자동으로 다시 보내지 않는다.
    func apply(requestID: String, jobID: String, generation: String, files: [StudioDevFile]) async throws -> StudioDevApplied
}

extension StudioSessionClient {
    func deletionConnectionID() async -> UUID? { nil }
    func keptArtifactsText(topicID: String) async -> String? { nil }
    func delete(requestID: String, job: StudioDevJob, connectionID: UUID?) async throws {
        throw HejoError.unexpected("이 연결에서는 주제를 삭제할 수 없습니다.")
    }

    /// 작업이 아직 없는 담당도 고를 수 있게 서버가 목록 응답에 함께 싣는 실제 모델 목록. 기본 구현은 모른다고 답한다.
    func catalog(developer: String) async throws -> [StudioDevModel] { [] }
    /// 목록·모델·개발 준비 상태. 기본 구현은 준비 상태를 모른다(nil)고 답한다.
    func overview(developer: String) async throws -> StudioDevCatalog {
        StudioDevCatalog(jobs: try await jobs(developer: developer), models: try await catalog(developer: developer), readiness: nil)
    }
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?, access: String?) async throws -> StudioDevJob {
        try await create(requestID: requestID, developer: developer, beneficiary: beneficiary, target: target, title: title,
                         prompt: prompt, model: model, reasoning: reasoning)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, access: String?) async throws -> StudioDevJob {
        try await send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning)
    }
    func setAccess(requestID: String, job: StudioDevJob, access: String) async throws -> StudioDevJob {
        throw HejoError.unexpected("권한 모드를 바꿀 수 없음")
    }
    func approveScope(requestID: String, job: StudioDevJob) async throws -> StudioDevJob {
        throw HejoError.unexpected("범위를 승인할 수 없음")
    }
    func flow(requestID: String, job: StudioDevJob, action: String, input: [String: JSONValue]) async throws -> (job: StudioDevJob, result: StudioDevFlowResult) {
        throw HejoError.unexpected("개발 흐름을 조작할 수 없음")
    }
    func flowOptions(job: StudioDevJob, what: String, provider: String?) async throws -> StudioDevFlowOptions {
        throw HejoError.unexpected("개발 흐름 선택지를 읽을 수 없음")
    }
    func defaults() async throws -> StudioDevDefaults { throw HejoError.unexpected("개발 기본값을 읽을 수 없음") }
    func answer(requestID: String, job: StudioDevJob, questionID: String, answers: [String: String]?, actionID: String?) async throws -> StudioDevJob {
        throw HejoError.unexpected("질문에 답할 수 없음")
    }
    func lead() async throws -> StudioDevLead? { nil }
    func setLead(requestID: String, profile: String) async throws -> StudioDevLead? {
        throw HejoError.unexpected("개발팀장을 지정할 수 없음")
    }
    func proposal(requestID: String, job: StudioDevJob, proposalID: String, action: String) async throws -> StudioDevJob {
        throw HejoError.unexpected("제안을 처리할 수 없음")
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, to: String) async throws -> StudioDevJob {
        try await send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning)
    }
    func status(jobID: String, tab: String) async throws -> StudioDevStatus {
        throw HejoError.unexpected("탭 기록을 읽을 수 없음")
    }
    func send(requestID: String, job: StudioDevJob, text: String, tab: String) async throws -> StudioDevJob {
        throw HejoError.unexpected("탭에 보낼 수 없음")
    }
    func answer(requestID: String, job: StudioDevJob, questionID: String, answers: [String: String]?, actionID: String?, tab: String) async throws -> StudioDevJob {
        throw HejoError.unexpected("탭의 질문에 답할 수 없음")
    }
    func createTab(requestID: String, job: StudioDevJob, prompt: String, model: String?, reasoning: String?) async throws -> (job: StudioDevJob, tab: String) {
        throw HejoError.unexpected("새 탭을 만들 수 없음")
    }
    func stopTab(requestID: String, job: StudioDevJob, tab: String) async throws -> StudioDevJob {
        throw HejoError.unexpected("탭을 멈출 수 없음")
    }
    // 사진을 모르는 구현은 사진이 없을 때만 기존 호출로 보낸다.
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?, access: String?,
                images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        guard images.isEmpty else { throw HejoError.unexpected(Self.noPhotos) }
        return try await create(requestID: requestID, developer: developer, beneficiary: beneficiary, target: target,
                                title: title, prompt: prompt, model: model, reasoning: reasoning, access: access)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        guard images.isEmpty else { throw HejoError.unexpected(Self.noPhotos) }
        return try await send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, to: String,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        guard images.isEmpty else { throw HejoError.unexpected(Self.noPhotos) }
        return try await send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning, to: to)
    }
    func send(requestID: String, job: StudioDevJob, text: String, tab: String,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        guard images.isEmpty else { throw HejoError.unexpected(Self.noPhotos) }
        return try await send(requestID: requestID, job: job, text: text, tab: tab)
    }
    func createTab(requestID: String, job: StudioDevJob, prompt: String, model: String?, reasoning: String?,
                   images: [StudioDevImageUpload]) async throws -> (job: StudioDevJob, tab: String) {
        guard images.isEmpty else { throw HejoError.unexpected(Self.noPhotos) }
        return try await createTab(requestID: requestID, job: job, prompt: prompt, model: model, reasoning: reasoning)
    }
    func image(job: StudioDevJob, imageID: String, tab: String?) async throws -> StudioDevImage {
        throw HejoError.unexpected("사진을 읽을 수 없음")
    }
    static var noPhotos: String { "사진을 보낼 수 없음" }
}

/// archive·unarchive는 주제 보관과 보관 해제(계약 archive, unarchive)다.
enum StudioJobControl: String, Sendable { case pause, resume, cancel, complete, reopen, archive, unarchive }

/// 푸시 검토 경계. prepare와 status는 아무것도 푸시하지 않는다.
/// confirm은 사용자가 검토 화면의 최종 버튼을 누른 직후에만 부른다. 화면에 보인 승인 기록에 서명해 한 번 보내고,
/// 결과를 모르면 다시 보내지 않고 status로 확인한다. 말로 지시한 푸시는 이 화면을 거치지 않고 `ApprovalSigning`이 맡는다.
protocol PushReviewClient: Sendable {
    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioPushReview
    func confirm(_ review: StudioPushReview) async throws -> StudioDevPushResult
    func status(jobID: String) async throws -> StudioDevJob
}

/// 검토 화면이 보일 내용. 여기 보인 승인 기록(push.approval)을 그대로 서명한다.
struct StudioPushReview: Sendable {
    let job: StudioDevJob
    let push: StudioDevPush
    /// 검토할 때 이 Mac이 승인할 수 있었는지. 승인할 때 다시 확인한다.
    let enrollment: StudioEnrollment
    /// 검토를 받은 서버. 그 뒤 연결이 바뀌면 승인을 보내지 않는다.
    let serverID: String
}

/// PluginClient를 그대로 감싼 기본 구현. 판정과 재시도는 서버가 한다.
struct ServerStudioSessionClient: StudioSessionClient {
    let server: PluginClient
    func deletionConnectionID() async -> UUID? { server.connectionID }
    func dbEpoch() async throws -> String { try await server.health().dbEpoch }
    func keptArtifactsText(topicID: String) async -> String? {
        await TerminalModel.keptArtifactsText([ArtifactQuery(topicIDs: [topicID], scope: .pinned)], plugin: server)
    }
    func delete(requestID: String, job: StudioDevJob, connectionID: UUID?) async throws {
        guard server.connectionID == connectionID else { throw HejoError.unexpected("서버 연결이 바뀌었습니다.") }
        _ = try await server.deleteStudioJob(requestID: requestID, jobID: job.jobID, revision: job.revision)
    }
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
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?, access: String?) async throws -> StudioDevJob {
        try await server.createStudioJob(requestID: requestID, developer: developer, beneficiary: beneficiary, target: target,
                                         title: title, prompt: prompt, model: model, reasoning: reasoning, access: access)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, access: String?) async throws -> StudioDevJob {
        try await server.sendStudioJobMessage(requestID: requestID, jobID: job.jobID, revision: job.revision, text: text,
                                              model: model, reasoning: reasoning, access: access)
    }
    func setAccess(requestID: String, job: StudioDevJob, access: String) async throws -> StudioDevJob {
        try await server.setStudioJobAccess(requestID: requestID, jobID: job.jobID, revision: job.revision, access: access)
    }
    func approveScope(requestID: String, job: StudioDevJob) async throws -> StudioDevJob {
        guard let proposal = job.scope.proposalSHA256 else { throw HejoError.unexpected("승인할 제안 없음") }
        return try await server.approveStudioJobScope(requestID: requestID, jobID: job.jobID, revision: job.revision, proposalSHA256: proposal)
    }
    func flow(requestID: String, job: StudioDevJob, action: String, input: [String: JSONValue]) async throws -> (job: StudioDevJob, result: StudioDevFlowResult) {
        try await server.studioJobFlow(requestID: requestID, jobID: job.jobID, revision: job.revision, action: action, input: input)
    }
    func flowOptions(job: StudioDevJob, what: String, provider: String?) async throws -> StudioDevFlowOptions {
        try await server.studioJobFlowOptions(jobID: job.jobID, what: what, provider: provider)
    }
    func defaults() async throws -> StudioDevDefaults { try await server.studioDefaults() }
    func answer(requestID: String, job: StudioDevJob, questionID: String, answers: [String: String]?, actionID: String?) async throws -> StudioDevJob {
        try await server.answerStudioJobQuestion(requestID: requestID, jobID: job.jobID, revision: job.revision, questionID: questionID,
                                                 answers: answers, actionID: actionID)
    }
    func lead() async throws -> StudioDevLead? { try await server.studioJobLead() }
    func setLead(requestID: String, profile: String) async throws -> StudioDevLead? {
        try await server.setStudioJobLead(requestID: requestID, profile: profile)
    }
    func proposal(requestID: String, job: StudioDevJob, proposalID: String, action: String) async throws -> StudioDevJob {
        try await server.answerStudioJobProposal(requestID: requestID, jobID: job.jobID, revision: job.revision,
                                                 proposalID: proposalID, action: action)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, to: String) async throws -> StudioDevJob {
        try await server.sendStudioJobMessage(requestID: requestID, jobID: job.jobID, revision: job.revision, text: text,
                                              model: model, reasoning: reasoning, to: to)
    }
    func status(jobID: String, tab: String) async throws -> StudioDevStatus { try await server.studioJobStatus(jobID: jobID, tab: tab) }
    func send(requestID: String, job: StudioDevJob, text: String, tab: String) async throws -> StudioDevJob {
        try await server.sendStudioJobMessage(requestID: requestID, jobID: job.jobID, revision: job.revision, text: text, tab: tab)
    }
    func answer(requestID: String, job: StudioDevJob, questionID: String, answers: [String: String]?, actionID: String?, tab: String) async throws -> StudioDevJob {
        try await server.answerStudioJobQuestion(requestID: requestID, jobID: job.jobID, revision: job.revision, questionID: questionID,
                                                 answers: answers, actionID: actionID, tab: tab)
    }
    func createTab(requestID: String, job: StudioDevJob, prompt: String, model: String?, reasoning: String?) async throws -> (job: StudioDevJob, tab: String) {
        try await server.createStudioJobTab(requestID: requestID, jobID: job.jobID, revision: job.revision, prompt: prompt,
                                            model: model, reasoning: reasoning)
    }
    func stopTab(requestID: String, job: StudioDevJob, tab: String) async throws -> StudioDevJob {
        try await server.stopStudioJobTab(requestID: requestID, jobID: job.jobID, revision: job.revision, tab: tab)
    }
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?, access: String?,
                images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        try await server.createStudioJob(requestID: requestID, developer: developer, beneficiary: beneficiary, target: target,
                                         title: title, prompt: prompt, model: model, reasoning: reasoning, access: access,
                                         images: images)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        try await server.sendStudioJobMessage(requestID: requestID, jobID: job.jobID, revision: job.revision, text: text,
                                              model: model, reasoning: reasoning, images: images)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, to: String,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        try await server.sendStudioJobMessage(requestID: requestID, jobID: job.jobID, revision: job.revision, text: text,
                                              model: model, reasoning: reasoning, to: to, images: images)
    }
    func send(requestID: String, job: StudioDevJob, text: String, tab: String,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        try await server.sendStudioJobMessage(requestID: requestID, jobID: job.jobID, revision: job.revision, text: text,
                                              tab: tab, images: images)
    }
    func createTab(requestID: String, job: StudioDevJob, prompt: String, model: String?, reasoning: String?,
                   images: [StudioDevImageUpload]) async throws -> (job: StudioDevJob, tab: String) {
        try await server.createStudioJobTab(requestID: requestID, jobID: job.jobID, revision: job.revision, prompt: prompt,
                                            model: model, reasoning: reasoning, images: images)
    }
    func image(job: StudioDevJob, imageID: String, tab: String?) async throws -> StudioDevImage {
        try await server.studioJobImage(jobID: job.jobID, imageID: imageID, tab: tab)
    }
}

/// PluginClient를 그대로 감싼 실행 경계.
struct ServerStudioExecutionClient: StudioExecutionClient {
    let server: PluginClient
    func seed(jobID: String, generation: String) async throws -> StudioDevSeed {
        try await server.studioJobSeed(jobID: jobID, generation: generation)
    }
    func caller(jobID: String, generation: String, session: String, toolUse: String) async throws -> String? {
        try await server.studioJobCaller(jobID: jobID, generation: generation, session: session, toolUseID: toolUse)
    }
    func apply(requestID: String, jobID: String, generation: String, files: [StudioDevFile]) async throws -> StudioDevApplied {
        try await server.applyStudioJob(requestID: requestID, jobID: jobID, generation: generation, files: files)
    }
}

/// 설정 화면의 현재 서버 연결로 푸시 검토를 수행한다. 연결이 없으면 아무것도 보내지 않는다.
struct SettingsPushReviewClient: PushReviewClient {
    let resolve: @Sendable () async -> PluginClient?
    let signer: StudioConsentSigner?

    @MainActor init(model: AgentSettingsModel) {
        resolve = { [weak model] in await model?.studioClient() }
        signer = model.studioSigner
    }

    private func server() async throws -> ServerPushReviewClient {
        guard let client = await resolve() else { throw HejoError.unexpected("개발 서버 연결 없음") }
        guard let signer else { throw StudioConsentError.unavailable }
        return ServerPushReviewClient(server: client, signer: signer)
    }
    func prepare(requestID: String, job: StudioDevJob) async throws -> StudioPushReview {
        try await server().prepare(requestID: requestID, job: job)
    }
    func confirm(_ review: StudioPushReview) async throws -> StudioDevPushResult {
        // 연결이 없으면 보낸 것이 없다. 결과 불명으로 다루지 않는다.
        guard let server = try? await server() else { throw PushConfirmError.notSent }
        return try await server.confirm(review)
    }
    func status(jobID: String) async throws -> StudioDevJob { try await server().status(jobID: jobID) }
}

/// 앱 전체에서 하나인 작업 VM 실행 조정자. 설정 창이 다시 그려지거나 닫혀도 실행 중인 VM을 그대로 둔다.
/// 서버 연결은 호출마다 지금 설정 화면의 연결을 다시 얻는다. 연결이 없으면 아무것도 보내지 않고 실패한다.
@MainActor enum StudioDevelopmentHost {
    static let registry = StudioJobRegistry()
    static let connection = StudioConnectionSlot()
    static let runner = StudioDevelopmentRunner(launcher: StudioRegistryLauncher(registry: registry),
                                                execution: SlotStudioExecutionClient(slot: connection))

    /// 설정 화면의 연결을 실행 조정자에 알리고 그 조정자를 돌려준다(같은 값으로 여러 번 불러도 된다).
    static func runner(for model: AgentSettingsModel) -> StudioDevelopmentRunner {
        connection.set { [weak model] in await model?.studioClient() }
        return runner
    }

    /// 앱 종료. 모든 작업 VM을 끝낸다.
    static func stopAll() async { await runner.stopAll() }
}

final class StudioConnectionSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var resolve: (@Sendable () async -> PluginClient?)?
    func set(_ value: @escaping @Sendable () async -> PluginClient?) { lock.withLock { resolve = value } }
    func client() async -> PluginClient? { await lock.withLock({ resolve })?() }
}

struct SlotStudioExecutionClient: StudioExecutionClient {
    let slot: StudioConnectionSlot
    private func server() async throws -> ServerStudioExecutionClient {
        guard let client = await slot.client() else { throw HejoError.unexpected("개발 서버 연결 없음") }
        return ServerStudioExecutionClient(server: client)
    }
    func seed(jobID: String, generation: String) async throws -> StudioDevSeed {
        try await server().seed(jobID: jobID, generation: generation)
    }
    func caller(jobID: String, generation: String, session: String, toolUse: String) async throws -> String? {
        try await server().caller(jobID: jobID, generation: generation, session: session, toolUse: toolUse)
    }
    func apply(requestID: String, jobID: String, generation: String, files: [StudioDevFile]) async throws -> StudioDevApplied {
        try await server().apply(requestID: requestID, jobID: jobID, generation: generation, files: files)
    }
}

/// Paseo 개발 흐름 카드(Studio/Workflow)가 쓰는 조작 경계. 개발실 화면 모델(Studio/Workspace)이 구현한다.
/// 각 함수는 사용자가 카드의 버튼을 누른 직후에만 불린다. 실패하면 nil·false를 돌려주고 화면 모델이 오류를 표시한다.
@MainActor
protocol StudioFlowActions: AnyObject {
    /// 계약 flow 명령. action·input은 계약의 허용 목록과 플러그인 입력 키 그대로다.
    func flow(_ action: String, input: [String: JSONValue]) async -> StudioDevFlowResult?
    /// 계약 flow_options(읽기 전용).
    func flowOptions(what: String, provider: String?) async -> StudioDevFlowOptions?
    /// 시작 카드의 처음 값(개발 기본값). 카드가 열릴 때 읽고, 읽지 못하면 nil이다.
    func startDefaults() async -> StudioDevDefaults.Values?
    /// 계약 question. answers와 actionID 중 하나만 보낸다.
    func answer(questionID: String, answers: [String: String]?, actionID: String?) async -> Bool
    /// 푸시 승인 카드의 버튼: 채팅창 상단 푸시 버튼과 같은 검토 화면을 연다(카드는 직접 푸시하지 않는다).
    func openPushReview()
    /// 팀장 제안 카드의 수락·닫기(계약 proposal). 성공하면 true.
    func proposal(_ proposalID: String, action: String) async -> Bool
    /// grant 제안 수락 뒤: 기존 라이브러리 등록·부여 화면을 개발실 안 시트로 연다. 카드가 직접 부여하지 않는다.
    func openGrant(_ proposal: StudioDevProposal)
}

/// 기본 구현: 제안을 처리하지 못한다. 개발실 화면 모델이 실제 구현으로 덮는다(요구 사항이므로 동적 호출된다).
extension StudioFlowActions {
    func proposal(_ proposalID: String, action: String) async -> Bool { false }
    func openGrant(_ proposal: StudioDevProposal) {}
}
