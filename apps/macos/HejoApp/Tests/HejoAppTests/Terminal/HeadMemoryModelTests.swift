// 관제 기록부(헤드 기억 화면) 모델 시험(작업 head-control-room). 가짜 서버로 목록 거르기·검색·상세·고치기 뒤 사용자 확인 표시,
// 지우기 뒤 목록에서 빠짐, 다시 만들기 요청 모양, 미리 보기는 아무것도 바꾸지 않음, 되돌리기는 이번 실행의 run_id만, 오류 안내.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

// MARK: 가짜 서버

actor FakeHeadMemoryServer: HeadMemoryService {
    nonisolated let memoryServerKey = "fake-server"

    struct ListCall: Equatable, Sendable {
        var kind: String? = nil
        var topicID: String? = nil
        var query: String? = nil
        var status: String? = nil
        var limit: Int? = nil
        var offset: Int? = nil
    }

    struct UpdateCall: Equatable, Sendable {
        var id: String
        var line: String?
        var body: String?
        var keywords: [String]?
        /// `.none`은 키를 보내지 않음, `.some(nil)`은 지움, `.some(값)`은 정함.
        var remindAt: String?? = .none
    }

    struct RebuildCall: Equatable, Sendable {
        var scope: HeadRebuildScope
        var requestID: String
    }

    private(set) var memories: [Memory]
    private(set) var listCalls: [ListCall] = []
    private(set) var detailCalls: [String] = []
    private(set) var updateCalls: [UpdateCall] = []
    private(set) var deleteCalls: [String] = []
    private(set) var rebuildCalls: [RebuildCall] = []
    private(set) var consolidationCalls: [Bool?] = []
    private(set) var revertCalls: [String] = []
    private(set) var headCalls = 0
    /// 경로 이름(`delete`·`rebuild`·`update`·`detail`·`revert`·`consolidate`) → 던질 오류.
    private var failures: [String: HejoError] = [:]
    private var head: Head
    private var nextRun = 41

    init(memories: [Memory], assigned: Bool = true) {
        self.memories = memories
        head = Head(
            profile: assigned ? "rumi" : "", memoryProfile: "", revision: 1, tool: "ready",
            memory: HeadMemoryStatus(items: memories.filter(\.isCurrent).count, queued: 0, failed: 0, gen: 3, paused: false),
            projectID: assigned ? "proj_tower" : nil)
    }

    func fail(_ route: String, with error: HejoError?) { failures[route] = error }

    func headUsage() throws -> HeadUsage {
        if let error = failures["usage"] { throw error }
        return HeadUsage(recent: 0, unused: 0, archived: 0)
    }

    func headSkills() throws -> [HeadSkill] {
        if let error = failures["skills"] { throw error }
        return []
    }

    func ratingSummary() throws -> RatingSummary {
        if let error = failures["summary"] { throw error }
        let empty = RatingAggregate(count: 0, score: nil)
        return RatingSummary(overall: empty, employees: [], headWithMemory: empty,
                             headWithoutMemory: empty, badMemories: [])
    }

    func head() async throws -> Head {
        headCalls += 1
        var value = head
        value.memory.items = memories.filter(\.isCurrent).count
        return value
    }

    func headMemories(
        kind: String?, topicID: String?, query: String?, status: String?, limit: Int?, offset: Int?
    ) async throws -> MemoryList {
        listCalls.append(ListCall(kind: kind, topicID: topicID, query: query, status: status, limit: limit, offset: offset))
        var matched = memories.filter { $0.status != "removed" }
        if (status ?? "current") == "current" { matched = matched.filter(\.isCurrent) }
        if let kind { matched = matched.filter { $0.kind == kind } }
        if let query {
            matched = matched.filter { m in
                m.line.contains(query) || m.body.contains(query) || m.keywords.contains { $0.contains(query) }
            }
        }
        let start = min(offset ?? 0, matched.count)
        let end = min(start + (limit ?? 30), matched.count)
        return MemoryList(items: Array(matched[start..<end]), total: matched.count, limit: limit ?? 30, offset: offset ?? 0)
    }

    func headMemory(id: String) async throws -> MemoryDetail {
        detailCalls.append(id)
        if let error = failures["detail"] { throw error }
        guard let memory = memories.first(where: { $0.id == id && $0.status != "removed" }) else {
            throw HejoError.http(status: 404, ServerMessage(code: "memory_not_found", details: ["memory_id": .string(id)]))
        }
        return detail(memory)
    }

    func updateHeadMemory(
        id: String, line: String?, body: String?, keywords: [String]?, remindAt: String??
    ) async throws -> MemoryDetail {
        updateCalls.append(UpdateCall(id: id, line: line, body: body, keywords: keywords, remindAt: remindAt))
        if let error = failures["update"] { throw error }
        guard let index = memories.firstIndex(where: { $0.id == id }) else {
            throw HejoError.http(status: 404, ServerMessage(code: "memory_not_found"))
        }
        if let line { memories[index].line = line }
        if let body { memories[index].body = body }
        if let keywords { memories[index].keywords = keywords }
        if case .some(let value) = remindAt { memories[index].remindAt = value }
        // 계약 6절: 날짜만 바꾸면 version은 그대로다. 날짜를 지워도 사용자 확인 표시는 그대로다.
        if line != nil || body != nil || keywords != nil {
            memories[index].version += 1
            memories[index].userConfirmed = true
        }
        if case .some(.some) = remindAt { memories[index].userConfirmed = true }
        return detail(memories[index])
    }

    func deleteHeadMemory(id: String) async throws -> MemoryRemoval {
        deleteCalls.append(id)
        if let error = failures["delete"] { throw error }
        guard let index = memories.firstIndex(where: { $0.id == id && $0.status != "removed" }) else {
            throw HejoError.http(status: 404, ServerMessage(code: "memory_not_found"))
        }
        memories[index].status = "removed"
        return MemoryRemoval(id: id, status: "removed")
    }

    func rebuildHeadMemory(scope: HeadRebuildScope, requestID: String) async throws -> HeadJob {
        rebuildCalls.append(RebuildCall(scope: scope, requestID: requestID))
        if let error = failures["rebuild"] { throw error }
        let target: String
        switch scope {
        case .all: target = "all"
        case .outdated: target = "outdated"
        case .topic(let id): target = id
        }
        return HeadJob(
            id: "hjob_\(rebuildCalls.count)", kind: "rebuild", target: target, state: "queued",
            createdAt: "2026-12-16T01:00:00Z", updatedAt: "2026-12-16T01:00:00Z")
    }

    func runHeadConsolidation(dryRun: Bool?) async throws -> ConsolidationReport {
        consolidationCalls.append(dryRun)
        if let error = failures["consolidate"] { throw error }
        let changes = [
            ConsolidationChange(action: "stale", memoryID: "mem_old", kind: "decision", line: "외주 정산은 오픈 후 일괄"),
            ConsolidationChange(action: "merge", memoryID: "mem_a", kind: "decision", line: "카드 정산일은 매달 25일"),
            ConsolidationChange(action: "stale", memoryID: "mem_b", kind: "open_item", line: "정산 알림 시각 정하기"),
            ConsolidationChange(action: "brand_new_action", memoryID: nil, kind: "mystery_kind", line: "새 항목"),
        ]
        nextRun += 1
        let runID = "c_run\(nextRun)"
        if dryRun != true, let index = memories.firstIndex(where: { $0.id == "mem_old" }) {
            memories[index].status = "stale"
        }
        return ConsolidationReport(runID: runID, dryRun: dryRun == true, changes: changes)
    }

    func revertHeadConsolidation(runID: String) async throws -> ConsolidationRevert {
        revertCalls.append(runID)
        if let error = failures["revert"] { throw error }
        if let index = memories.firstIndex(where: { $0.id == "mem_old" }) { memories[index].status = "active" }
        return ConsolidationRevert(runID: runID, reverted: 3)
    }

    func topic(id: String) async throws -> Topic {
        guard id.hasPrefix("topic_") else { throw HejoError.notFound(.topic, ServerMessage(code: "topic_not_found")) }
        return Topic(
            id: id, projectID: id == "topic_tower" ? "proj_tower" : "proj_g2", title: "가계부 자동화", flightNo: 204,
            flightCode: "HJ204", status: .holding, createdAt: "2026-12-01T00:00:00Z", updatedAt: "2026-12-01T00:00:00Z")
    }

    private func detail(_ memory: Memory) -> MemoryDetail {
        MemoryDetail(
            memory: memory,
            sources: memory.topicID.map { [MemorySource(topicID: $0, seqFrom: 12, seqTo: 18, profiles: ["juno"])] } ?? [],
            links: [MemoryLink(fromID: memory.id, toID: "mem_b", relation: "related", note: "일정 겹침 확인")],
            history: [MemoryHistoryEntry(version: 1, reason: "summarize", createdAt: "2026-12-03T12:14:00Z")])
    }
}

