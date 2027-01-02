import Foundation
import HejoCore
@testable import HejoApp

/// 열릴 때까지 기다리게 하는 문. 응답 지연·늦은 응답을 흉내 낸다.
actor StudioGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// 호출을 기록하고 결과·실패·지연을 미리 정해 두는 가짜 개발 작업 서버.
actor FakeStudioSessionClient: StudioSessionClient {
    struct Call: Equatable, Sendable {
        var command: String
        var requestID: String? = nil
        var jobID: String? = nil
        var model: String? = nil
        var reasoning: String? = nil
        var text: String? = nil
        var developer: String? = nil
        var beneficiary: String? = nil
        var target: String? = nil
        var access: String? = nil
        var revision: Int? = nil
        var action: String? = nil
        var input: [String: JSONValue]? = nil
        var what: String? = nil
        var provider: String? = nil
        var questionID: String? = nil
        var answers: [String: String]? = nil
        var actionID: String? = nil
        var to: String? = nil
        var profile: String? = nil
        var proposalID: String? = nil
        var tab: String? = nil
    }

    // MARK: 세션 탭

    /// 탭 status의 결과. 키는 "<job_id>#<tab>"이고 마지막 하나는 계속 쓴다. 없으면 알려진 작업으로 빈 기록을 만든다.
    func scriptTabStatus(_ jobID: String, tab: String, _ result: Result<StudioDevStatus, any Error>) {
        statuses[jobID + "#" + tab, default: []].append(result)
    }

    /// tab_create가 돌려줄 새 탭 id. 작업은 script("tab_create", …)다.
    private var createdTabs: [String] = []
    func scriptCreatedTab(_ id: String) { createdTabs.append(id) }

    func status(jobID: String, tab: String) async throws -> StudioDevStatus {
        calls.append(Call(command: "status", jobID: jobID, tab: tab))
        let key = jobID + "#" + tab
        await pass("status:" + key)
        guard var queue = statuses[key], !queue.isEmpty else {
            let job = known[jobID] ?? lists.values.flatMap { $0 }.first { $0.jobID == jobID }
            guard let job else { throw HejoError.notFound(.topic, ServerMessage()) }
            return StudioFixture.tabStatus(job, tab: tab)
        }
        let result = queue.count > 1 ? queue.removeFirst() : queue[0]
        statuses[key] = queue
        return try result.get()
    }

    func send(requestID: String, job: StudioDevJob, text: String, tab: String) async throws -> StudioDevJob {
        calls.append(Call(command: "message", requestID: requestID, jobID: job.jobID, text: text, revision: job.revision, tab: tab))
        await pass("message")
        return try next("message")
    }

    func answer(requestID: String, job: StudioDevJob, questionID: String, answers: [String: String]?, actionID: String?,
                tab: String) async throws -> StudioDevJob {
        calls.append(Call(command: "question", requestID: requestID, jobID: job.jobID, revision: job.revision,
                          questionID: questionID, answers: answers, actionID: actionID, tab: tab))
        await pass("question")
        return try next("question")
    }

    func createTab(requestID: String, job: StudioDevJob, prompt: String, model: String?,
                   reasoning: String?) async throws -> (job: StudioDevJob, tab: String) {
        calls.append(Call(command: "tab_create", requestID: requestID, jobID: job.jobID, model: model, reasoning: reasoning,
                          text: prompt, revision: job.revision))
        await pass("tab_create")
        let updated = try next("tab_create")
        return (updated, createdTabs.isEmpty ? "tab-new" : createdTabs.removeFirst())
    }

    func stopTab(requestID: String, job: StudioDevJob, tab: String) async throws -> StudioDevJob {
        calls.append(Call(command: "tab_stop", requestID: requestID, jobID: job.jobID, revision: job.revision, tab: tab))
        await pass("tab_stop")
        return try next("tab_stop")
    }

    // MARK: 개발실 사진

    /// 사진을 실은 호출마다 (명령, 사진 mime 목록). 사진이 없던 호출도 빈 목록으로 남는다.
    private(set) var photoCalls: [(command: String, mimes: [String])] = []
    /// image 명령이 돌려줄 사진(사진 id → 바이트). 없으면 404다.
    private var images: [String: Data] = [:]
    private(set) var imageCalls: [(imageID: String, tab: String?)] = []
    func scriptImage(_ id: String, _ data: Data) { images[id] = data }

    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?, access: String?,
                images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        photoCalls.append(("create", images.map(\.mime)))
        return try await create(requestID: requestID, developer: developer, beneficiary: beneficiary, target: target,
                                title: title, prompt: prompt, model: model, reasoning: reasoning, access: access)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        photoCalls.append(("message", images.map(\.mime)))
        return try await send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning)
    }
    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, to: String,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        photoCalls.append(("message:" + to, images.map(\.mime)))
        return try await send(requestID: requestID, job: job, text: text, model: model, reasoning: reasoning, to: to)
    }
    func send(requestID: String, job: StudioDevJob, text: String, tab: String,
              images: [StudioDevImageUpload]) async throws -> StudioDevJob {
        photoCalls.append(("message#" + tab, images.map(\.mime)))
        return try await send(requestID: requestID, job: job, text: text, tab: tab)
    }
    func createTab(requestID: String, job: StudioDevJob, prompt: String, model: String?, reasoning: String?,
                   images: [StudioDevImageUpload]) async throws -> (job: StudioDevJob, tab: String) {
        photoCalls.append(("tab_create", images.map(\.mime)))
        return try await createTab(requestID: requestID, job: job, prompt: prompt, model: model, reasoning: reasoning)
    }
    func image(job: StudioDevJob, imageID: String, tab: String?) async throws -> StudioDevImage {
        imageCalls.append((imageID, tab))
        guard let data = images[imageID] else { throw HejoError.notFound(.topic, ServerMessage()) }
        return StudioDevImage(id: imageID, name: "image.png", mime: "image/png", size: data.count, data: data)
    }

    // MARK: 개발팀장

    private var currentLead: StudioDevLead?
    private var leadResults: [Result<StudioDevLead?, any Error>] = []
    func setLead(_ value: StudioDevLead?) { currentLead = value }
    /// lead_set의 결과. 성공하면 list의 lead도 그 값이 된다.
    func scriptLead(_ result: Result<StudioDevLead?, any Error>) { leadResults.append(result) }

    func lead() async throws -> StudioDevLead? { currentLead }

    func setLead(requestID: String, profile: String) async throws -> StudioDevLead? {
        calls.append(Call(command: "lead_set", requestID: requestID, profile: profile))
        await pass("lead_set")
        guard !leadResults.isEmpty else { throw HejoError.http(status: 500, ServerMessage()) }
        let value = try leadResults.removeFirst().get()
        currentLead = value
        return value
    }

    func proposal(requestID: String, job: StudioDevJob, proposalID: String, action: String) async throws -> StudioDevJob {
        calls.append(Call(command: "proposal", requestID: requestID, jobID: job.jobID, revision: job.revision,
                          action: action, proposalID: proposalID))
        await pass("proposal")
        return try next("proposal")
    }

    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?, to: String) async throws -> StudioDevJob {
        calls.append(Call(command: "message", requestID: requestID, jobID: job.jobID, model: model, reasoning: reasoning,
                          text: text, to: to))
        await pass("message")
        return try next("message")
    }

    /// flow 명령의 result. 차례로 한 번씩 쓴다(job은 script("flow", …)).
    private var flowResults: [StudioDevFlowResult] = []
    private var options: [Result<StudioDevFlowOptions, any Error>] = []
    func scriptFlowResult(_ result: StudioDevFlowResult) { flowResults.append(result) }
    func scriptOptions(_ result: Result<StudioDevFlowOptions, any Error>) { options.append(result) }

    func flow(requestID: String, job: StudioDevJob, action: String, input: [String: JSONValue]) async throws -> (job: StudioDevJob, result: StudioDevFlowResult) {
        calls.append(Call(command: "flow", requestID: requestID, jobID: job.jobID, revision: job.revision, action: action, input: input))
        await pass("flow")
        let updated = try next("flow")
        let result = flowResults.isEmpty ? StudioFixture.flowResult(ok: true, detail: "") : flowResults.removeFirst()
        return (updated, result)
    }

    func flowOptions(job: StudioDevJob, what: String, provider: String?) async throws -> StudioDevFlowOptions {
        calls.append(Call(command: "flow_options", jobID: job.jobID, what: what, provider: provider))
        await pass("flow_options")
        guard !options.isEmpty else { throw HejoError.http(status: 500, ServerMessage()) }
        return try options.removeFirst().get()
    }

    /// 개발 기본값. nil이면 읽지 못한다.
    private var startDefaults: StudioDevDefaults?
    func setDefaults(_ values: StudioDevDefaults.Values) { startDefaults = StudioDevDefaults(values: values, revision: 0) }

    func defaults() async throws -> StudioDevDefaults {
        calls.append(Call(command: "defaults"))
        guard let startDefaults else { throw HejoError.http(status: 500, ServerMessage()) }
        return startDefaults
    }

    func answer(requestID: String, job: StudioDevJob, questionID: String, answers: [String: String]?, actionID: String?) async throws -> StudioDevJob {
        calls.append(Call(command: "question", requestID: requestID, jobID: job.jobID, revision: job.revision,
                          questionID: questionID, answers: answers, actionID: actionID))
        await pass("question")
        return try next("question")
    }

    private(set) var calls: [Call] = []
    private var lists: [String: [StudioDevJob]] = [:]
    private var results: [String: [Result<StudioDevJob, any Error>]] = [:]
    private var statuses: [String: [Result<StudioDevStatus, any Error>]] = [:]
    private var gates: [String: [StudioGate]] = [:]

    /// list 응답의 개발 준비 상태. nil이면 readiness가 없는 이전 서버 응답이다.
    private var readiness: StudioDevReadiness?
    /// list 응답의 models(작업이 없어도 고를 수 있는 목록).
    private var listModels: [StudioDevModel] = []

    func setJobs(_ jobs: [StudioDevJob], developer: String = "dev") { lists[developer] = jobs }

    private var connection = UUID()
    func deletionConnectionID() async -> UUID? { connection }
    func keptArtifactsText(topicID: String) async -> String? { "남는 것: \(topicID)" }
    func reconnect() { connection = UUID() }
    /// 서버의 DB 번호. 값이 바뀌면 다른 서버이고, 실패면 확인할 수 없는 서버다.
    private var epoch: Result<String, any Error> = .success("epoch-1")
    func setEpoch(_ value: Result<String, any Error>) { epoch = value }
    func dbEpoch() async throws -> String { try epoch.get() }
    private var deleteFailure: (error: any Error, committed: Bool)?
    func failDeletion(_ error: any Error, committed: Bool = false) { deleteFailure = (error, committed) }

    func delete(requestID: String, job: StudioDevJob, connectionID: UUID?) async throws {
        calls.append(Call(command: "delete", requestID: requestID, jobID: job.jobID, revision: job.revision))
        guard connection == connectionID else { throw HejoError.unexpected("연결 변경") }
        await pass("delete")
        if deleteFailure?.committed != false {
            lists[job.developer]?.removeAll { $0.jobID == job.jobID }
        }
        if let deleteFailure { throw deleteFailure.error }
    }
    func setReadiness(_ value: StudioDevReadiness?) { readiness = value }
    func setListModels(_ models: [StudioDevModel]) { listModels = models }
    /// command는 create, message, compact 또는 제어 명령 이름이다. 결과는 차례로 한 번씩 쓴다.
    func script(_ command: String, _ result: Result<StudioDevJob, any Error>) { results[command, default: []].append(result) }
    func scriptStatus(_ jobID: String, _ result: Result<StudioDevStatus, any Error>) { statuses[jobID, default: []].append(result) }
    /// 다음 한 번의 호출을 문이 열릴 때까지 붙잡는다. 키는 명령 이름 또는 "status:<job_id>", "list:<developer>".
    func hold(_ key: String, _ gate: StudioGate) { gates[key, default: []].append(gate) }

    func count(_ command: String) -> Int { calls.filter { $0.command == command }.count }

    private func pass(_ key: String) async {
        guard var queue = gates[key], !queue.isEmpty else { return }
        let gate = queue.removeFirst()
        gates[key] = queue
        await gate.wait()
    }

    private func next(_ command: String) throws -> StudioDevJob {
        guard var queue = results[command], !queue.isEmpty else { throw HejoError.http(status: 500, ServerMessage()) }
        let result = queue.removeFirst()
        results[command] = queue
        let job = try result.get()
        known[job.jobID] = job
        return job
    }

    /// 명령이 마지막으로 돌려준 작업. 정해 둔 status가 없으면 이 값으로 상태를 만든다.
    private var known: [String: StudioDevJob] = [:]

    func jobs(developer: String) async throws -> [StudioDevJob] {
        calls.append(Call(command: "list", developer: developer))
        let result = lists[developer] ?? []
        await pass("list:" + developer)
        return result
    }

    func overview(developer: String) async throws -> StudioDevCatalog {
        StudioDevCatalog(jobs: try await jobs(developer: developer), models: listModels, readiness: readiness, lead: currentLead)
    }

    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?) async throws -> StudioDevJob {
        try await create(requestID: requestID, developer: developer, beneficiary: beneficiary, target: target, title: title,
                         prompt: prompt, model: model, reasoning: reasoning, access: nil)
    }

    func create(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                prompt: String, model: String?, reasoning: String?, access: String?) async throws -> StudioDevJob {
        calls.append(Call(command: "create", requestID: requestID, model: model, reasoning: reasoning, text: prompt,
                          developer: developer, beneficiary: beneficiary, target: target, access: access))
        await pass("create")
        return try next("create")
    }

    func setAccess(requestID: String, job: StudioDevJob, access: String) async throws -> StudioDevJob {
        calls.append(Call(command: "access", requestID: requestID, jobID: job.jobID, access: access))
        await pass("access")
        return try next("access")
    }

    func approveScope(requestID: String, job: StudioDevJob) async throws -> StudioDevJob {
        calls.append(Call(command: "approve_scope", requestID: requestID, jobID: job.jobID, text: job.scope.proposalSHA256))
        await pass("approve_scope")
        return try next("approve_scope")
    }

    private var heldRead: CheckedContinuation<StudioDevStatus, Never>?
    private var holdNext = false
    func delayOne() { holdNext = true }
    func reading() -> Bool { heldRead != nil }
    func releaseOne(_ j: StudioDevJob) { releaseStatus(StudioFixture.status(j)) }
    func releaseStatus(_ status: StudioDevStatus) {
        heldRead?.resume(returning: status)
        heldRead = nil
    }
    func status(jobID: String) async throws -> StudioDevStatus {
        if holdNext {
            holdNext = false
            return await withCheckedContinuation { heldRead = $0 }
        }
        calls.append(Call(command: "status", jobID: jobID))
        await pass("status:" + jobID)
        guard var queue = statuses[jobID], !queue.isEmpty else {
            let job = known[jobID] ?? lists.values.flatMap { $0 }.first { $0.jobID == jobID }
            guard let job else { throw HejoError.notFound(.topic, ServerMessage()) }
            return StudioFixture.status(job)
        }
        let result = queue.count > 1 ? queue.removeFirst() : queue[0]
        statuses[jobID] = queue
        return try result.get()
    }

    func send(requestID: String, job: StudioDevJob, text: String, model: String?, reasoning: String?) async throws -> StudioDevJob {
        calls.append(Call(command: "message", requestID: requestID, jobID: job.jobID, model: model, reasoning: reasoning, text: text,
                          revision: job.revision))
        await pass("message")
        return try next("message")
    }

    func compact(requestID: String, job: StudioDevJob) async throws -> StudioDevJob {
        calls.append(Call(command: "compact", requestID: requestID, jobID: job.jobID))
        await pass("compact")
        return try next("compact")
    }

    func control(_ command: StudioJobControl, requestID: String, job: StudioDevJob) async throws -> StudioDevJob {
        calls.append(Call(command: command.rawValue, requestID: requestID, jobID: job.jobID))
        await pass(command.rawValue)
        return try next(command.rawValue)
    }
}

