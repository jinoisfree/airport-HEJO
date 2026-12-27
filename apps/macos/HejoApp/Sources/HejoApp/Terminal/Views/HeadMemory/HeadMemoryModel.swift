// 관제 기록부(헤드 기억 화면)의 모델. 계약 5절 Memory·MemoryDetail·HeadJob·HeadMemoryStatus, 6절 **헤드 기억**(V7.5).
// 결정 원본: docs/changes/head-control-room/brainstorm.md. 기억 본문은 메모리에만 둔다(로그·UserDefaults·디스크에 쓰지 않는다).
import Foundation
import HejoCore
import Observation

// MARK: 서버 호출

/// 관제 기록부가 쓰는 서버 호출. 앱은 `PluginClient`를 그대로 넘기고, 시험은 가짜로 바꾼다.
protocol HeadMemoryService: Sendable {
    /// 정리 시간 실행 기록을 서버별로 나눌 열쇠(주소·자격을 드러내지 않는 값).
    var memoryServerKey: String { get }
    func head() async throws -> Head
    func headUsage() async throws -> HeadUsage
    func headSkills() async throws -> [HeadSkill]
    func ratingSummary() async throws -> RatingSummary
    func headMemories(
        kind: String?, topicID: String?, query: String?, status: String?, limit: Int?, offset: Int?
    ) async throws -> MemoryList
    func headMemory(id: String) async throws -> MemoryDetail
    func claudeMemorySettings() async throws -> ClaudeMemorySettings
    func claudeMemoryItems(
        folderID: String?, query: String?, limit: Int?, cursor: String?
    ) async throws -> ClaudeMemoryPage
    func claudeMemoryItem(id: String) async throws -> ClaudeMemoryItem
    /// 고치기(`PATCH /head/memory/{memory_id}`). `nil` 필드는 보내지 않는다. `remindAt`은 겹 옵셔널이다:
    /// `.none`이면 키를 보내지 않고, `.some(nil)`이면 다시 볼 날짜를 지우고(`null`), `.some(값)`이면 그 UTC 시각으로 정한다(V7.8).
    func updateHeadMemory(
        id: String, line: String?, body: String?, keywords: [String]?, remindAt: String??
    ) async throws -> MemoryDetail
    func deleteHeadMemory(id: String) async throws -> MemoryRemoval
    func rebuildHeadMemory(scope: HeadRebuildScope, requestID: String) async throws -> HeadJob
    func runHeadConsolidation(dryRun: Bool?) async throws -> ConsolidationReport
    func revertHeadConsolidation(runID: String) async throws -> ConsolidationRevert
    /// 출처 주제의 편명·프로젝트를 알아낼 때 쓴다.
    func topic(id: String) async throws -> Topic
}

// 클로드 기억을 지원하지 않는 기존 서비스도 HEJO 기억은 계속 제공한다.
extension HeadMemoryService {
    func claudeMemorySettings() async throws -> ClaudeMemorySettings {
        throw URLError(.unsupportedURL)
    }

    func claudeMemoryItems(
        folderID: String?, query: String?, limit: Int?, cursor: String?
    ) async throws -> ClaudeMemoryPage {
        throw URLError(.unsupportedURL)
    }

    func claudeMemoryItem(id: String) async throws -> ClaudeMemoryItem {
        throw URLError(.unsupportedURL)
    }
}

extension PluginClient: HeadMemoryService {
    var memoryServerKey: String { studioServerID }
}

// MARK: 이번 앱 실행의 정리 시간 기록

/// 이번 앱 실행에서 관제 기록부로 돌린 정리 시간 실행(서버별, 메모리에만). 되돌리기는 여기 있는 실행만 한다.
/// 기억 본문은 담지 않는다(실행 id·시각·바뀐 일 종류별 수만).
@MainActor
final class HeadConsolidationLog {
    static let shared = HeadConsolidationLog()

    struct ActionCount: Equatable, Sendable {
        let action: String
        let count: Int
    }

    struct Run: Equatable, Identifiable, Sendable {
        enum State: Equatable, Sendable {
            /// 되돌릴 수 있다.
            case done
            /// 되돌렸다(되돌린 항목 수).
            case reverted(Int)
            /// 서버가 더는 되돌릴 수 없다고 했다(`consolidation_not_found`).
            case expired
        }

        let runID: String
        let ranAt: Date
        let counts: [ActionCount]
        var state: State = .done

