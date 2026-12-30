import Foundation
import HejoCore
import Observation

extension HubItem {
    var statusLine: String {
        switch state {
        case "waiting": "허락 \(permissions) · 질문 \(questions)"
        case "running": "작동 중"
        case "finished": "끝남"
        case "error": "오류"
        case "disconnected": "끊김"
        default: "상태 미확인"
        }
    }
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
        details = HubDetails(work: work)
    }

    let flip = DevFlipModel()
    var counts: [String:Int] { Dictionary(grouping: items, by: \.state).mapValues(\.count) }
    var items: [HubItem] = []
    var selected: String?
    var current: HubItem? { items.first { $0.id == selected } }
    var waiting: [HubItem] { items.filter { $0.state == "waiting" } }
    var notice = "연결 확인 중"
    var fresh: Set<String> = []
    private var gates: [String: Int] = [:]
    func lastUpdate(_ item: HubItem) -> String {
        if let page = details.page(item) {
            if page.state != "connected" { return "연결 끊김" }
            if let request = page.questions.first {
                return request.preview
            }
            if let line = page.timeline.last { return line.text }
        }
        if let last = work.history[item.id]?.last { return last }
        if item.state == "waiting" { return "요청 내용은 제공되지 않아요" }
        return item.statusLine
    }

    var draft: String {
        get { work.drafts[selected ?? ""] ?? "" }
        set { if let selected { work.drafts[selected] = newValue } }
    }
    func choose(_ id: String, headRequests: Set<String>) {
        flip.markSeen(headRequests)
        selected = id
    }

    var messages: [String] { work.history[selected ?? ""] ?? [] }
    var sending: Bool { work.pending.contains(selected ?? "") }
    var canSend: Bool {
        guard let item = current, ["running","waiting","finished","error"].contains(item.state), !sending else { return false }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.unicodeScalars.count <= 32768
    }
    func gate(_ item: HubItem) -> String { "G\(gates[item.id] ?? 0)" }

    func apply(_ page: HubList?) {
        guard let page, page.state == "connected" else {
            notice = "연결 끊김"
            fresh = []
            for i in items.indices { items[i].state = "disconnected" }
            return
        }
        details.listed(page.items)
        let previous = Set(waiting.map(\.id))
        let sorted = page.items.sorted { $0.state == "waiting" && $1.state != "waiting" }
        let now = Set(sorted.filter { $0.state == "waiting" }.map(\.id))
        if !gates.isEmpty { fresh = fresh.intersection(now).union(now.subtracting(previous)) }
        for item in sorted where gates[item.id] == nil { gates[item.id] = gates.count + 1 }
        if items != sorted { items = sorted }
        notice = page.skipped.map { "읽지 못한 개발 \($0)" } ?? (items.isEmpty ? "표시할 개발이 없어요" : "")
    }

    func watch(fetch: () async throws -> HubList) async {
        while !Task.isCancelled {
            let page: HubList?
            do { page = try await fetch() }
            catch HejoError.forbidden {
                apply(nil)
                notice = "관리자 로그인과 연결 설정을 확인하세요"
                return
            } catch HejoError.invalidRequest, HejoError.invalidValue, HejoError.notFound {
                apply(nil)
                notice = "서버의 개발실 지원 여부와 버전을 확인하세요"
                return
            } catch { page = nil }
            guard !Task.isCancelled else { return }
            apply(page)
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
        }
    }

    // 누른 순간의 수신자와 글을 확정한 뒤 전송한다.
    func send(_ client: PluginClient) -> Task<Void, Never>? {
        guard canSend, let item = current else { return nil }
        let id = item.id, text = draft
        work.pending.insert(id)
        return Task { await deliver(client, item: item, text: text) }
    }

    private func deliver(_ client: PluginClient, item: HubItem, text: String) async {
        let id = item.id
        defer { work.pending.remove(id) }
        let reply = try? await client.hubMessage(to: item, text: text, requestID: UUID().uuidString)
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
        if reply?.state == "disconnected", let i = items.firstIndex(where: { $0.id == id }) {
            items[i].state = "disconnected"
        }
    }
}