/// 실제 응답 모양(JSON)에서 만든 작업 값. HejoCore의 공개 타입은 디코딩으로만 만든다.
enum StudioFixture {
    static let modelA = StudioDevModel(id: "model-a", label: "Model A",
        reasoning: [.init(id: "low", label: "Low"), .init(id: "high", label: "High")], defaultReasoning: "high")
    static let modelB = StudioDevModel(id: "model-b", label: "Model B", reasoning: [.init(id: "medium", label: "Medium")],
                                       defaultReasoning: nil)
    static let waiting = ["status", "message", "cancel", "compact", "complete", "prepare_push"]
    static let running = ["status", "message", "pause", "cancel"]

    private struct Seed: Encodable {
        let job_id, request_id: String
        let revision: Int
        let developer, beneficiary, target, title, preview, state: String
        let busy, completed: Bool
        let capabilities: [String]
        let model, reasoning: String?
        let models: [StudioDevModel]
        let usage: StudioDevUsage?
        let session, workflow: String?
        /// nil이면 싣지 않는다(이전 서버 응답, develop으로 읽힌다).
        let mode, topic_id: String?
        /// nil이면 싣지 않는다(이전 서버 응답, approve·none으로 읽힌다).
        let access: String?
        let scope: StudioDevScope?
        let updated_at: String
    }

