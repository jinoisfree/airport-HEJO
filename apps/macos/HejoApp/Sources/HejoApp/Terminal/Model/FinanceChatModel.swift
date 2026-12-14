import Foundation
import HejoCore
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor @Observable
final class FinanceChatModel {
    private let execute: @MainActor (FinanceChatCommand) async throws -> FinanceResponse
    private var revision = ""
    private struct DraftKey: Hashable {
        let profile: String
        let topic: String
    }
    private var drafts: [DraftKey: String] = [:]
    private(set) var topics: [FinanceChatTopic] = []
    var selectedTopic: FinanceChatTopic? { topics.first(where: \.selected) }
    var completed: Bool { selectedTopic?.completed == true }
    var entryIntent: Bool {
        draft.firstMatch(of: /(?:기록|추가)(?:해\s*(?:줘|주세요)?)?[.!]?\s*$/) != nil
    }

    struct EntryRequest: Identifiable {
        let id: String
        let revision: String
        let topicID: String
        let month: String
        let proposal: FinanceEntryPreview
    }
    private(set) var entry: EntryRequest?

    private var request: String?
    // 응답만 유실된 경우 같은 질문의 재시도에는 기존 요청 ID를 쓴다.
    private var pending: (id: String, month: String, text: String)?
    private var operation = UUID()
    private(set) var agents: [[String: String]] = []
    private(set) var messages: [[String: String]] = []
    private(set) var profile = ""
    private(set) var busy = false
    private(set) var capabilities: FinanceChatCapabilities?
    private(set) var preview: FinanceAnalysisRequest?
    private(set) var notice: String?
    private var preparing = false
    var draft = "" { didSet { if draft != oldValue { discardReviews() } } }
    var error: String?
    var onDevice = false { didSet { if !onDevice { insight = nil } } }
    private(set) var insight: String?
    var sending: Bool { request != nil }
    var name: String {
        agents.first { $0["profile"] == profile }?["name"] ?? (profile.isEmpty ? "금융 담당" : "담당자 재지정 필요")
    }

    init(client: PluginClient) { execute = { try await client.financeChat($0) } }
    init(execute: @escaping @MainActor (FinanceChatCommand) async throws -> FinanceResponse) {
        self.execute = execute
    }

    func refresh() async { await perform(nil) }
    func assign(_ profile: String) async { await perform(.assign(revision: revision, profile: profile)) }
    func newChat() async {
        guard !profile.isEmpty else { error = "먼저 금융 담당자를 선택하세요."; return }
        await perform(.new(revision: revision), interrupt: sending)
    }

    func select(_ id: String) async {
        guard topics.contains(where: { $0.id == id && !$0.selected }) else { return }
        await perform(.select(revision: revision, topicID: id), interrupt: sending)
    }

    func toggleCompletion() async {
        guard let topic = selectedTopic else { return }
        await perform(topic.completed ? .reopen(revision: revision, topicID: topic.id)
                                      : .complete(revision: revision, topicID: topic.id), interrupt: sending)
    }

    func discardReviews() {
        cancelPreview()
        guard let entry else { return }
        self.entry = nil
        Task {
            do {
                _ = try await execute(.entryCancel(revision: entry.revision, topicID: entry.topicID,
                                                   requestID: entry.id, digest: entry.proposal.digest))
            } catch {
                if revision == entry.revision && !busy {
                    self.error = "제안 취소를 확인하지 못했습니다. 확인 전에는 기록되지 않습니다."
                }
            }
        }
    }

    func confirmEntry(id: String, month: String) async -> Bool {
        guard !busy, let entry, entry.id == id, entry.month == month,
              entry.revision == revision, selectedTopic?.id == entry.topicID, !completed else { return false }
        self.entry = nil
        busy = true
        defer { busy = false }
        do {
            let response = try await execute(.entryConfirm(revision: revision, topicID: entry.topicID,
                                                           requestID: entry.id, digest: entry.proposal.digest))
            guard response.confirmedTransactionID != nil else { throw CocoaError(.coderInvalidValue) }
            draft = ""
            notice = "지출을 기록했습니다."
            return true
        } catch {
            self.error = "저장 여부를 확인할 수 없습니다. 다시 요청하기 전에 가계부를 새로고침하세요."
            return false
        }
    }