        var id: String { runID }
        var revertible: Bool { state == .done }
    }

    private var runs: [String: [Run]] = [:]

    init() {}

    /// 그 서버에서 돌린 실행(최근 것이 앞).
    func runs(server: String) -> [Run] { runs[server] ?? [] }

    func record(_ run: Run, server: String) {
        runs[server, default: []].insert(run, at: 0)
    }

    func update(runID: String, state: Run.State, server: String) {
        guard let index = runs[server]?.firstIndex(where: { $0.runID == runID }) else { return }
        runs[server]?[index].state = state
    }

    /// 그 서버의 결과를 모르는 다시 만들기 요청 번호. 기록부를 닫았다 열어도 남는다(앱 메모리만, 본문 없음).
    var rebuildRequests: [String: HeadRebuildRequests] = [:]
}

// MARK: 고치기 초안

/// 고치는 중인 줄·본문·키워드·다시 볼 날. 키워드는 쉼표(또는 줄바꿈)로 나눈 한 줄 글자로 고친다.
/// 다시 볼 날은 고른 시각이거나(`Date`) 없음(`nil`)이다. 처음 값은 항목의 `remind_at`이다(V7.8).
struct HeadMemoryDraft: Equatable, Sendable {
    var line: String
    var body: String
    var keywords: String
    var remindAt: Date?

    init(line: String, body: String, keywords: String, remindAt: Date? = nil) {
        self.line = line
        self.body = body
        self.keywords = keywords
        self.remindAt = remindAt
    }

    init(_ memory: Memory) {
        self.init(
            line: memory.line, body: memory.body, keywords: memory.keywords.joined(separator: ", "),
            remindAt: memory.remindAt.flatMap(Timestamp.date(from:)))
    }