    static func job(_ id: String, revision: Int = 0, requestID: String? = nil, title: String? = nil,
                    state: String = "waiting", busy: Bool = false, completed: Bool = false,
                    capabilities: [String] = waiting, model: String? = "model-a", reasoning: String? = nil,
                    models: [StudioDevModel] = [modelA, modelB], usage: StudioDevUsage? = nil,
                    developer: String = "dev", mode: String? = nil,
                    topicID: String? = nil, access: String? = nil, scope: StudioDevScope? = nil) -> StudioDevJob {
        let seed = Seed(job_id: id, request_id: requestID ?? "req-" + id, revision: revision, developer: developer,
                        beneficiary: "helper", target: "tool", title: title ?? "작업 " + id, preview: "미리보기 " + id,
                        state: state, busy: busy, completed: completed, capabilities: capabilities, model: model,
                        reasoning: reasoning, models: models, usage: usage, session: nil, workflow: nil,
                        mode: mode, topic_id: topicID, access: access, scope: scope,
                        updated_at: "2026-01-01T00:00:00Z")
        // swiftlint:disable:next force_try
        return try! JSONDecoder().decode(StudioDevJob.self, from: JSONEncoder().encode(seed))
    }

    private struct StatusSeed: Encodable {
        struct Item: Encodable { let seq: Int; let kind, actor, summary: String }
        struct Changes: Encodable { let files, commits: [String] }
        let job: StudioDevJob
        let timeline: [Item]
        let changes: Changes
    }