    func revoke() async { await perform(.revoke(revision: revision), interrupt: true) }

    func cancelPreview() {
        preview = nil
        if preparing {
            operation = UUID()
            preparing = false
            busy = false
        }
    }

    func prepare(month: String) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !completed, !entryIntent, !text.isEmpty, let target = capabilities, target.ready else { return }
        preparing = true
        await perform(.preview(revision: revision, requestID: UUID().uuidString, month: month, text: text, topicID: selectedTopic?.id))
    }

    func approve(id: String, month: String) async {
        guard !busy, !completed, let preview, preview.id == id else { return }
        self.preview = nil
        guard preview.month == month, preview.revision == revision,
              preview.text == draft.trimmingCharacters(in: .whitespacesAndNewlines),
              preview.target == capabilities, preview.target.profile == profile else { return }
        pending = nil
        request = id
        await perform(.analyze(revision: revision, requestID: id, month: month,
                               text: preview.text, digest: preview.digest, topicID: selectedTopic?.id))
    }

    func send(month: String) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !completed, entry == nil, !text.isEmpty, !profile.isEmpty else { return }
        if entryIntent {
            guard let topic = selectedTopic else { error = "금융 주제를 새로고침하세요."; return }
            preparing = true
            await perform(.entryPreview(revision: revision, topicID: topic.id, requestID: UUID().uuidString,
                                        month: month, text: text))
            return
        }
        let id: String
        if let pending, pending.text == text, pending.month == month {
            id = pending.id
        } else {
            id = UUID().uuidString
            pending = (id, month, text)
        }
        request = id
        await perform(.ask(revision: revision, requestID: id, month: month, text: text, topicID: selectedTopic?.id))
    }

    func stop() async {
        guard let request else { return }
        await perform(.stop(revision: revision, requestID: request, topicID: selectedTopic?.id), interrupt: true)
    }

    private func perform(_ command: FinanceChatCommand?, interrupt: Bool = false) async {
        guard !busy || interrupt else { return }
        let token = UUID()
        operation = token
        if interrupt { request = nil; pending = nil }
        if entry != nil { discardReviews() }
        preview = nil
        notice = nil
        busy = true
        error = nil
        insight = nil
        defer {
            if operation == token { busy = false; request = nil; preparing = false }
        }
        do {
            if let command {
                let response = try await execute(command)
                guard operation == token else { return }
                switch command {
                case let .entryPreview(revision, topic, id, month, _):
                    guard let proposal = response.entryPreview, proposal.date.hasPrefix(month + "-") else {
                        throw CocoaError(.coderInvalidValue)
                    }
                    entry = EntryRequest(id: id, revision: revision, topicID: topic, month: month, proposal: proposal)
                    return
                case let .preview(revision, id, month, text, _):
                    if let caps = response.chatCapabilities, caps.profile == profile, !caps.ready {
                        capabilities = caps
                    } else if let target = capabilities, let row = response.chatPreview,
                              let review = FinanceAnalysisRequest(id: id, revision: revision,
                                month: month, text: text, target: target, row: row) {
                        preview = review
                    } else {
                        throw CocoaError(.coderInvalidValue)
                    }
                    return
                case .analyze:
                    guard let result = response.rows.first, result["type"] == "chat_result" else {
                        throw CocoaError(.coderInvalidValue)
                    }
                    if result["reason"] == "duplicate" {
                        notice = "이미 접수된 요청입니다. 다시 전송하지 않았습니다."
                    } else if result["engine"] == "local" {
                        notice = "외부 분석을 마치지 못해 로컬 집계만 표시합니다."
                    }
                case .revoke, .stop:
                    notice = "이미 전달된 자료와 저장된 답변은 그대로 남습니다."
                default: break
                }
            }
            guard operation == token else { return }
            let rows = try await execute(.state).rows
            guard operation == token else { return }
            guard let state = rows.first, state["type"] == "chat_state", state["engine"] == "local",
                  state["consent"] == "false", let next = state["revision"],
                  let selected = state["profile"] else { throw CocoaError(.coderInvalidValue) }
            let listing = try await execute(.topics(revision: next))
            guard operation == token else { return }
            guard let updated = listing.chatTopics, !selected.isEmpty || updated.isEmpty else {
                throw CocoaError(.coderInvalidValue)
            }
            if let topic = selectedTopic {
                drafts[DraftKey(profile: profile, topic: topic.id)] = draft.isEmpty ? nil : draft
            }
            if next != revision || profile != selected { pending = nil }
            topics = updated
            if let topic = selectedTopic {
                draft = drafts.removeValue(forKey: DraftKey(profile: selected, topic: topic.id)) ?? ""
            } else if next != revision || profile != selected {
                draft = ""
            }
            revision = next
            profile = selected
            if capabilities?.profile != selected { capabilities = nil }
            agents = rows.filter { $0["type"] == "chat_agent" }
            messages = rows.filter { $0["type"] == "chat_message" }
            if let pending, messages.contains(where: { $0["id"] == pending.id + "-assistant" }) {
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == pending.text { draft = "" }
                self.pending = nil
            }
            if case let .analyze(sentRevision, id, _, text, _, _) = command, sentRevision == next,
               messages.contains(where: { $0["id"] == id + "-assistant" }),
               draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            request = nil
            // 구버전 서버에서 준비 상태 조회가 실패해도 로컬 대화는 유지한다.
            let caps = try? await execute(.capabilities(revision: next)).chatCapabilities
            guard operation == token else { return }
            capabilities = caps?.profile == selected ? caps : nil
            guard case let .ask(sentRevision, id, _, _, _) = command, sentRevision == next,
                  let answer = messages.first(where: { $0["id"] == id + "-assistant" })?["text"] else { return }
            if onDevice {
                let result = await Self.analyze(answer)
                if operation == token && onDevice { insight = result }
            }
        } catch {
            guard operation == token else { return }
            capabilities = nil
            notice = nil
            switch command {
            case .entryPreview:
                self.error = "선택한 달의 단일 원화 지출을 입력하세요. 예) 커피 4,500원 기록해 줘"
            case .preview:
                self.error = "전송 자료를 확인할 수 없습니다. 로컬로 질문하거나 새로고침하세요."
            case .analyze:
                self.error = "외부 분석 결과를 확인하지 못했습니다. 자동 재전송하지 않습니다. 새로고침하세요."
            case .revoke, .stop:
                self.error = "중단 또는 철회 여부를 확인하지 못했습니다. 연결을 확인하고 새로고침하세요."
            default:
                if let topic = selectedTopic {
                    drafts[DraftKey(profile: profile, topic: topic.id)] = draft
                }
                topics = []
                profile = ""
                draft = ""
                messages = []
                self.error = "금융 대화를 확인할 수 없습니다. 질문 내용과 담당자 설정을 확인하고 새로고침하세요."
            }
        }
    }

    private static func analyze(_ aggregate: String) async -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let session = LanguageModelSession(model: .default, tools: [],
                instructions: "주어진 금융 집계만 한 문장으로 한국어로 설명하세요. 투자 권유와 실행 제안은 하지 마세요.")
            if let response = try? await session.respond(to: aggregate) { return response.content }
        }
        #endif
        return "이 Mac에서 기기 내 분석을 사용할 수 없어 집계 결과만 표시합니다."
    }
}