    /// 키워드 글자를 낱개로(앞뒤 공백 빼기, 빈 것·겹친 것 빼기, 순서 유지).
    static func parseKeywords(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

// MARK: 모델

@MainActor @Observable
final class HeadMemoryModel {
    /// 상태 거르기(계약 `status` 쿼리: `current` 현재 항목, `all` 보관·대체 포함).
    enum StatusFilter: String, CaseIterable, Sendable {
        case current, all

        var title: String {
            switch self {
            case .current: "현재 항목"
            case .all: "보관·대체 포함"
            }
        }
    }

    /// 계약 5절 종류(거르기 순서).
    static let kinds = ["topic_summary", "project_summary", "decision", "open_item", "user_fact", "record", "conflict"]
    /// 다시 볼 날짜를 붙일 수 있는 종류(계약 1.9.1절 **다시 볼 날짜**). 요약·모순·모르는 종류는 안 된다.
    static let remindableKinds: Set<String> = ["decision", "open_item", "user_fact", "record"]

    /// 그 종류에 다시 볼 날 편집을 보이는가.
    static func canRemind(kind: String) -> Bool { remindableKinds.contains(kind) }
    /// 한 번에 읽는 수(계약 `HEAD_MEMORY_LIMIT_DEFAULT`).
    static let pageSize = 30

    @ObservationIgnored let service: any HeadMemoryService
    @ObservationIgnored let log: HeadConsolidationLog
    /// 헤드 기억 수·상태가 바뀌었을 수 있을 때(지우기·다시 만들기·정리 시간·되돌리기 뒤). 터미널 위쪽 막대를 다시 읽게 한다.
    @ObservationIgnored var onHeadChanged: (@MainActor () -> Void)?
    /// 다시 만들기의 새 `request_id`. 결과를 모르는 지난 요청이 있으면 그 번호를 다시 쓴다(`HeadRebuildRequests`).
    @ObservationIgnored var makeRequestID: @MainActor () -> String = { UUID().uuidString.lowercased() }
    /// 결과를 모르는 다시 만들기 번호는 실행 기록처럼 서버별로 `log`에 둔다(패널을 닫았다 열어도 남는다).
    private var rebuildRequests: HeadRebuildRequests {
        get { log.rebuildRequests[service.memoryServerKey] ?? HeadRebuildRequests() }
        set { log.rebuildRequests[service.memoryServerKey] = newValue }
    }
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }

    /// 헤드 지정과 기억 상태(`GET /head`). 모르면 `nil`.
    private(set) var head: Head?
    /// 종류 거르기(`nil`은 전체).
    private(set) var kind: String?
    private(set) var statusFilter: StatusFilter = .current
    /// 검색어. 바꾼 뒤 `reload()`로 다시 읽는다.
    var query = ""
    private(set) var items: [Memory] = []
    /// 조건에 맞는 전체 수.
    private(set) var total = 0
    /// 지금 상태 거르기에서 종류별 수(검색어 무관). 키 `""`은 전체.
    private(set) var kindCounts: [String: Int] = [:]
    private(set) var loading = false
    private(set) var loaded = false
    private(set) var selectedID: String?
    private(set) var detail: MemoryDetail?
    private(set) var detailLoading = false
    /// 출처 주제(편명·프로젝트). 상세를 열 때 읽는다.
    private(set) var topics: [String: Topic] = [:]
    /// 고치는 중이면 초안.
    var draft: HeadMemoryDraft?
    /// 서버에 바꾸는 요청을 보내는 중.
    private(set) var busy = false
    /// 정리 시간 미리 보기 결과(아무것도 바뀌지 않은 보고).
    private(set) var preview: ConsolidationReport?
    /// 이번 앱 실행에서 돌린 정리 시간(최근 것이 앞).
    private(set) var runs: [HeadConsolidationLog.Run]
    /// 마지막으로 받은 다시 만들기 작업.
    private(set) var lastJob: HeadJob?
    /// 오류 안내 문구.
    var error: String?
    /// 알림 문구(성공 안내).
    var notice: String?

    @ObservationIgnored private var listGeneration = 0
    @ObservationIgnored private var countsGeneration = 0

    init(service: any HeadMemoryService, head: Head? = nil, log: HeadConsolidationLog = .shared) {
        self.service = service
        self.head = head
        self.log = log
        self.runs = log.runs(server: service.memoryServerKey)
    }

    // MARK: 파생 값

    /// 헤드가 지정되지 않았다고 알고 있다(모르면 거짓).
    var headUnassigned: Bool { head.map { !$0.isAssigned } ?? false }
    var hasMore: Bool { items.count < total }
    /// 선택한 항목의 주제(`이 주제 다시 만들기` 대상). 없으면 `nil`.
    var rebuildTopicID: String? { detail?.memory.topicID }

    // MARK: 읽기

    /// 처음 열 때: 헤드 상태·목록·종류별 수.
    func start() async {
        await refreshHead()
        guard !headUnassigned else { return }
        await reload()
        await reloadCounts()
    }

    func refreshHead() async {
        do {
            head = try await service.head()
        } catch {
            self.error = Self.message(for: error)
        }
    }

    /// 지금 조건(종류·상태·검색어)으로 첫 쪽부터 다시 읽는다.
    func reload() async {
        listGeneration += 1
        let generation = listGeneration
        loading = true
        defer { if generation == listGeneration { loading = false } }
        do {
            let list = try await service.headMemories(
                kind: kind, topicID: nil, query: trimmedQuery, status: statusFilter.rawValue,
                limit: Self.pageSize, offset: 0)
            guard generation == listGeneration else { return }
            items = list.items
            total = list.total
            loaded = true
        } catch {
            guard generation == listGeneration else { return }
            self.error = Self.message(for: error)
        }
    }

    /// 다음 쪽을 이어 붙인다.
    func loadMore() async {
        guard hasMore, !loading else { return }
        let generation = listGeneration
        loading = true
        defer { if generation == listGeneration { loading = false } }
        do {
            let list = try await service.headMemories(
                kind: kind, topicID: nil, query: trimmedQuery, status: statusFilter.rawValue,
                limit: Self.pageSize, offset: items.count)
            guard generation == listGeneration else { return }
            let known = Set(items.map(\.id))
            items.append(contentsOf: list.items.filter { !known.contains($0.id) })
            total = list.total
        } catch {
            guard generation == listGeneration else { return }
            self.error = Self.message(for: error)
        }
    }

    /// 지금 상태 거르기의 종류별 수(한 건씩 물어 `total`만 읽는다). 실패하면 아는 값을 둔다.
    func reloadCounts() async {
        countsGeneration += 1
        let generation = countsGeneration
        let status = statusFilter.rawValue
        var counts: [String: Int] = [:]
        for kind in [nil] + Self.kinds.map(Optional.some) {
            guard let list = try? await service.headMemories(
                kind: kind, topicID: nil, query: nil, status: status, limit: 1, offset: 0) else { continue }
            counts[kind ?? ""] = list.total
        }
        guard generation == countsGeneration else { return }
        kindCounts = counts
    }

    func setKind(_ kind: String?) async {
        guard self.kind != kind else { return }
        self.kind = kind
        await reload()
    }

    func setStatusFilter(_ filter: StatusFilter) async {
        guard statusFilter != filter else { return }
        statusFilter = filter
        await reload()
        await reloadCounts()
    }

    private var trimmedQuery: String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: 상세

    /// 항목을 고르고 상세(출처·연결·이력)를 읽는다. 고치던 초안은 버린다.
    func select(_ id: String?) async {
        draft = nil
        guard let id else {
            selectedID = nil
            detail = nil
            detailLoading = false
            return
        }
        if selectedID != id { detail = nil }
        selectedID = id
        detailLoading = true
        defer { if selectedID == id { detailLoading = false } }
        do {
            let fresh = try await service.headMemory(id: id)
            guard selectedID == id else { return }
            detail = fresh
            replace(fresh.memory)
            await loadTopics(fresh.sources.map(\.topicID) + [fresh.memory.topicID].compactMap { $0 })
        } catch {
            guard selectedID == id else { return }
            self.error = Self.message(for: error)
            if Self.code(of: error) == "memory_not_found" { forget(id) }
        }
    }

    /// 출처 주제를 읽어 둔다(편명·프로젝트). 실패한 주제는 비워 둔다.
    private func loadTopics(_ ids: [String]) async {
        for id in Set(ids) where topics[id] == nil {
            if let topic = try? await service.topic(id: id) { topics[id] = topic }
        }
    }

    /// 출처 주제로 가기 전에 그 주제(프로젝트)를 안다. 모르면 읽어 온다.
    func topic(for id: String) async -> Topic? {
        if let known = topics[id] { return known }
        do {
            let topic = try await service.topic(id: id)
            topics[id] = topic
            return topic
        } catch {
            self.error = Self.message(for: error)
            return nil
        }
    }

    // MARK: 고치기

    func beginEdit() {
        guard let memory = detail?.memory else { return }
        draft = HeadMemoryDraft(memory)
    }

    func cancelEdit() { draft = nil }

    /// 고르는 항목에 다시 볼 날 편집을 보이는가(요약·모순은 안 된다).
    var canEditRemind: Bool { detail.map { Self.canRemind(kind: $0.memory.kind) } ?? false }

    /// `다시 볼 날 정하기`: 날짜가 없던 초안에 내일 오전 9시(현지)를 넣는다.
    func beginRemind() {
        guard draft != nil, draft?.remindAt == nil, canEditRemind else { return }
        draft?.remindAt = Self.defaultRemindDate(now: now())
    }

    /// `비우기`: 초안의 다시 볼 날을 없음으로.
    func clearRemind() { draft?.remindAt = nil }

    /// 새 다시 볼 날의 처음 값: 다음 날 오전 9:00(그 달력의 시간대).
    static func defaultRemindDate(now: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: start) ?? now
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    /// 초안의 다시 볼 날을 보낼 값으로. 처음 값과 같으면 `.none`(키를 보내지 않음), 비웠으면 `.some(nil)`,
    /// 정하거나 바꿨으면 초를 0으로 맞춘 UTC 문자열.
    static func remindChange(draft: Date?, original: String?) -> String?? {
        let before = original.flatMap(Timestamp.date(from:))
        if draft == before { return .none }
        guard let draft else { return .some(nil) }
        return .some(HeadMemoryText.utcMinute(draft))
    }

    /// 초안에서 바뀐 것만 보낸다. 고친 항목에는 사용자 확인 표시가 붙는다.
    func saveEdit() async {
        guard let draft, let memory = detail?.memory, !busy else { return }
        let line = draft.line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else {
            error = "목차 줄은 비울 수 없어요."
            return
        }
        let body = draft.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let keywords = HeadMemoryDraft.parseKeywords(draft.keywords)
        let lineChange = line == memory.line ? nil : line
        let bodyChange = body == memory.body ? nil : body
        let keywordChange = keywords == memory.keywords ? nil : keywords
        let remindChange: String?? = Self.canRemind(kind: memory.kind)
            ? Self.remindChange(draft: draft.remindAt, original: memory.remindAt) : .none
        let remindChanged: Bool = if case .some = remindChange { true } else { false }
        let fieldsChanged = lineChange != nil || bodyChange != nil || keywordChange != nil
        guard fieldsChanged || remindChanged else {
            self.draft = nil
            return
        }
        busy = true
        defer { busy = false }
        do {
            let fresh = try await service.updateHeadMemory(
                id: memory.id, line: lineChange, body: bodyChange, keywords: keywordChange, remindAt: remindChange)
            if selectedID == memory.id { detail = fresh }
            replace(fresh.memory)
            self.draft = nil
            error = nil
            if !fieldsChanged, case .some(nil) = remindChange {
                notice = "다시 볼 날을 지웠어요."
            } else if !fieldsChanged {
                notice = "다시 볼 날을 정했어요. '내가 확인' 표시가 붙어 자동 정리가 이 항목을 바꾸지 않아요."
            } else {
                notice = "고쳤어요. '내가 확인' 표시가 붙어 자동 정리가 이 항목을 바꾸지 않아요."
            }
        } catch {
            self.error = Self.message(for: error)
            if Self.code(of: error) == "memory_not_found" { forget(memory.id) }
        }
    }

    // MARK: 지우기

    /// 지운 항목은 목록에서 빠지고 다시 만들어지지 않는다.
    func delete(_ id: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await service.deleteHeadMemory(id: id)
            forget(id)
            error = nil
            notice = "지웠어요. 이 기억은 다시 만들어지지 않아요."
        } catch {
            self.error = Self.message(for: error)
            if Self.code(of: error) == "memory_not_found" { forget(id) }
            return
        }
        await afterChange(reloadList: false)
    }

