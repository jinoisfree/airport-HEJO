import Foundation

public enum FinanceChatCommand: Sendable {
    case state
    case assign(revision: String, profile: String)
    case new(revision: String)
    case ask(revision: String, requestID: String, month: String, text: String)
    case capabilities(revision: String)
    case preview(revision: String, requestID: String, month: String, text: String)
    /// 사용자가 미리보기의 대상과 자료를 확인하고 이번 한 번의 전송에 동의한 경우에만 사용한다.
    case analyze(revision: String, requestID: String, month: String, text: String, digest: String)
    case stop(revision: String, requestID: String)
    case revoke(revision: String)

    public var fields: [String: String] {
        switch self {
        case .state:
            return ["action": "chat_state"]
        case let .assign(revision, profile):
            return ["action": "chat_assign", "revision": revision, "profile": profile]
        case let .new(revision):
            return ["action": "chat_new", "revision": revision]
        case let .ask(revision, requestID, month, text):
            return ["action": "chat_ask", "revision": revision, "request_id": requestID,
                    "month": month, "text": text]
        case let .capabilities(revision):
            return ["action": "chat_capabilities", "revision": revision]
        case let .preview(revision, requestID, month, text):
            return ["action": "chat_preview", "revision": revision, "request_id": requestID,
                    "month": month, "text": text]
        case let .analyze(revision, requestID, month, text, digest):
            return ["action": "chat_analyze", "revision": revision, "request_id": requestID,
                    "month": month, "text": text, "digest": digest, "consent": "true"]
        case let .stop(revision, requestID):
            return ["action": "chat_stop", "revision": revision, "request_id": requestID]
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

extension FinanceResponse {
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