    static func status(_ job: StudioDevJob, timeline: [(Int, String, String, String)] = [],
                       files: [String] = [], commits: [String] = []) -> StudioDevStatus {
        let seed = StatusSeed(job: job, timeline: timeline.map { .init(seq: $0.0, kind: $0.1, actor: $0.2, summary: $0.3) },
                              changes: .init(files: files, commits: commits))
        // swiftlint:disable:next force_try
        return try! JSONDecoder().decode(StudioDevStatus.self, from: JSONEncoder().encode(seed))
    }

    /// 계약 예시(studio-jobs-post-list-chat.json) 모양의 대화 모드 작업. models는 비고 모델·추론·사용률은 null이다.
    static func chat(_ id: String, title: String? = nil, state: String = "waiting", busy: Bool = false,
                     capabilities: [String] = ["status", "message", "complete", "cancel"]) -> StudioDevJob {
        job(id, title: title, state: state, busy: busy, capabilities: capabilities, model: nil, reasoning: nil,
            models: [], usage: nil, mode: "chat", topicID: "topic-" + id)
    }

    static func readiness(_ state: String, message: String = "개발 준비가 안 돼 일반 대화로 도와드려요.",
                          guide: String? = "https://example.com/guide") -> StudioDevReadiness {
        StudioDevReadiness(state: state, message: message, guideURL: guide)
    }