    // MARK: 다시 만들기

    /// 다시 만들기(전체·이 주제·구버전). 사용자 확인 항목은 남는다. `request_id`는 새로 만들되, 연결이 끊기는 등
    /// 결과를 모르는 지난 요청이 같은 범위에 있으면 그 번호를 다시 보내 서버가 같은 작업을 돌려주게 한다.
    func rebuild(_ scope: HeadRebuildScope) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let requestID = rebuildRequests.requestID(for: scope, make: makeRequestID)
        do {
            let job = try await service.rebuildHeadMemory(scope: scope, requestID: requestID)
            rebuildRequests.finish(scope, outcomeKnown: true)
            lastJob = job
            error = nil
            notice = "\(Self.scopeName(scope)) 다시 만들기를 시작했어요(\(HeadMemoryText.jobState(job.state))). 원문을 읽으며 차례로 바뀌어요."
        } catch {
            rebuildRequests.finish(scope, outcomeKnown: !HeadRebuildRequests.outcomeUnknown(error))
            self.error = Self.message(for: error)
            return
        }
        await refreshHead()
        onHeadChanged?()
    }

    static func scopeName(_ scope: HeadRebuildScope) -> String {
        switch scope {
        case .all: "전체"
        case .outdated: "구버전 항목"
        case .topic: "이 주제"
        }
    }

    // MARK: 정리 시간

    /// 미리 보기(`dry_run: true`): 아무것도 바꾸지 않고 보고만 받는다. 목록·기록은 그대로다.
    func previewConsolidation() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            preview = try await service.runHeadConsolidation(dryRun: true)
            error = nil
        } catch {
            self.error = Self.message(for: error)
        }
    }

    func dismissPreview() { preview = nil }

    /// 정리 시간 실행. 실행 기록(되돌리기 대상)에 남기고 목록을 다시 읽는다.
    func runConsolidation() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let report = try await service.runHeadConsolidation(dryRun: false)
            preview = nil
            let run = HeadConsolidationLog.Run(
                runID: report.runID, ranAt: now(), counts: HeadMemoryText.actionCounts(report.changes))
            log.record(run, server: service.memoryServerKey)
            runs = log.runs(server: service.memoryServerKey)
            error = nil
            notice = report.changes.isEmpty
                ? "정리 시간을 돌렸어요. 바뀐 항목은 없어요."
                : "정리 시간을 돌렸어요. \(report.changes.count)건이 바뀌었어요."
        } catch {
            self.error = Self.message(for: error)
            return
        }
        await afterChange(reloadList: true)
    }

    /// 이번 앱 실행에서 돌린 실행만 되돌린다. 그 밖의 id는 서버에 묻지 않는다.
    func revert(_ runID: String) async {
        guard !busy else { return }
        guard let run = runs.first(where: { $0.runID == runID }), run.revertible else {
            error = "이번 실행에서 돌린 정리 시간만 되돌릴 수 있어요."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let result = try await service.revertHeadConsolidation(runID: runID)
            log.update(runID: runID, state: .reverted(result.reverted), server: service.memoryServerKey)
            runs = log.runs(server: service.memoryServerKey)
            error = nil
            notice = "정리 시간 실행을 되돌렸어요(항목 \(result.reverted)개)."
        } catch {
            self.error = Self.message(for: error)
            if Self.code(of: error) == "consolidation_not_found" {
                log.update(runID: runID, state: .expired, server: service.memoryServerKey)
                runs = log.runs(server: service.memoryServerKey)
            }
            return
        }
        await afterChange(reloadList: true)
    }

    // MARK: 내부

    /// 바뀐 뒤 목록·수·상세·헤드 상태를 다시 읽는다.
    private func afterChange(reloadList: Bool) async {
        if reloadList { await reload() }
        if reloadList, let id = selectedID, draft == nil { await reselect(id) }
        await reloadCounts()
        await refreshHead()
        onHeadChanged?()
    }

    /// 상세를 조용히 다시 읽는다(초안은 그대로). 없어졌으면 선택을 푼다.
    private func reselect(_ id: String) async {
        do {
            let fresh = try await service.headMemory(id: id)
            guard selectedID == id else { return }
            detail = fresh
            replace(fresh.memory)
        } catch {
            if Self.code(of: error) == "memory_not_found" { forget(id) }
        }
    }

    /// 목록의 같은 항목을 새 값으로 바꾼다.
    private func replace(_ memory: Memory) {
        guard let index = items.firstIndex(where: { $0.id == memory.id }) else { return }
        items[index] = memory
    }

    /// 목록과 선택에서 항목을 뺀다.
    private func forget(_ id: String) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            items.remove(at: index)
            total = max(0, total - 1)
        }
        if selectedID == id {
            selectedID = nil
            detail = nil
            detailLoading = false
            draft = nil
        }
    }

    // MARK: 오류 안내

    static func code(of error: Error) -> String? { (error as? HejoError)?.serverMessage?.code }

    /// 오류를 사용자 문구로. 헤드 기억의 오류 코드를 먼저 보고, 나머지는 터미널 공통 문구.
    static func message(for error: Error) -> String {
        guard let hejo = error as? HejoError else { return TerminalErrorText.text(error) }
        switch hejo.serverMessage?.code {
        case "head_not_assigned":
            return "헤드가 지정되지 않았어요. 설정 > 관제실에서 헤드를 지정해 주세요."
        case "memory_not_found":
            return "이미 지워졌거나 없는 기억이에요."
        case "consolidation_not_found":
            return "더는 되돌릴 수 없는 정리 시간 실행이에요."
        case "request_conflict":
            return "같은 요청 번호로 다른 다시 만들기가 이미 있어요. 다시 눌러 주세요."
        case "invalid_memory":
            switch hejo.serverMessage?.details["field"]?.stringValue {
            case "line": return "목차 줄을 확인해 주세요. 비울 수 없고 길이 한도가 있어요."
            case "body": return "본문이 너무 길어요."
            case "keywords": return "키워드가 너무 많거나 너무 길어요."
            case "remind_at": return "다시 볼 날을 저장하지 못했어요. 날짜를 다시 골라 주세요."
            default: return "고친 내용을 저장하지 못했어요. 내용을 확인해 주세요."
            }
        default:
            break
        }
        if case .notFound(.topic, _) = hejo { return "그 주제를 찾지 못했어요." }
        if hejo.isUnsupportedByServer {
            return "서버가 헤드 기억을 아직 지원하지 않아요. 서버의 hejo_app 플러그인을 최신으로 업데이트해 주세요."
        }
        return TerminalErrorText.text(hejo)
    }
}

