import Foundation
import HejoCore

/// 설정 화면의 현재 서버 연결을 요청마다 다시 얻어 `ServerStudioSessionClient`로 넘긴다.
/// 연결이 없거나 담당·서버가 바뀐 중이면 아무것도 보내지 않고 결과 불명 오류를 낸다(같은 request_id를 남긴다).
struct SettingsStudioSessionClient: StudioSessionClient {
    let resolve: @Sendable () async -> PluginClient?

    init(resolve: @escaping @Sendable () async -> PluginClient?) { self.resolve = resolve }

    @MainActor init(model: AgentSettingsModel) {
        resolve = { [weak model] in await model?.studioClient() }
    }

    private func server() async throws -> ServerStudioSessionClient {
        guard let client = await resolve() else { throw HejoError.unexpected("개발 서버 연결 없음") }
        return ServerStudioSessionClient(server: client)
    }

    func deletionConnectionID() async -> UUID? { await resolve()?.connectionID }
    func dbEpoch() async throws -> String { try await server().dbEpoch() }
    func keptArtifactsText(topicID: String) async -> String? {
        // `nil`은 '남는 것이 없다'는 답이다. 서버를 얻지 못한 때와 섞지 않는다.
        guard let server = try? await server() else { return TerminalModel.keptArtifactsUnknown }
        return await server.keptArtifactsText(topicID: topicID)
    }
    func delete(requestID: String, job: StudioDevJob, connectionID: UUID?) async throws {
        try await server().delete(requestID: requestID, job: job, connectionID: connectionID)
    }
    func jobs(developer: String) async throws -> [StudioDevJob] { try await server().jobs(developer: developer) }
    func catalog(developer: String) async throws -> [StudioDevModel] { try await server().catalog(developer: developer) }
    func overview(developer: String) async throws -> StudioDevCatalog { try await server().overview(developer: developer) }
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?) async throws -> StudioDevJob {
        try await server().create(requestID: requestID, developer: developer, beneficiary: beneficiary, target: target,
                                  title: title, prompt: prompt, model: model, reasoning: reasoning)
    }
    func status(jobID: String) async throws -> StudioDevStatus { try await server().status(jobID: jobID) }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?) async throws -> StudioDevJob {
        try await server().send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning)
    }
    func compact(requestID: String, job: StudioDevJob) async throws -> StudioDevJob {
        try await server().compact(requestID: requestID, job: job)
    }
    func control(_ command: StudioJobControl, requestID: String, job: StudioDevJob) async throws -> StudioDevJob {
        try await server().control(command, requestID: requestID, job: job)
    }
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?, access: String?) async throws -> StudioDevJob {
        try await server().create(requestID: requestID, developer: developer, beneficiary: beneficiary, target: target,
                                  title: title, prompt: prompt, model: model, reasoning: reasoning, access: access)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, access: String?) async throws -> StudioDevJob {
        try await server().send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning, access: access)
    }
    func setAccess(requestID: String, job: StudioDevJob, access: String) async throws -> StudioDevJob {
        try await server().setAccess(requestID: requestID, job: job, access: access)
    }
    func approveScope(requestID: String, job: StudioDevJob) async throws -> StudioDevJob {
        try await server().approveScope(requestID: requestID, job: job)
    }
    func flow(requestID: String, job: StudioDevJob, action: String, input: [String: JSONValue]) async throws -> (job: StudioDevJob, result: StudioDevFlowResult) {
        try await server().flow(requestID: requestID, job: job, action: action, input: input)
    }
    func flowOptions(job: StudioDevJob, what: String, provider: String?) async throws -> StudioDevFlowOptions {
        try await server().flowOptions(job: job, what: what, provider: provider)
    }
    func defaults() async throws -> StudioDevDefaults { try await server().defaults() }
    func answer(requestID: String, job: StudioDevJob, questionID: String, answers: [String: String]?, actionID: String?) async throws -> StudioDevJob {
        try await server().answer(requestID: requestID, job: job, questionID: questionID, answers: answers, actionID: actionID)
    }
    func lead() async throws -> StudioDevLead? { try await server().lead() }
    func setLead(requestID: String, profile: String) async throws -> StudioDevLead? {
        try await server().setLead(requestID: requestID, profile: profile)
    }
    func proposal(requestID: String, job: StudioDevJob, proposalID: String, action: String) async throws -> StudioDevJob {
        try await server().proposal(requestID: requestID, job: job, proposalID: proposalID, action: action)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, to: String) async throws -> StudioDevJob {
        try await server().send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning, to: to)
    }
    func status(jobID: String, tab: String) async throws -> StudioDevStatus { try await server().status(jobID: jobID, tab: tab) }
    func send(requestID: String, job: StudioDevJob, text: String, tab: String) async throws -> StudioDevJob {
        try await server().send(requestID: requestID, job: job, text: text, tab: tab)
    }
    func answer(requestID: String, job: StudioDevJob, questionID: String, answers: [String: String]?, actionID: String?, tab: String) async throws -> StudioDevJob {
        try await server().answer(requestID: requestID, job: job, questionID: questionID, answers: answers, actionID: actionID, tab: tab)
    }
    func createTab(requestID: String, job: StudioDevJob, prompt: String, model: String?, reasoning: String?) async throws -> (job: StudioDevJob, tab: String) {
        try await server().createTab(requestID: requestID, job: job, prompt: prompt, model: model, reasoning: reasoning)
    }
    func stopTab(requestID: String, job: StudioDevJob, tab: String) async throws -> StudioDevJob {
        try await server().stopTab(requestID: requestID, job: job, tab: tab)
    }
    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?, access: String?,
                images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        try await server().create(requestID: requestID, developer: developer, beneficiary: beneficiary, target: target,
                                  title: title, prompt: prompt, model: model, reasoning: reasoning, access: access,
                                  images: images)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        try await server().send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning, images: images)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, to: String,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        try await server().send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning, to: to,
                                images: images)
    }
    func send(requestID: String, job: StudioDevJob, text: String, tab: String,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        try await server().send(requestID: requestID, job: job, text: text, tab: tab, images: images)
    }
    func createTab(requestID: String, job: StudioDevJob, prompt: String, model: String?, reasoning: String?,
                   images: [StudioDevImageUpload]) async throws -> (job: StudioDevJob, tab: String) {
        try await server().createTab(requestID: requestID, job: job, prompt: prompt, model: model, reasoning: reasoning,
                                     images: images)
    }
    func image(job: StudioDevJob, imageID: String, tab: String?) async throws -> StudioDevImage {
        try await server().image(job: job, imageID: imageID, tab: tab)
    }
}