    /// 파일 범위. proposed는 지문을 갖고, approved는 세대를 갖는다.
    static func proposed(_ files: [String] = ["tools/excel/analyze.py", "tools/excel/test_analyze.py"],
                         reason: String? = "엑셀 분석 도구와 시험", problem: String? = nil) -> StudioDevScope {
        StudioDevScope(state: "proposed", files: files, reason: reason, generation: nil,
                       proposalSHA256: String(repeating: "e", count: 64), problem: problem)
    }

    static func approved(_ files: [String] = ["tools/excel/analyze.py", "tools/excel/test_analyze.py"],
                         generation: String = "gen-1") -> StudioDevScope {
        StudioDevScope(state: "approved", files: files, reason: "엑셀 분석 도구와 시험", generation: generation,
                       proposalSHA256: String(repeating: "e", count: 64), problem: nil)
    }

    // MARK: Paseo 작업(runtime paseo)

    static let paseoCapabilities = ["status", "message", "pause", "cancel", "compact", "prepare_push", "flow", "flow_options", "question"]

    /// 계약 예시(studio-jobs-post-status-flow.json) 모양의 흐름. 값은 시험용 합성 값이다.
    static func flowObject(status: String = "active", detail: String = "첫 작업을 기다리고 있습니다.") -> [String: Any] {
        ["workflow_id": "wf-1", "contract": 12, "mode": "undecided", "method": NSNull(), "phase": "plan",
         "status": status, "progress": "active", "detail": detail, "brainstorm": false, "federation_available": true,
         "start": ["scope": "엑셀 분석", "wait": [String](), "choice": NSNull()] as [String: Any],
         "selection": NSNull(), "held": NSNull(), "plan_review": NSNull(), "review_selection": NSNull(),
         "follow_up": NSNull(), "push_state": NSNull()]
    }

