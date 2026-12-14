/// 금융 담당 대화에는 외부 전송을 허용하는 명령이 없다.
public enum FinanceChatCommand: Sendable {
    case state
    case assign(revision: String, profile: String)
    case new(revision: String)
    case ask(revision: String, requestID: String, month: String, text: String)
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
        case let .stop(revision, requestID):
            return ["action": "chat_stop", "revision": revision, "request_id": requestID]
        case let .revoke(revision):
            return ["action": "chat_consent", "revision": revision, "consent": "false"]
        }
    }
}
