import Foundation
import HejoCore
import Observation

extension HubItem {
    var monitorState: HubMonitorState {
        if state == "waiting", permissions <= 0, questions <= 0 { return .standby }
        return HubMonitorState(rawValue: state) ?? .unknown
    }

    var statusLine: String {
        monitorState == .waiting ? "허락 \(permissions) · 질문 \(questions)" : monitorState.label
    }
}

enum HubMonitorState: String {
    case waiting, running, finished, disconnected, error, standby, unknown

    var label: String {
        switch self {
        case .waiting: "응답 필요"
        case .running: "진행 중"
        case .finished: "완료"
        case .disconnected: "연결 끊김"
        case .error: "오류"
        case .standby: "대기 중"
        case .unknown: "상태 미확인"
        }
    }
}

/// 선택한 헤드 주제의 DevLink와 같은 작업을 열어 둔 기존 화면에서 읽은 표시값이다.
/// 일반 HubItem과 다른 식별자를 쓰며 독립 개발 명령으로 변환하지 않는다.
struct HubPairedMonitor: Identifiable, Equatable {
    struct ID: Hashable {
        let jobID: String
        let tabID: String?
    }

    let id: ID
    let name: String
    let title: String
    let state: HubMonitorState
    let canOpen: Bool
    let note: String?

    /// 최신 상태까지 확인한 짝. 상태 표시와 작업 전환에 쓴다.
    @MainActor static func matchingJob(link: DevLink, workspace: StudioWorkspaceModel?) -> StudioDevJob? {
        guard let workspace, workspace.statusError == nil, workspace.listError == nil else { return nil }
        return mountedJob(link: link, workspace: workspace)
    }

    /// 팀장 화면을 올려 둘 짝. 일시적인 읽기 실패에는 내리지 않고(보내기·승인은 모델이 막는다),
    /// 권한 상실·짝 불일치·확인할 수 없는 작업에서만 내린다.
    @MainActor static func mountedJob(link: DevLink, workspace: StudioWorkspaceModel?) -> StudioDevJob? {
        guard let workspace, workspace.statusError == nil || workspace.transientStatusFailure != nil,
              workspace.developer == link.lead, workspace.selectedID == link.jobID, let job = workspace.selectedJob,
              job.jobID == link.jobID, job.topicID == link.topicID, job.developer == link.lead,
              job.isLead, job.lead?.profile == link.lead, !job.isArchived else { return nil }
        return job
    }

    @MainActor static func rows(link: DevLink?, workspace: StudioWorkspaceModel?) -> [Self] {
        guard let link else { return [] }
        let job = matchingJob(link: link, workspace: workspace)
        let note = job == nil ? "연결을 확인할 수 없어요."
            : job?.tabs == nil ? "이 서버에서 작업 탭 목록을 확인할 수 없어요." : nil
        let leader = Self(id: ID(jobID: link.jobID, tabID: nil),
                          name: job.flatMap { _ in workspace?.leadName(link.lead) } ?? link.lead,
                          title: link.title, state: leadState(link, job: job), canOpen: job != nil, note: note)
        guard let job else { return [leader] }
        var seen = Set<String>()
        let tabs = (job.tabs ?? []).compactMap { tab -> Self? in
            guard !tab.id.isEmpty, seen.insert(tab.id).inserted else { return nil }
            let state: HubMonitorState = switch tab.state {
            case "failed": .error
            case "closed": .finished
            case _ where tab.pending > 0: .waiting
            case "running": .running
            case "queued", "waiting": .standby
            case "unknown": .disconnected
            default: .unknown
            }
            return Self(id: ID(jobID: link.jobID, tabID: tab.id), name: tab.title,
                        title: "", state: state, canOpen: true, note: nil)
        }
        return [leader] + tabs
    }

    private static func leadState(_ link: DevLink, job: StudioDevJob?) -> HubMonitorState {
        guard let job else { return .disconnected }
        if job.state == "failed" { return .error }
        if job.completed || job.finished || link.status == .departed { return .finished }
        // 질문 attention은 모든 탭의 집계라 팀장과 해당 탭에 중복 표시하지 않는다.
        if !job.questions.isEmpty || (link.attention != nil && link.attention != .question) { return .waiting }
        switch job.state {
        case "running": return .running
        case "queued", "waiting", "paused": return .standby
        case "unknown": return .disconnected
        default: return .unknown
        }
    }
}