private func memory(
    _ id: String, kind: String, line: String, body: String = "", keywords: [String] = [], status: String = "active",
    topic: String? = "topic_g2", sensitive: Bool = false, confirmed: Bool = false, remindAt: String? = nil
) -> Memory {
    Memory(
        id: id, kind: kind, line: line, body: body, keywords: keywords, projectID: topic == nil ? nil : "proj_g2",
        topicID: topic, sensitive: sensitive, status: status, userConfirmed: confirmed,
        createdAt: "2026-12-03T12:14:00Z", updatedAt: "2026-12-03T12:14:00Z", remindAt: remindAt)
}

/// 다시 볼 날 시험용: 날짜가 있는 결정, 날짜가 없는 기록, 요약.
private let remindSample: [Memory] = [
    memory("mem_due", kind: "decision", line: "카드 정산 확인", keywords: ["정산"], remindAt: "2026-12-25T00:00:00Z"),
    memory("mem_rec", kind: "record", line: "12/20 가계부 정리를 마쳤다"),
    memory("mem_sum", kind: "topic_summary", line: "가계부 자동화 진행 요약"),
]

private let sample: [Memory] = [
    memory("mem_a", kind: "decision", line: "카드 정산일은 매달 25일", body: "결제일 변경에 맞춰 25일로 옮겼다.",
           keywords: ["정산", "결제일"], sensitive: true),
    memory("mem_b", kind: "open_item", line: "정산 알림 시각 정하기", keywords: ["알림"]),
    memory("mem_c", kind: "user_fact", line: "사용자는 아침에 보고를 받는다", topic: nil),
    memory("mem_old", kind: "decision", line: "외주 정산은 오픈 후 일괄"),
    memory("mem_sup", kind: "decision", line: "카드 정산일은 말일", status: "superseded"),
    memory("mem_arch", kind: "topic_summary", line: "지난 달 가계부 정리", status: "archived"),
]

