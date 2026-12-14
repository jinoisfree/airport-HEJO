import Foundation

public enum FinanceChatCommand: Sendable {
    case state
    case topics(revision: String)
    case select(revision: String, topicID: String)
    case complete(revision: String, topicID: String)
    case reopen(revision: String, topicID: String)
    case entryPreview(revision: String, topicID: String, requestID: String, month: String, text: String)
    case entryConfirm(revision: String, topicID: String, requestID: String, digest: String)
    case entryCancel(revision: String, topicID: String, requestID: String, digest: String)
    case assign(revision: String, profile: String)
    case new(revision: String)
    case ask(revision: String, requestID: String, month: String, text: String, topicID: String? = nil)
    case capabilities(revision: String)
    case preview(revision: String, requestID: String, month: String, text: String, topicID: String? = nil)
    /// 사용자가 미리보기의 대상과 자료를 확인하고 이번 한 번의 전송에 동의한 경우에만 사용한다.
    case analyze(revision: String, requestID: String, month: String, text: String, digest: String, topicID: String? = nil)
    case stop(revision: String, requestID: String, topicID: String? = nil)
    case revoke(revision: String)

    public var fields: [String: String] {
        switch self {
        case let .topics(revision):
            return ["action": "chat_topics", "revision": revision]
        case let .select(revision, topicID):
            return ["action": "chat_select", "revision": revision, "topic_id": topicID]
        case let .complete(revision, topicID):
            return ["action": "chat_complete", "revision": revision, "topic_id": topicID]
        case let .reopen(revision, topicID):
            return ["action": "chat_reopen", "revision": revision, "topic_id": topicID]
        case let .entryPreview(revision, topicID, requestID, month, text):
            return ["action": "chat_entry_preview", "revision": revision, "topic_id": topicID,
                    "request_id": requestID, "month": month, "text": text]
        case let .entryConfirm(revision, topicID, requestID, digest):
            return ["action": "chat_entry_confirm", "revision": revision, "topic_id": topicID,
                    "request_id": requestID, "digest": digest, "confirm": "true"]
        case let .entryCancel(revision, topicID, requestID, digest):
            return ["action": "chat_entry_cancel", "revision": revision, "topic_id": topicID,
                    "request_id": requestID, "digest": digest]
        case .state:
            return ["action": "chat_state"]
        case let .assign(revision, profile):
            return ["action": "chat_assign", "revision": revision, "profile": profile]
        case let .new(revision):
            return ["action": "chat_new", "revision": revision]
        case let .ask(revision, requestID, month, text, topicID):
            var fields = ["action": "chat_ask", "revision": revision, "request_id": requestID,
                    "month": month, "text": text]
            fields["topic_id"] = topicID
            return fields
        case let .capabilities(revision):
            return ["action": "chat_capabilities", "revision": revision]
        case let .preview(revision, requestID, month, text, topicID):
            var fields = ["action": "chat_preview", "revision": revision, "request_id": requestID,
                    "month": month, "text": text]
            fields["topic_id"] = topicID
            return fields
        case let .analyze(revision, requestID, month, text, digest, topicID):
            var fields = ["action": "chat_analyze", "revision": revision, "request_id": requestID,
                    "month": month, "text": text, "digest": digest, "consent": "true"]
            fields["topic_id"] = topicID
            return fields
        case let .stop(revision, requestID, topicID):
            var fields = ["action": "chat_stop", "revision": revision, "request_id": requestID]
            fields["topic_id"] = topicID
            return fields
        case let .revoke(revision):
            return ["action": "chat_consent", "revision": revision, "consent": "false"]
        }
    }
}

public struct FinanceChatCapabilities: Equatable, Sendable {
    public let profile: String
    public let provider: String
    public let model: String
    public let ready: Bool
    public let reason: String
}

public struct FinanceChatPreview: Equatable, Sendable {
    public let profile: String
    public let provider: String
    public let model: String
    public let payload: String
    public let digest: String
}

public struct FinanceChatTopic: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let preview: String
    public let selected: Bool
    public let completed: Bool

    fileprivate init?(_ row: [String: String]) {
        guard row["type"] == "chat_topic", let id = row["topic_id"],
              id.wholeMatch(of: /[A-Za-z0-9_-]{1,64}/) != nil,
              let title = row["title"], let preview = row["preview"],
              let selected = Bool(row["selected"] ?? ""), let completed = Bool(row["completed"] ?? "")
        else { return nil }
        self.id = id
        self.title = title
        self.preview = preview
        self.selected = selected
        self.completed = completed
    }
}

public struct FinanceEntryPreview: Equatable, Sendable {
    public let amount: Int
    public let date: String
    public let merchant: String
    public let category: String
    public let digest: String
}

extension FinanceResponse {
    public var chatTopics: [FinanceChatTopic]? {
        let topics = rows.compactMap(FinanceChatTopic.init)
        guard Set(topics.map(\.id)).count == rows.count,
              rows.isEmpty || topics.filter(\.selected).count == 1 else { return nil }
        return topics
    }

    public var entryPreview: FinanceEntryPreview? {
        guard rows.count == 1, let row = rows.first, row["type"] == "chat_entry_preview",
              row["currency"] == "KRW", row["direction"] == "expense",
              let value = row["amount"], let amount = Int(value), amount > 0, String(amount) == value,
              let date = row["date"], date.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil,
              let merchant = row["merchant"], let category = row["category"],
              !merchant.isEmpty, !category.isEmpty,
              let digest = row["digest"], digest.wholeMatch(of: /[0-9a-f]{64}/) != nil else { return nil }
        return FinanceEntryPreview(amount: amount, date: date, merchant: merchant, category: category, digest: digest)
    }

    public var confirmedTransactionID: String? {
        guard rows.count == 1, let row = rows.first, row["type"] == "chat_entry_result",
              let id = row["transaction_id"], !id.isEmpty else { return nil }
        return id
    }

    /// 준비되지 않은 미리보기 요청도 이 행을 반환한다.
    public var chatCapabilities: FinanceChatCapabilities? {
        guard rows.count == 1, let row = rows.first, row["type"] == "chat_capabilities",
              let profile = row["profile"], let provider = row["provider"], let model = row["model"],
              let value = row["ready"], let ready = Bool(value), let reason = row["reason"],
              ["ready", "unassigned", "unset", "unavailable", "unsupported", "missing_key"].contains(reason),
              ready == (reason == "ready"),
              !ready || Self.hasTarget(profile, provider, model) else { return nil }
        return FinanceChatCapabilities(profile: profile, provider: provider, model: model, ready: ready, reason: reason)
    }

    public var chatPreview: FinanceChatPreview? {
        guard rows.count == 1, let row = rows.first, row["type"] == "chat_preview",
              let profile = row["profile"], let provider = row["provider"], let model = row["model"],
              Self.hasTarget(profile, provider, model),
              let digest = row["digest"], digest.wholeMatch(of: /[0-9a-f]{64}/) != nil,
              let payload = row["payload"],
              let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              !object.isEmpty else { return nil }
        return FinanceChatPreview(profile: profile, provider: provider, model: model, payload: payload, digest: digest)
    }

    private static func hasTarget(_ profile: String, _ provider: String, _ model: String) -> Bool {
        [profile, provider, model].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