enum HubMonitorAnchor: Hashable {
    case paired(HubPairedMonitor.ID)
    case independent(String)
}

struct HubAnswerKey: Hashable {
    let itemID: String
    let requestID: String
    let fingerprint: String

    init(_ item: HubItem, _ request: HubRequest) {
        itemID = item.id
        requestID = request.id
        fingerprint = request.fingerprint
    }
}

// 화면을 닫아도 전송과 초안은 현재 로그인에 남는다. 화면의 읽기 작업은 보관하지 않는다.
@MainActor @Observable final class HubWork {
    var drafts: [String: String] = [:]
    var history: [String: [String]] = [:]
    var pending: Set<String> = []
    var answers: [HubAnswerKey: [String: String]] = [:]
    var answering = false
    var settled: Set<String> = []
    private(set) var accessGeneration = UUID()

    func revokeAccess() {
        accessGeneration = UUID()
        history.removeAll()
    }

    var hasUnsentWork: Bool {
        answering || !pending.isEmpty || drafts.values.contains { !$0.isEmpty } ||
            answers.values.contains { $0.values.contains { !$0.isEmpty } }
    }
}

@MainActor @Observable final class DevHub {
    let work: HubWork
    let details: HubDetails

    init(work: HubWork = HubWork()) {
        self.work = work
        listGeneration = work.accessGeneration
        details = HubDetails(work: work)
        details.onAccessDenied = { [weak self] in self?.revokeAccess() }
    }

    var counts: [String:Int] { Dictionary(grouping: items, by: \.monitorState.rawValue).mapValues(\.count) }
    private var listGeneration: UUID
    private var listed: [HubItem] = []
    private var listNotice = "연결 확인 중"
    private var listComplete = false
    private var listIsCurrent: Bool { listGeneration == work.accessGeneration }
    var items: [HubItem] { listIsCurrent ? listed : [] }
    var notice: String { listIsCurrent ? listNotice : Self.accessNotice }
    var complete: Bool { listIsCurrent && listComplete }
    var selected: String?
    var wallPosition: HubMonitorAnchor?
    var current: HubItem? { items.first { $0.id == selected } }
    var waiting: [HubItem] { items.filter { $0.monitorState == .waiting } }
    private static let accessNotice = "관리자 로그인과 연결 설정을 확인하세요"
    var fresh: Set<String> = []
    private var gates: [String: Int] = [:]
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var watchWaiters: [CheckedContinuation<Void, Never>] = []

    func counts(including paired: [HubPairedMonitor]) -> [String: Int] {
        var total = counts
        for item in paired { total[item.state.rawValue, default: 0] += 1 }
        return total
    }
    func lastUpdate(_ item: HubItem) -> String {
        if let page = details.page(item) {
            if page.state != "connected" { return "연결 끊김" }
            if let request = page.questions.first {
                return request.preview
            }
            if let line = page.timeline.last { return line.text }
        }
        if details.canAddress(item), let last = work.history[item.id]?.last { return last }
        if item.monitorState == .waiting { return "요청 내용은 제공되지 않아요" }
        return item.statusLine
    }

    var draft: String {
        get { work.drafts[selected ?? ""] ?? "" }
        set { if let selected { work.drafts[selected] = newValue } }
    }
    func choose(_ id: String, headRequests: Set<String>, flip: DevFlipModel) {
        flip.markSeen(headRequests)
        selected = id
    }

    var messages: [String] {
        guard let item = current else { return [] }
        return work.history[item.id] ?? []
    }
    var sending: Bool { work.pending.contains(selected ?? "") }
    var canSend: Bool {
        guard let item = current, ["running","waiting","finished","error"].contains(item.state),
              !sending, details.canAddress(item) else { return false }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.unicodeScalars.count <= 32768
    }
    func gate(_ item: HubItem) -> String { "G\(gates[item.id] ?? 0)" }