@MainActor
private func makeModel(_ server: FakeHeadMemoryServer, log: HeadConsolidationLog = HeadConsolidationLog()) -> HeadMemoryModel {
    let model = HeadMemoryModel(service: server, log: log)
    var counter = 0
    model.makeRequestID = {
        counter += 1
        return "req-\(counter)"
    }
    return model
}

// MARK: 시험

@MainActor
@Suite struct HeadMemoryModelTests {
    // 처음 열면 현재 항목(`status=current`, 30개씩)을 읽고 종류별 수를 센다.
    @Test func startLoadsCurrentItemsAndCounts() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()
        #expect(model.head?.isAssigned == true)
        #expect(model.items.map(\.id) == ["mem_a", "mem_b", "mem_c", "mem_old"])
        #expect(model.total == 4)
        let first = await server.listCalls.first
        #expect(first == .init(kind: nil, topicID: nil, query: nil, status: "current", limit: 30, offset: 0))
        #expect(model.kindCounts[""] == 4)
        #expect(model.kindCounts["decision"] == 2)
        #expect(model.kindCounts["conflict"] == 0)
    }

    // 종류·상태 거르기는 쿼리에 그대로 실리고, `all`이면 보관·대체 항목도 나온다.
    @Test func kindAndStatusFiltersShapeTheQuery() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()

        await model.setKind("decision")
        #expect(await server.listCalls.last == .init(kind: "decision", query: nil, status: "current", limit: 30, offset: 0))
        #expect(model.items.map(\.id) == ["mem_a", "mem_old"])

        await model.setStatusFilter(.all)
        let calls = await server.listCalls
        #expect(calls.contains(.init(kind: "decision", query: nil, status: "all", limit: 30, offset: 0)))
        #expect(model.items.map(\.id) == ["mem_a", "mem_old", "mem_sup"])
        #expect(model.kindCounts["decision"] == 3)
        #expect(model.kindCounts["topic_summary"] == 1)

        await model.setKind(nil)
        #expect(model.items.count == 6)
    }

    // 검색어는 앞뒤 공백을 빼고 `q`로 보낸다. 빈 검색어는 `q`를 뺀다.
    @Test func searchSendsTrimmedQuery() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()

        model.query = "  정산 "
        await model.reload()
        #expect(await server.listCalls.last?.query == "정산")
        #expect(model.items.map(\.id) == ["mem_a", "mem_b", "mem_old"])

        model.query = "   "
        await model.reload()
        #expect(await server.listCalls.last?.query == nil)
        #expect(model.items.count == 4)
    }

    // 다음 쪽은 지금 든 수를 `offset`으로 이어 붙인다.
    @Test func loadMoreUsesOffset() async {
        let many = (0..<45).map { memory("mem_\($0)", kind: "decision", line: "결정 \($0)") }
        let server = FakeHeadMemoryServer(memories: many)
        let model = makeModel(server)
        await model.reload()
        #expect(model.items.count == 30 && model.total == 45 && model.hasMore)
        await model.loadMore()
        #expect(await server.listCalls.last?.offset == 30)
        #expect(model.items.count == 45 && !model.hasMore)
    }

    // 고르면 상세(출처·연결·이력)를 읽고 출처 주제를 알아 둔다.
    @Test func selectLoadsDetailAndSourceTopics() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_a")
        #expect(model.selectedID == "mem_a")
        #expect(model.detail?.memory.line == "카드 정산일은 매달 25일")
        #expect(model.detail?.sources.first?.seqFrom == 12)
        #expect(model.detail?.memory.sensitive == true)
        #expect(model.topics["topic_g2"]?.flightCode == "HJ204")
        #expect(model.rebuildTopicID == "topic_g2")
        let topic = await model.topic(for: "topic_tower")
        #expect(topic?.projectID == "proj_tower")
    }

    // 고치기는 바뀐 필드만 보내고, 응답의 사용자 확인 표시가 상세와 목록에 함께 반영된다.
    @Test func editSendsOnlyChangedFieldsAndMarksConfirmed() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_a")
        model.beginEdit()
        #expect(model.draft?.keywords == "정산, 결제일")
        model.draft?.line = "카드 정산일은 매달 24일"
        model.draft?.keywords = "정산, 결제일, 24일,  정산 "
        await model.saveEdit()

        let calls = await server.updateCalls
        #expect(calls == [.init(id: "mem_a", line: "카드 정산일은 매달 24일", body: nil, keywords: ["정산", "결제일", "24일"])])
        #expect(model.draft == nil)
        #expect(model.detail?.memory.userConfirmed == true)
        #expect(model.detail?.memory.version == 2)
        #expect(model.items.first { $0.id == "mem_a" }?.userConfirmed == true)
        #expect(model.items.first { $0.id == "mem_a" }?.line == "카드 정산일은 매달 24일")
        #expect(model.notice?.contains("내가 확인") == true)
    }

    // 빈 줄은 보내지 않고 안내한다. 바뀐 게 없으면 요청 없이 고치기를 닫는다.
    @Test func editRejectsEmptyLineAndSkipsNoChange() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_b")
        model.beginEdit()
        model.draft?.line = "   "
        await model.saveEdit()
        #expect(model.error == "목차 줄은 비울 수 없어요.")
        #expect(model.draft != nil)

        model.draft = HeadMemoryDraft(model.detail!.memory)
        await model.saveEdit()
        #expect(model.draft == nil)
        #expect(await server.updateCalls.isEmpty)
    }

    // 지우면 목록·선택에서 빠지고 전체 수가 준다. 헤드 상태도 다시 읽는다.
    @Test func deleteRemovesFromList() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        var headChanged = 0
        model.onHeadChanged = { headChanged += 1 }
        await model.start()
        await model.select("mem_b")
        let headCallsBefore = await server.headCalls
        await model.delete("mem_b")

        #expect(await server.deleteCalls == ["mem_b"])
        #expect(!model.items.contains { $0.id == "mem_b" })
        #expect(model.total == 3)
        #expect(model.selectedID == nil && model.detail == nil)
        #expect(model.kindCounts["open_item"] == 0)
        #expect(await server.headCalls == headCallsBefore + 1)
        #expect(model.head?.memory.items == 3)
        #expect(headChanged == 1)
    }

    @Test func missingDetailEndsLoadingAndAllowsAnotherSelection() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()
        await server.fail("detail", with: .http(status: 404, ServerMessage(code: "memory_not_found")))
        await model.select("mem_a")
        #expect(!model.detailLoading)
        #expect(model.selectedID == nil && model.detail == nil)
        #expect(model.items.map(\.id) == ["mem_b", "mem_c", "mem_old"])
        #expect(model.total == 3)
        #expect(model.error == "이미 지워졌거나 없는 기억이에요.")
        await server.fail("detail", with: nil)
        await model.select("mem_b")
        #expect(!model.detailLoading && model.detail?.memory.id == "mem_b")
    }

    // 이미 지워진 항목(404 memory_not_found)도 목록에서 빼고 안내한다.
    @Test func deleteNotFoundExplainsAndForgets() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()
        await server.fail("delete", with: .http(status: 404, ServerMessage(code: "memory_not_found")))
        await model.delete("mem_c")
        #expect(model.error == "이미 지워졌거나 없는 기억이에요.")
        #expect(!model.items.contains { $0.id == "mem_c" })
    }

    // 다시 만들기: 전체·구버전·이 주제가 그대로 실리고 `request_id`는 누를 때마다 새것이다.
    @Test func rebuildRequestShapes() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()
        await model.rebuild(.all)
        await model.rebuild(.outdated)
        await model.select("mem_a")
        await model.rebuild(.topic(model.rebuildTopicID!))

        let calls = await server.rebuildCalls
        #expect(calls == [
            .init(scope: .all, requestID: "req-1"),
            .init(scope: .outdated, requestID: "req-2"),
            .init(scope: .topic("topic_g2"), requestID: "req-3"),
        ])
        #expect(model.lastJob?.target == "topic_g2")
        #expect(model.notice?.contains("이 주제") == true)
    }

    // 결과를 모르는 실패(연결 끊김·5xx) 뒤 같은 범위로 다시 누르면 같은 request_id를 보낸다. 성공·분명한 거절 뒤에는 새 번호,
    // 범위가 다르면 따로 센다(계약 6절: 같은 request_id·같은 본문은 같은 작업).
    @Test func rebuildRetryAfterUnknownOutcomeReusesRequestID() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()
        await server.fail("rebuild", with: .connectionFailed(.timeout))
        await model.rebuild(.all)
        #expect(model.error != nil && model.lastJob == nil)
        await model.rebuild(.outdated)  // 다른 범위는 새 번호
        await server.fail("rebuild", with: .http(status: 502, ServerMessage()))
        await model.rebuild(.all)  // 같은 범위·결과 모름 → 같은 번호
        await server.fail("rebuild", with: nil)
        await model.rebuild(.all)  // 같은 번호로 성공
        await model.rebuild(.all)  // 성공 뒤에는 새 번호
        await server.fail("rebuild", with: .conflict(.other, ServerMessage(code: "head_not_assigned")))
        await model.rebuild(.all)
        await server.fail("rebuild", with: nil)
        await model.rebuild(.all)  // 분명한 거절 뒤에는 새 번호

        let calls = await server.rebuildCalls
        #expect(calls == [
            .init(scope: .all, requestID: "req-1"),
            .init(scope: .outdated, requestID: "req-2"),
            .init(scope: .all, requestID: "req-1"),
            .init(scope: .all, requestID: "req-1"),
            .init(scope: .all, requestID: "req-3"),
            .init(scope: .all, requestID: "req-4"),
            .init(scope: .all, requestID: "req-5"),
        ])
        #expect(model.lastJob != nil && model.error == nil)
    }

    // 결과를 모르는 번호는 기록부를 닫았다 다시 열어도(새 모델, 같은 서버 기록) 남는다.
    @Test func unknownRebuildSurvivesReopeningThePanel() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let log = HeadConsolidationLog()
        let first = makeModel(server, log: log)
        await server.fail("rebuild", with: .connectionFailed(.timeout))
        await first.rebuild(.all)
        await server.fail("rebuild", with: nil)
        let reopened = makeModel(server, log: log)
        reopened.makeRequestID = { "req-new" }
        await reopened.rebuild(.all)
        #expect(await server.rebuildCalls.map(\.requestID) == ["req-1", "req-1"])
        await reopened.rebuild(.all)
        #expect(await server.rebuildCalls.last?.requestID == "req-new")
    }

    // 기본 `request_id`는 UUID이고 매번 다르다.
    @Test func defaultRequestIDIsFreshUUID() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = HeadMemoryModel(service: server, log: HeadConsolidationLog())
        await model.rebuild(.all)
        await model.rebuild(.all)
        let ids = await server.rebuildCalls.map(\.requestID)
        #expect(ids.count == 2 && ids[0] != ids[1])
        #expect(ids.allSatisfy { UUID(uuidString: $0) != nil })
    }

    // 미리 보기는 `dry_run: true`만 보내고 목록·실행 기록·서버 항목을 바꾸지 않는다.
    @Test func previewChangesNothing() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()
        let itemsBefore = model.items
        let listCallsBefore = await server.listCalls.count
        let memoriesBefore = await server.memories

        await model.previewConsolidation()

        #expect(await server.consolidationCalls == [true])
        #expect(model.preview?.dryRun == true)
        #expect(model.preview?.changes.count == 4)
        #expect(model.items == itemsBefore)
        #expect(model.runs.isEmpty)
        #expect(await server.listCalls.count == listCallsBefore)
        #expect(await server.memories == memoriesBefore)

        model.dismissPreview()
        #expect(model.preview == nil)
    }

    // 실행하면 이번 실행 기록에 남고(종류별 수), 그 run_id만 되돌린다. 모르는 id는 서버에 묻지 않는다.
    @Test func revertOnlyRunsFromThisSession() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let log = HeadConsolidationLog()
        let model = makeModel(server, log: log)
        await model.start()

        await model.revert("c_elsewhere")
        #expect(await server.revertCalls.isEmpty)
        #expect(model.error == "이번 실행에서 돌린 정리 시간만 되돌릴 수 있어요.")

        await model.previewConsolidation()
        await model.runConsolidation()
        #expect(await server.consolidationCalls == [true, false])
        #expect(model.preview == nil)
        #expect(model.runs.count == 1)
        let run = model.runs[0]
        #expect(run.counts.map(\.action) == ["stale", "merge", "brand_new_action"])
        #expect(run.counts.map(\.count) == [2, 1, 1])
        #expect(HeadMemoryText.countsLine(run.counts) == "낡음 2 · 합침 1 · brand_new_action 1")
        // 실행 뒤 목록을 다시 읽어 낡은 항목 상태가 보인다.
        #expect(model.items.first { $0.id == "mem_old" }?.status == "stale")

        // 미리 보기의 run_id는 실행 기록에 없다.
        await model.revert("c_run42")
        #expect(await server.revertCalls.isEmpty)

        await model.revert(run.runID)
        #expect(await server.revertCalls == [run.runID])
        #expect(model.runs.first?.state == .reverted(3))
        #expect(model.notice == "정리 시간 실행을 되돌렸어요(항목 3개).")
        #expect(model.items.first { $0.id == "mem_old" }?.status == "active")

        // 이미 되돌린 실행은 다시 보내지 않는다.
        await model.revert(run.runID)
        #expect(await server.revertCalls.count == 1)

        // 같은 기록을 쓰는 새 모델(기록부를 다시 열기)도 이번 실행의 기록을 본다. 다른 기록(다른 앱 실행)은 비었다.
        #expect(makeModel(server, log: log).runs.map(\.runID) == [run.runID])
        #expect(makeModel(server, log: HeadConsolidationLog()).runs.isEmpty)
    }

    // 서버가 더는 되돌릴 수 없다고 하면(404 consolidation_not_found) 안내하고 그 실행을 막는다.
    @Test func revertExpiredRun() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.runConsolidation()
        let runID = model.runs[0].runID
        await server.fail("revert", with: .http(status: 404, ServerMessage(code: "consolidation_not_found")))
        await model.revert(runID)
        #expect(model.error == "더는 되돌릴 수 없는 정리 시간 실행이에요.")
        #expect(model.runs[0].state == .expired)
        #expect(!model.runs[0].revertible)
    }

    // 헤드 미지정이면 목록을 읽지 않고, 다시 만들기의 409 head_not_assigned를 안내한다.
    @Test func unassignedHeadAndErrorMessages() async {
        let server = FakeHeadMemoryServer(memories: sample, assigned: false)
        let model = makeModel(server)
        await model.start()
        #expect(model.headUnassigned)
        #expect(await server.listCalls.isEmpty)

        await server.fail("rebuild", with: .conflict(.other, ServerMessage(code: "head_not_assigned")))
        await model.rebuild(.all)
        #expect(model.error == "헤드가 지정되지 않았어요. 설정 > 관제실에서 헤드를 지정해 주세요.")
        #expect(model.lastJob == nil)
    }

    // 오류 코드별 안내 문구.
    @Test func errorMessages() {
        typealias M = HeadMemoryModel
        #expect(M.message(for: HejoError.conflict(.other, ServerMessage(code: "request_conflict")))
            == "같은 요청 번호로 다른 다시 만들기가 이미 있어요. 다시 눌러 주세요.")
        #expect(M.message(for: HejoError.http(status: 422, ServerMessage(code: "invalid_memory", details: ["field": .string("line")])))
            == "목차 줄을 확인해 주세요. 비울 수 없고 길이 한도가 있어요.")
        #expect(M.message(for: HejoError.http(status: 422, ServerMessage(code: "invalid_memory", details: ["field": .string("keywords")])))
            == "키워드가 너무 많거나 너무 길어요.")
        #expect(M.message(for: HejoError.notFound(.topic, ServerMessage(code: "topic_not_found"))) == "그 주제를 찾지 못했어요.")
        #expect(M.message(for: HejoError.http(status: 404, ServerMessage())).contains("헤드 기억을 아직 지원하지 않아요"))
        #expect(M.message(for: HejoError.connectionFailed(.refused)) == HejoError.connectionFailed(.refused).description)
    }

    // 고치기 422는 안내하고 초안을 남긴다.
    @Test func editInvalidKeepsDraft() async {
        let server = FakeHeadMemoryServer(memories: sample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_a")
        model.beginEdit()
        model.draft?.body = "새 본문"
        await server.fail("update", with: .http(status: 422, ServerMessage(code: "invalid_memory", details: ["field": .string("body")])))
        await model.saveEdit()
        #expect(model.error == "본문이 너무 길어요.")
        #expect(model.draft?.body == "새 본문")
        #expect(model.detail?.memory.userConfirmed == false)
    }

    // 계약의 "모르는 값은 글자 그대로": 아는 값은 한국어 이름, 모르는 값은 글자 그대로.
    @Test func unknownCodesShowVerbatim() {
        #expect(HeadMemoryText.kind("decision") == "결정")
        #expect(HeadMemoryText.kind("open_item") == "남은 일")
        #expect(HeadMemoryText.kind("mystery_kind") == "mystery_kind")
        #expect(HeadMemoryText.status("stale") == "낡음")
        #expect(HeadMemoryText.status("quarantined") == "quarantined")
        #expect(HeadMemoryText.action("merge") == "합침")
        #expect(HeadMemoryText.action("brand_new_action") == "brand_new_action")
        #expect(HeadMemoryText.relation("supersedes") == "대체")
        #expect(HeadMemoryText.relation("rhymes_with") == "rhymes_with")
        #expect(HeadMemoryText.reason("user_edit") == "내가 고침")
        #expect(HeadMemoryText.reason("migrate") == "migrate")
        #expect(HeadMemoryText.pauseReason("rate_limit") == "요율 제한")
        #expect(HeadMemoryText.pauseReason("memory_profile_missing") == "정리 담당 프로필이 없음")
        #expect(HeadMemoryText.pauseReason("hermes_unavailable") == "Hermes에 연결되지 않음")
        #expect(HeadMemoryText.pauseReason("disk_full") == "disk_full")
        #expect(HeadMemoryText.jobState("queued") == "대기")
        #expect(HeadMemoryText.jobState("paused") == "paused")
    }

    // 상태 띠의 정리 상태·시각·유효 기간 문구.
    @Test func statusAndTimeText() {
        let utc = TimeZone(secondsFromGMT: 0)!
        #expect(HeadMemoryText.health(HeadMemoryStatus(items: 1, queued: 0, failed: 0, gen: 3, paused: false)) == "정상")
        #expect(HeadMemoryText.health(HeadMemoryStatus(items: 1, queued: 2, failed: 0, gen: 3, paused: false)) == "정리 중")
        #expect(HeadMemoryText.health(HeadMemoryStatus(items: 1, queued: 0, failed: 1, gen: 3, paused: false)) == "실패 있음")
        #expect(HeadMemoryText.health(HeadMemoryStatus(items: 1, queued: 2, failed: 1, gen: 3, paused: true)) == "일시 정지")
        #expect(HeadMemoryText.time("2026-12-03T21:14:00Z", timeZone: utc) == "12/03 21:14")
        #expect(HeadMemoryText.time(nil) == "—")
        #expect(HeadMemoryText.validity(from: "2026-12-03T00:00:00Z", to: nil, timeZone: utc) == "12/03부터")
        #expect(HeadMemoryText.validity(from: "2026-12-01T00:00:00Z", to: "2026-12-03T00:00:00Z", timeZone: utc) == "12/01–12/03")
        #expect(HeadMemoryText.validity(from: nil, to: nil) == nil)
        #expect(HeadMemoryDraft.parseKeywords(" a, b ,, a\nc，d ") == ["a", "b", "c", "d"])
    }

    // MARK: 기록 종류·다시 볼 날(REQ-B6DB-07 AC-01·02)

    // 종류 거르기에 `기록`이 있고 종류별 수 다시 읽기가 `record`에도 묻는다.
    @Test func recordKindIsListedAndCounted() async {
        #expect(HeadMemoryModel.kinds.contains("record"))
        #expect(HeadMemoryText.kind("record") == "기록")
        let server = FakeHeadMemoryServer(memories: remindSample)
        let model = makeModel(server)
        await model.start()
        let calls = await server.listCalls
        #expect(calls.contains(.init(kind: "record", query: nil, status: "current", limit: 1, offset: 0)))
        #expect(model.kindCounts["record"] == 1)
        await model.setKind("record")
        #expect(model.items.map(\.id) == ["mem_rec"])
    }

    // 다시 볼 날 표시: 목록 둘째 줄 문구와 보낼 UTC 문자열(초 0).
    @Test func remindText() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let seoul = TimeZone(secondsFromGMT: 9 * 3600)!
        #expect(HeadMemoryText.remind("2026-12-25T00:00:00Z", timeZone: utc) == "다시 볼 날 12/25 00:00")
        #expect(HeadMemoryText.remind("2026-12-25T00:00:00Z", timeZone: seoul) == "다시 볼 날 12/25 09:00")
        #expect(HeadMemoryText.remind(nil) == nil)
        #expect(HeadMemoryText.remind("not-a-date") == nil)
        #expect(HeadMemoryText.time("2026-12-25T00:00:00Z", timeZone: seoul) == "12/25 09:00")
        let date = Timestamp.date(from: "2026-12-25T00:30:47Z")!
        #expect(HeadMemoryText.utcMinute(date) == "2026-12-25T00:30:00Z")
        // 새로 정할 때의 처음 값은 다음 날 오전 9:00(달력 시간대 기준).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = seoul
        let start = HeadMemoryModel.defaultRemindDate(now: Timestamp.date(from: "2026-12-21T05:10:00Z")!, calendar: calendar)
        #expect(HeadMemoryText.utcMinute(start) == "2026-12-22T00:00:00Z")
    }

    // 초안은 항목의 다시 볼 날로 시작한다.
    @Test func draftStartsFromRemindAt() async {
        let server = FakeHeadMemoryServer(memories: remindSample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_due")
        model.beginEdit()
        #expect(model.draft?.remindAt == Timestamp.date(from: "2026-12-25T00:00:00Z"))
        #expect(model.canEditRemind)
    }

    // (가) 날짜를 안 바꾸고 다른 필드만 고치면 `remind_at` 키를 보내지 않는다.
    @Test func saveWithoutRemindChangeOmitsKey() async {
        let server = FakeHeadMemoryServer(memories: remindSample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_due")
        model.beginEdit()
        model.draft?.line = "카드 정산 다시 확인"
        await model.saveEdit()
        let calls = await server.updateCalls
        #expect(calls == [.init(id: "mem_due", line: "카드 정산 다시 확인", body: nil, keywords: nil, remindAt: .none)])
        if case .some = calls.first?.remindAt { Issue.record("remind_at 키가 실렸다") }
        #expect(model.detail?.memory.remindAt == "2026-12-25T00:00:00Z")
    }

    // (나)(라) 날짜만 바꿔도 저장이 나가고, 값은 초를 0으로 맞춘 UTC `…Z`다. 응답의 날짜가 화면에 반영된다.
    @Test func saveNewRemindSendsUTCMinute() async {
        let server = FakeHeadMemoryServer(memories: remindSample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_rec")
        model.beginEdit()
        #expect(model.draft?.remindAt == nil)
        model.draft?.remindAt = Timestamp.date(from: "2026-12-30T08:15:42Z")
        await model.saveEdit()
        let calls = await server.updateCalls
        #expect(calls == [.init(id: "mem_rec", line: nil, body: nil, keywords: nil, remindAt: .some("2026-12-30T08:15:00Z"))])
        #expect(model.draft == nil)
        #expect(model.detail?.memory.remindAt == "2026-12-30T08:15:00Z")
        #expect(model.items.first { $0.id == "mem_rec" }?.remindAt == "2026-12-30T08:15:00Z")
        #expect(model.detail?.memory.version == 1)
        #expect(model.notice?.contains("다시 볼 날을 정했어요") == true)
    }

    // `다시 볼 날 정하기`는 날짜가 없던 초안에 처음 값을 넣고, 저장하면 그 값이 나간다.
    @Test func beginRemindSetsDefaultAndSaves() async {
        let server = FakeHeadMemoryServer(memories: remindSample)
        let model = makeModel(server)
        model.now = { Timestamp.date(from: "2026-12-21T05:10:33Z")! }
        await model.start()
        await model.select("mem_rec")
        model.beginEdit()
        model.beginRemind()
        let expected = HeadMemoryModel.defaultRemindDate(now: Timestamp.date(from: "2026-12-21T05:10:33Z")!)
        #expect(model.draft?.remindAt == expected)
        await model.saveEdit()
        let sent = await server.updateCalls.first?.remindAt
        #expect(sent == .some(HeadMemoryText.utcMinute(expected)))
        #expect(sent??.hasSuffix(":00Z") == true)
    }

    // (다) 있던 날짜를 비우면 `remind_at: null`(`.some(nil)`)을 보낸다.
    @Test func clearRemindSendsNull() async {
        let server = FakeHeadMemoryServer(memories: remindSample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_due")
        model.beginEdit()
        model.clearRemind()
        await model.saveEdit()
        let calls = await server.updateCalls
        #expect(calls == [.init(id: "mem_due", line: nil, body: nil, keywords: nil, remindAt: .some(nil))])
        #expect(model.detail?.memory.remindAt == nil)
        #expect(model.notice == "다시 볼 날을 지웠어요.")
    }

    // (마) 아무것도 안 바꾸면(날짜가 있는 항목, 날짜를 바꿨다 되돌린 경우 포함) 요청이 없다.
    @Test func saveWithNoChangeSendsNothing() async {
        let server = FakeHeadMemoryServer(memories: remindSample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_due")
        model.beginEdit()
        await model.saveEdit()
        #expect(model.draft == nil)

        model.beginEdit()
        model.draft?.remindAt = Timestamp.date(from: "2027-01-01T00:00:00Z")
        model.draft?.remindAt = Timestamp.date(from: "2026-12-25T00:00:00Z")
        await model.saveEdit()

        await model.select("mem_rec")
        model.beginEdit()
        model.clearRemind()
        await model.saveEdit()
        #expect(await server.updateCalls.isEmpty)
    }

    // 요약·모순 항목에서는 다시 볼 날 편집이 꺼져 있고, 정하기를 눌러도 초안이 바뀌지 않으며 키도 보내지 않는다.
    @Test func summaryKindsCannotRemind() async {
        #expect(HeadMemoryModel.canRemind(kind: "decision"))
        #expect(HeadMemoryModel.canRemind(kind: "open_item"))
        #expect(HeadMemoryModel.canRemind(kind: "user_fact"))
        #expect(HeadMemoryModel.canRemind(kind: "record"))
        #expect(!HeadMemoryModel.canRemind(kind: "topic_summary"))
        #expect(!HeadMemoryModel.canRemind(kind: "project_summary"))
        #expect(!HeadMemoryModel.canRemind(kind: "conflict"))
        #expect(!HeadMemoryModel.canRemind(kind: "mystery_kind"))

        let server = FakeHeadMemoryServer(memories: remindSample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_sum")
        #expect(!model.canEditRemind)
        model.beginEdit()
        model.beginRemind()
        #expect(model.draft?.remindAt == nil)
        model.draft?.line = "가계부 자동화 요약"
        await model.saveEdit()
        let calls = await server.updateCalls
        #expect(calls == [.init(id: "mem_sum", line: "가계부 자동화 요약", body: nil, keywords: nil, remindAt: .none)])
    }

    // 날짜 저장 422(`details.field: "remind_at"`)는 안내하고 초안을 남긴다.
    @Test func invalidRemindExplainsAndKeepsDraft() async {
        let error = HejoError.http(status: 422, ServerMessage(code: "invalid_memory", details: ["field": .string("remind_at")]))
        #expect(HeadMemoryModel.message(for: error) == "다시 볼 날을 저장하지 못했어요. 날짜를 다시 골라 주세요.")
        let server = FakeHeadMemoryServer(memories: remindSample)
        let model = makeModel(server)
        await model.start()
        await model.select("mem_rec")
        model.beginEdit()
        model.draft?.remindAt = Timestamp.date(from: "2026-12-30T08:15:00Z")
        await server.fail("update", with: error)
        await model.saveEdit()
        #expect(model.error == "다시 볼 날을 저장하지 못했어요. 날짜를 다시 골라 주세요.")
        #expect(model.draft?.remindAt == Timestamp.date(from: "2026-12-30T08:15:00Z"))
        #expect(model.detail?.memory.remindAt == nil)
    }
}
