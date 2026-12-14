import Foundation
import HejoCore
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor @Observable
final class FinanceChatModel {
    private let client: PluginClient
    private var revision = ""
    private var request: String?
    // 응답만 유실된 경우 같은 질문의 재시도에는 기존 요청 ID를 쓴다.
    private var pending: (id: String, month: String, text: String)?
    private var operation = UUID()
    private(set) var agents: [[String: String]] = []
    private(set) var messages: [[String: String]] = []
    private(set) var profile = ""
    private(set) var busy = false
    var draft = ""
    var error: String?
    var onDevice = false { didSet { if !onDevice { insight = nil } } }
    private(set) var insight: String?
    var sending: Bool { request != nil }
    var name: String {
        agents.first { $0["profile"] == profile }?["name"] ?? (profile.isEmpty ? "금융 담당" : "담당자 재지정 필요")
    }

    init(client: PluginClient) { self.client = client }

    func refresh() async { await perform(nil) }
    func assign(_ profile: String) async { await perform(.assign(revision: revision, profile: profile)) }
    func newChat() async { await perform(.new(revision: revision)) }
    func revoke() async { await perform(.revoke(revision: revision), interrupt: true) }

    func send(month: String) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !text.isEmpty, !profile.isEmpty else { return }
        let id: String
        if let pending, pending.text == text, pending.month == month {
            id = pending.id
        } else {
            id = UUID().uuidString
            pending = (id, month, text)
        }
        request = id
        await perform(.ask(revision: revision, requestID: id, month: month, text: text))
    }

    func stop() async {
        guard let request else { return }
        await perform(.stop(revision: revision, requestID: request), interrupt: true)
    }

    private func perform(_ command: FinanceChatCommand?, interrupt: Bool = false) async {
        guard !busy || interrupt else { return }
        let token = UUID()
        operation = token
        if interrupt { request = nil; pending = nil }
        busy = true
        error = nil
        insight = nil
        defer {
            if operation == token { busy = false; request = nil }
        }
        do {
            if let command { _ = try await client.financeChat(command) }
            guard operation == token else { return }
            let rows = try await client.financeChat(.state).rows
            guard operation == token else { return }
            guard let state = rows.first, state["type"] == "chat_state", state["engine"] == "local",
                  state["consent"] == "false", let next = state["revision"],
                  let selected = state["profile"] else { throw CocoaError(.coderInvalidValue) }
            if next != revision || profile != selected { draft = ""; pending = nil }
            revision = next
            profile = selected
            agents = rows.filter { $0["type"] == "chat_agent" }
            messages = rows.filter { $0["type"] == "chat_message" }
            if let pending, messages.contains(where: { $0["id"] == pending.id + "-assistant" }) {
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == pending.text { draft = "" }
                self.pending = nil
            }
            guard case let .ask(sentRevision, id, _, _) = command, sentRevision == next,
                  let answer = messages.first(where: { $0["id"] == id + "-assistant" })?["text"] else { return }
            if onDevice {
                let result = await Self.analyze(answer)
                if operation == token && onDevice { insight = result }
            }
        } catch {
            guard operation == token else { return }
            messages = []
            self.error = "금융 대화를 확인할 수 없습니다. 질문 내용과 담당자 설정을 확인하고 새로고침하세요."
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