    func apply(_ page: HubList?) {
        guard let page, page.state == "connected" else {
            guard listIsCurrent else { return }
            listComplete = false
            listNotice = "연결 끊김"
            fresh = []
            details.dropPages()
            for i in listed.indices { listed[i].state = "disconnected" }
            return
        }
        let previous = Set(waiting.map(\.id))
        listGeneration = work.accessGeneration
        var seen = Set<String>()
        let items = page.items.filter { seen.insert($0.id).inserted }
        let complete = (page.skipped ?? 0) == 0
        details.listed(items, complete: complete)
        let sorted = items.sorted { $0.monitorState == .waiting && $1.monitorState != .waiting }
        let now = Set(sorted.filter { $0.monitorState == .waiting }.map(\.id))
        if !gates.isEmpty { fresh = fresh.intersection(now).union(now.subtracting(previous)) }
        for item in sorted where gates[item.id] == nil { gates[item.id] = gates.count + 1 }
        if listed != sorted { listed = sorted }
        listComplete = complete
        listNotice = listComplete ? "" : "개발 목록 일부를 읽지 못했어요."
    }

    func watch(fetch: () async throws -> HubList) async {
        while watching && !Task.isCancelled {
            await withCheckedContinuation { watchWaiters.append($0) }
        }
        guard !Task.isCancelled else { return }
        watching = true
        let generation = work.accessGeneration
        defer {
            watching = false
            let waiters = watchWaiters
            watchWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        while !Task.isCancelled, generation == work.accessGeneration {
            let page: HubList?
            do { page = try await fetch() }
            catch HejoError.unauthorized, HejoError.forbidden {
                guard !Task.isCancelled, generation == work.accessGeneration else { return }
                revokeAccess()
                return
            } catch HejoError.invalidRequest, HejoError.invalidValue, HejoError.notFound,
                    HejoError.http(400, _), HejoError.http(404, _), HejoError.http(422, _), HejoError.pluginNotEnabled {
                guard !Task.isCancelled, generation == work.accessGeneration else { return }
                clearList("서버의 개발실 지원 여부와 버전을 확인하세요")
                return
            } catch { page = nil }
            guard !Task.isCancelled, generation == work.accessGeneration else { return }
            apply(page)
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
        }
    }

    private func revokeAccess() {
        work.revokeAccess()
        clearList(Self.accessNotice)
    }

    private func clearList(_ reason: String) {
        listGeneration = work.accessGeneration
        listComplete = false
        listed = []
        fresh = []
        wallPosition = nil
        listNotice = reason
        details.listed([])
    }

    // 누른 순간의 수신자와 글을 확정한 뒤 전송한다.
    func send(_ client: PluginClient) -> Task<Void, Never>? {
        guard canSend, let item = current, let access = details.access(for: item.id) else { return nil }
        let id = item.id, text = draft
        work.pending.insert(id)
        return Task { await deliver(client, item: item, text: text, access: access) }
    }

    private func deliver(_ client: PluginClient, item: HubItem, text: String, access: UUID) async {
        let id = item.id
        defer { work.pending.remove(id) }
        guard details.access(for: id) == access, details.canAddress(item) else { return }
        let reply: HubReceipt?
        do {
            reply = try await client.hubMessage(to: item, text: text, requestID: UUID().uuidString)
        } catch HejoError.unauthorized, HejoError.forbidden {
            if details.access(for: id) == access { revokeAccess() }
            return
        } catch HejoError.notFound, HejoError.http(404, _) {
            if details.access(for: id) == access { details.deny(item) }
            return
        } catch { reply = nil }
        guard details.access(for: id) == access else { return }
        let status: String
        switch reply?.state {
        case "accepted": status = "접수됨"
        case "rejected": status = "거절됨"
        case "disconnected": status = "끊김 · 보내지 않음"
        default: status = "접수 불명 · 다시 보내면 중복될 수 있어요"
        }
        let prior = reply?.prior_unknown == true ? " · 앞서 보낸 같은 글도 전달됐을 수 있어요" : ""
        work.history[id] = Array(((work.history[id] ?? []) + [text + "\n" + status + prior]).suffix(30))
        if reply?.state == "accepted", work.drafts[id] == text { work.drafts[id] = "" }
        if reply?.state == "disconnected", let i = listed.firstIndex(where: { $0.id == id }) {
            listed[i].state = "disconnected"
        }
    }
}