    static func question(_ id: String = "q-1", kind: String = "question") -> [String: Any] {
        ["id": id, "kind": kind, "title": "확인이 필요해요",
         "questions": kind == "question" ? [["question": "어느 시트를 분석할까요?", "header": "시트", "multi_select": false,
                                             "options": [["label": "첫 시트", "description": NSNull()]]] as [String: Any]] : [],
         "actions": kind == "question" ? [] : [["id": "allow", "label": "허용", "behavior": "allow"]]]
    }

    /// Paseo 작업. flow가 nil이면 흐름 플러그인이 없는 서버(flow_note가 있을 수 있다)다.
    static func paseo(_ id: String, revision: Int = 0, title: String? = nil, state: String = "waiting", busy: Bool = false,
                      completed: Bool = false, capabilities: [String] = paseoCapabilities,
                      flow: [String: Any]? = flowObject(), flowNote: String? = nil,
                      questions: [[String: Any]] = []) -> StudioDevJob {
        let base = job(id, revision: revision, title: title, state: state, busy: busy, completed: completed,
                       capabilities: capabilities, mode: "develop", access: "approve", scope: nil)
        // swiftlint:disable force_try force_cast
        var object = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as! [String: Any]
        object["runtime"] = "paseo"
        object["flow"] = flow ?? NSNull()
        object["flow_note"] = flowNote ?? NSNull()
        object["questions"] = questions
        return try! JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: object))
        // swiftlint:enable force_try force_cast
    }

    // MARK: 개발팀장 작업(mode lead)

    static let leadPerson = StudioDevLead(profile: "dev", displayName: "개발팀장")
    static let leadCapabilities = paseoCapabilities + ["proposal"]

    static func proposal(_ id: String = "prop-1", kind: String = "grant", state: String = "open") -> [String: Any] {
        ["id": id, "kind": kind, "state": state, "title": kind == "grant" ? "도우미에게 도구 부여" : "도우미에게 시험 과제",
         "data": kind == "grant" ? ["beneficiary": "helper", "target": "tool", "summary": "엑셀 분석 도구"]
                                 : ["beneficiary": "helper", "task": "시트 목록을 알려 줘"]]
    }

    /// 계약 예시(studio-jobs-post-status-lead.json) 모양의 lead 작업. session이 nil이면 아직 발주 전이다.
    static func leadJob(_ id: String, revision: Int = 0, title: String? = nil, completed: Bool = false,
                        capabilities: [String] = leadCapabilities, session: String? = nil, attention: String? = nil,
                        proposals: [[String: Any]] = [], models: [StudioDevModel]? = nil,
                        topicID: String? = nil) -> StudioDevJob {
        let base = paseo(id, revision: revision, title: title, completed: completed, capabilities: capabilities,
                         flow: session == nil ? nil : flowObject())
        // swiftlint:disable force_try force_cast
        var object = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as! [String: Any]
        object["mode"] = "lead"
        object["session"] = session ?? NSNull()
        object["lead"] = ["profile": leadPerson.profile, "display_name": leadPerson.displayName]
        object["attention"] = attention ?? NSNull()
        object["proposals"] = proposals
        if let topicID { object["topic_id"] = topicID }
        if let models { object["models"] = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(models)) }
        return try! JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: object))
        // swiftlint:enable force_try force_cast
    }

    // MARK: 보관과 세션 탭(계약 archived, tabs)

    /// 계약 job.tabs 항목 하나.
    static func tab(_ id: String, title: String? = nil, main: Bool = false, state: String = "waiting",
                    pending: Int = 0) -> [String: Any] {
        ["id": id, "title": title ?? "세션 " + id, "main": main, "state": state, "pending": pending]
    }

    /// 작업에 보관 여부와 탭을 싣는다. archived가 nil이면 칸을 싣지 않는다(이전 서버), tabs도 같다.
    static func amend(_ job: StudioDevJob, archived: Bool?, tabs: [[String: Any]]? = nil,
                      busy: Bool? = nil, attention: String? = nil) -> StudioDevJob {
        // swiftlint:disable force_try force_cast
        var object = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as! [String: Any]
        object["archived"] = archived
        object["tabs"] = tabs
        if let busy { object["busy"] = busy }
        if let attention { object["attention"] = attention }
        return try! JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: object))
        // swiftlint:enable force_try force_cast
    }

    /// 소유 작업 공간이 있는 Paseo 작업: 주 세션 main과 다른 세션들, 새 탭 가능.
    static let workspaceCapabilities = paseoCapabilities + ["archive", "tab_create", "tab_stop"]

    static func workspaceJob(_ id: String, revision: Int = 0, title: String? = nil, busy: Bool = false,
                             completed: Bool = false, capabilities: [String] = workspaceCapabilities,
                             archived: Bool? = false, tabs: [[String: Any]]? = nil, flowNote: String? = nil,
                             questions: [[String: Any]] = []) -> StudioDevJob {
        amend(paseo(id, revision: revision, title: title, busy: busy, completed: completed, capabilities: capabilities,
                    flowNote: flowNote, questions: questions),
              archived: archived, tabs: tabs ?? [tab("main-" + id, title: "계획", main: true)])
    }

    /// 탭 status: 그 세션 기록과 대기 요청(tab_questions).
    static func tabStatus(_ job: StudioDevJob, tab: String, _ items: [StudioDevTimelineItem] = [],
                          questions: [[String: Any]] = []) -> StudioDevStatus {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(StudioDevStatus.self, from: JSONSerialization.data(withJSONObject: [
            "job": try! JSONSerialization.jsonObject(with: JSONEncoder().encode(job)),
            "timeline": try! JSONSerialization.jsonObject(with: JSONEncoder().encode(items)),
            "changes": ["files": [String](), "commits": [String]()],
            "tab": tab, "tab_questions": questions] as [String: Any]))
    }

    static func flowResult(ok: Bool, detail: String) -> StudioDevFlowResult {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(StudioDevFlowResult.self, from: JSONSerialization.data(withJSONObject: ["ok": ok, "detail": detail]))
    }

    static func card(_ kind: String, id: String = "card-1") -> StudioDevCard { StudioDevCard(kind: kind, id: id, data: [:]) }

    static func richStatus(_ job: StudioDevJob, _ items: [StudioDevTimelineItem]) -> StudioDevStatus {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(StudioDevStatus.self, from: JSONSerialization.data(withJSONObject: [
            "job": try! JSONSerialization.jsonObject(with: JSONEncoder().encode(job)),
            "timeline": try! JSONSerialization.jsonObject(with: JSONEncoder().encode(items)),
            "changes": ["files": [String](), "commits": [String]()]]))
    }

    static let lost: any Error = URLError(.networkConnectionLost)
    static let unavailable: any Error = HejoError.http(status: 503, ServerMessage(code: "studio_unavailable"))
    static let conflict: any Error = HejoError.conflict(.agentBusy, ServerMessage(code: "conflict"))
    static let refused: any Error = HejoError.forbidden(ServerMessage(code: "forbidden"))

    static let agents = [SettingsAgentSummary(profile: "dev", displayName: "개발자"),
                         SettingsAgentSummary(profile: "helper", displayName: "도우미"),
                         SettingsAgentSummary(profile: "other", displayName: "다른 직원")]
}

/// 순서대로 다른 값을 내는 request_id 생성기.
final class StudioIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var counter = 0
    func next() -> String {
        lock.lock(); defer { lock.unlock() }
        counter += 1
        return "rid-\(counter)"
    }
}

/// 시험에서 옮길 수 있는 시계.
final class StudioClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return current }
    func advance(_ seconds: TimeInterval) { lock.lock(); current += seconds; lock.unlock() }
}

@MainActor
func waitFor(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}