// MARK: 이름 표

/// 계약의 코드 값을 화면 이름으로. 모르는 값은 글자 그대로 보인다(계약 5절·6절).
enum HeadMemoryText {
    static func kind(_ value: String) -> String {
        switch value {
        case "topic_summary": "주제 요약"
        case "project_summary": "프로젝트 요약"
        case "decision": "결정"
        case "open_item": "남은 일"
        case "user_fact": "사용자 사실"
        case "record": "기록"
        case "conflict": "모순"
        default: value
        }
    }

    static func status(_ value: String) -> String {
        switch value {
        case "active": "사용 중"
        case "stale": "낡음"
        case "archived": "보관"
        case "superseded": "대체됨"
        case "removed": "지움"
        default: value
        }
    }

    static func action(_ value: String) -> String {
        switch value {
        case "stale": "낡음"
        case "archive": "보관"
        case "merge": "합침"
        case "conflict": "모순"
        case "promote": "사용자 사실로"
        case "project_summary": "프로젝트 요약"
        case "link": "연결"
        case "resummarize": "다시 요약"
        default: value
        }
    }

    static func relation(_ value: String) -> String {
        switch value {
        case "related": "관련"
        case "supersedes": "대체"
        case "conflicts": "모순"
        case "merged_into": "합쳐짐"
        case "derived_from": "바탕"
        default: value
        }
    }

    static func reason(_ value: String) -> String {
        switch value {
        case "summarize": "자동 정리"
        case "user_edit": "내가 고침"
        case "consolidate": "정리 시간"
        case "revert": "되돌림"
        case "rebuild": "다시 만들기"
        default: value
        }
    }

    static func pauseReason(_ value: String?) -> String {
        switch value {
        case "rate_limit"?: "요율 제한"
        case "memory_profile_missing"?: "정리 담당 프로필이 없음"
        case "hermes_unavailable"?: "Hermes에 연결되지 않음"
        case nil: "사유 모름"
        case let value?: value
        }
    }

    static func jobState(_ value: String) -> String {
        switch value {
        case "queued": "대기"
        case "running": "진행 중"
        case "done": "끝남"
        case "failed": "실패"
        default: value
        }
    }

    /// 상태 띠의 정리 상태 한 낱말.
    static func health(_ status: HeadMemoryStatus) -> String {
        if status.paused { return "일시 정지" }
        if status.failed > 0 { return "실패 있음" }
        if status.queued > 0 { return "정리 중" }
        return "정상"
    }

    /// 바뀐 일을 종류별로 센다(처음 나온 순서).
    static func actionCounts(_ changes: [ConsolidationChange]) -> [HeadConsolidationLog.ActionCount] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for change in changes {
            if counts[change.action] == nil { order.append(change.action) }
            counts[change.action, default: 0] += 1
        }
        return order.map { HeadConsolidationLog.ActionCount(action: $0, count: counts[$0] ?? 0) }
    }

    /// `합침 3 · 낡음 5`. 바뀐 일이 없으면 `바뀐 항목 없음`.
    static func countsLine(_ counts: [HeadConsolidationLog.ActionCount]) -> String {
        counts.isEmpty ? "바뀐 항목 없음" : counts.map { "\(action($0.action)) \($0.count)" }.joined(separator: " · ")
    }

    /// 계약 시각(UTC ISO-8601)을 `12/03 21:14`(현지)로. 없거나 읽지 못하면 `—`.
    static func time(_ iso: String?, timeZone: TimeZone = .current) -> String {
        guard let iso, let date = Timestamp.date(from: iso) else { return "—" }
        return time(date, timeZone: timeZone)
    }

    static func time(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter.string(from: date)
    }

    /// 날짜만 `12/03`.
    static func day(_ iso: String?, timeZone: TimeZone = .current) -> String? {
        guard let iso, let date = Timestamp.date(from: iso) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MM/dd"
        return formatter.string(from: date)
    }

    /// 목록 둘째 줄의 다시 볼 날 `다시 볼 날 12/25 09:00`(현지). 없거나 읽지 못하면 `nil`.
    static func remind(_ iso: String?, timeZone: TimeZone = .current) -> String? {
        guard let iso, Timestamp.date(from: iso) != nil else { return nil }
        return "다시 볼 날 \(time(iso, timeZone: timeZone))"
    }

    /// 보낼 다시 볼 날: 초를 0으로 버린 UTC ISO-8601(`2026-12-25T00:00:00Z`).
    static func utcMinute(_ date: Date) -> String {
        let seconds = (date.timeIntervalSince1970 / 60).rounded(.down) * 60
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter.string(from: Date(timeIntervalSince1970: seconds))
    }

    /// 유효 기간 `12/03부터`·`12/01–12/03`. 둘 다 없으면 `nil`.
    static func validity(from: String?, to: String?, timeZone: TimeZone = .current) -> String? {
        let start = day(from, timeZone: timeZone)
        let end = day(to, timeZone: timeZone)
        switch (start, end) {
        case let (start?, end?): return "\(start)–\(end)"
        case let (start?, nil): return "\(start)부터"
        case let (nil, end?): return "\(end)까지"
        default: return nil
        }
    }
}
