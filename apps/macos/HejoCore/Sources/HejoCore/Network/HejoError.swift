import Foundation

/// 서버가 알려 준 오류 내용(본문의 `error {code, message, details}` 또는 Hermes의 `detail`).
public struct ServerMessage: Sendable, Equatable {
    public var code: String?
    public var message: String?
    public var details: [String: JSONValue]

    public init(code: String? = nil, message: String? = nil, details: [String: JSONValue] = [:]) {
        self.code = code
        self.message = message
        self.details = details
    }
}

public enum ConnectionFailure: Sendable, Equatable {
    /// 연결 거부(서버가 떠 있지 않음).
    case refused
    /// 시간 초과.
    case timeout
    /// 그 밖의 네트워크 실패(`URLError` 코드).
    case other(code: Int)
}

public enum NotFoundResource: Sendable, Equatable {
    case project, topic, pending, template
    /// 없거나 다른 주제의 첨부 id(`attachment_not_found`).
    case attachment
    /// Hermes에 없는 프로필.
    case profile
    /// 없는 전달 id(`delivery_not_found`).
    case delivery
    /// 사진이 없는 직원(`avatar_not_found`). `PluginClient.agentAvatar`는 이것을 던지지 않고 `.noPicture`로 돌려준다.
    case avatar
    /// 서버에 올바르게 게시된 앱 빌드가 없다(`app_release_not_found`).
    case appRelease
}

/// 409 충돌의 구체적 이유(계약 12절).
public enum ConflictReason: Sendable, Equatable {
    case topicArchived
    /// 삭제한 주제의 시작 요청을 같은 키로 재전송했다.
    case topicDeleted
    /// 이미 응답된 허락·질문. 처음 응답의 `resolved_by`·`resolved_at`은 `ServerMessage.details`에 있다.
    case alreadyResolved
    case memberBusy, projectBusy, topicBusy
    case topicPinLimit
    case profileExists
    /// 실패(`failed`)가 아닌 전달을 다시 시도하려 했다(`delivery_not_retryable`).
    case deliveryNotRetryable
    /// 그 (주제, 직원)에 진행 중인 전달이 있어 압축할 수 없다(`agent_busy`).
    case agentBusy
    /// 다른 HEJO 프로젝트가 같은 작업 폴더를 쓴다(`workspace_in_use`, `details["project_id"]`).
    case workspaceInUse
    /// 그 프로필이 이미 다른 프로젝트의 고객 채널에 연결돼 있다(`customer_channel_in_use`, `details["profile"]`·`details["project_id"]`=이미 연결된 프로젝트).
    case customerChannelInUse
    /// Hermes가 확인을 요구한다(비싼 모델 등, `confirmation_required`). 안내문은 `ServerMessage.message`.
    /// 같은 요청에 `confirm: true`를 붙여 다시 보내면 적용된다.
    case confirmationRequired
    /// 내려받기를 요청한 앱 빌드가 지금 게시된 빌드와 다르다(`app_release_changed`, `details["current_build"]`).
    /// `GET /app/release`를 다시 읽고 처음부터 한다.
    case appReleaseChanged
    /// 계약 표에 없는 409 코드.
    case other
}

public enum CursorExpiredReason: String, Sendable, Equatable {
    case ttl, epoch, retention
}

/// HejoCore가 던지는 오류. 계약 12절 표와 일치하고, 자격 문제(401)·권한 문제(403)·연결 실패를 서로 다른 케이스로 둔다.
/// 조용한 재시도나 빈 결과로 바꾸지 않는다.
public enum HejoError: Error, Sendable, Equatable {
    // 연결·인증
    /// 401: 토큰·세션이 없거나 틀림·만료(다시 로그인·토큰 다시 읽기).
    case unauthorized(ServerMessage)
    /// 403: 권한 없음(401과 구별).
    case forbidden(ServerMessage)
    /// HTTP 응답이 없는 실패(연결 거부·시간 초과 등).
    case connectionFailed(ConnectionFailure)
    /// 404 `Plugin not found`: `hejo_app`이 `plugins.enabled`에 없다.
    case pluginNotEnabled
    /// `/api/status`의 `auth_required`가 거짓: 게이트(비밀번호 로그인)가 꺼진 Hermes. 앱은 접속하지 않는다(계약 1.2절).
    case passwordLoginRequired
    /// 503 `no auth providers registered`: 로그인 제공자가 없다.
    case noAuthProviders

    // 요청 오류
    case invalidRequest(ServerMessage)
    /// 400 `invalid_workspace`: 작업 폴더가 홈 밖(`outside_home`)이거나 없거나(`not_found`) 폴더가 아니다(`not_a_directory`). `details["reason"]`에 이유.
    case invalidWorkspace(ServerMessage)
    case invalidValue(ServerMessage)
    /// 설정에 모르는 필드. 값이 유효한데 Hermes가 지원하지 않는 것은 오류가 아니라 `applied: false`다.
    case unsupportedSetting(ServerMessage)
    case invalidCursor(ServerMessage)
    case notFound(NotFoundResource, ServerMessage)
    case conflict(ConflictReason, ServerMessage)
    /// 422: 받는 직원 없음(멘션·마지막 답 직원·담당 모두 없음). 아무것도 저장되지 않았다.
    case noRecipient(ServerMessage)
    /// 422: 멘션·담당·설정 대상 직원이 프로젝트 멤버가 아님. 아무것도 저장되지 않았다.
    case notAMember(profiles: [String], ServerMessage)
    /// 410: 페이지 커서 또는 이벤트 `since` 만료. 이미 보인 내용은 두고 처음부터 다시 불러온다.
    case cursorExpired(reason: CursorExpiredReason?, ServerMessage)
    /// 413 `attachment_too_large`: 첨부 하나가 16 MiB(`ContractConstants.attachmentMaxBytes`)를 넘는다. 아무것도 저장되지 않았다.
    case attachmentTooLarge(ServerMessage)
    /// 400 `too_many_attachments`: 이미지 10개 또는 총 20개를 넘는다(`ContractConstants.attachmentMaxImages`·`attachmentMaxTotal`). 아무것도 저장되지 않았다.
    case tooManyAttachments(ServerMessage)

    // 서버 오류
    case hermesUnavailable(ServerMessage)
    case hermesError(ServerMessage)
    case databaseUnavailable(ServerMessage)
    case internalError(ServerMessage)
    /// 계약 표에 없는 HTTP 오류.
    case http(status: Int, ServerMessage)

    // 클라이언트 쪽
    /// 사용자가 입력한 기준 주소가 규칙(계약 1.8절)에 맞지 않는다. 연결은 시도하지 않았다.
    case invalidAddress(String)
    /// 응답은 왔지만 계약 모양이 아니다.
    case decoding(String)
    /// 키체인 등 인증 정보 저장소 실패(값은 담지 않는다).
    case credentialStore(String)
    case unexpected(String)

    /// 자격 문제(401)인가.
    public var isAuthenticationProblem: Bool {
        if case .unauthorized = self { return true }
        return false
    }

    /// 연결 자체가 안 되는 문제인가(응답 없음).
    public var isConnectionProblem: Bool {
        if case .connectionFailed = self { return true }
        return false
    }

    /// 서버가 이 경로·메서드를 모른다(앱보다 옛 판의 서버). 오류 코드가 있는 응답은 해당하지 않는다.
    /// 코드 없는 404·405만 참이다(`detail` 내용·빈 본문 무관). `Plugin not found`는 먼저 `.pluginNotEnabled`로 분류되므로 여기 오지 않는다.
    public var isUnsupportedByServer: Bool {
        if case .http(let status, let m) = self, status == 404 || status == 405, m.code == nil { return true }
        return false
    }

    /// 서버가 알려 준 내용(있으면).
    public var serverMessage: ServerMessage? {
        switch self {
        case .unauthorized(let m), .forbidden(let m), .invalidRequest(let m), .invalidWorkspace(let m), .invalidValue(let m),
             .unsupportedSetting(let m), .invalidCursor(let m), .noRecipient(let m),
             .attachmentTooLarge(let m), .tooManyAttachments(let m),
             .hermesUnavailable(let m), .hermesError(let m), .databaseUnavailable(let m), .internalError(let m):
            return m
        case .notFound(_, let m), .conflict(_, let m), .notAMember(_, let m),
             .cursorExpired(_, let m), .http(_, let m):
            return m
        default:
            return nil
        }
    }
}

// MARK: - 분류

extension HejoError {
    /// 응답 본문에서 오류 내용을 뽑는다. 계약: 본문에 `error.code`(객체)가 있으면 그 코드로, 없으면 HTTP 상태와 `detail`로 분류한다.
    static func parseMessage(from body: Data) -> ServerMessage {
        guard !body.isEmpty, let json = try? JSONDecoder().decode(JSONValue.self, from: body) else {
            return ServerMessage()
        }
        guard case .object(let object) = json else { return ServerMessage() }
        if case .object(let error)? = object["error"] {
            var details: [String: JSONValue] = [:]
            if case .object(let d)? = error["details"] { details = d }
            return ServerMessage(code: error["code"]?.stringValue, message: error["message"]?.stringValue, details: details)
        }
        // Hermes 본체: {"detail": ...} 또는 게이트 모드 {"error": "unauthenticated", "detail": ..., "reason": ...}
        // 또는 {"error": "문자열"}(프런트엔드 미빌드).
        let detail = object["detail"]?.stringValue
        let errorString = object["error"]?.stringValue
        var details: [String: JSONValue] = [:]
        if let reason = object["reason"] { details["reason"] = reason }
        if let login = object["login_url"] { details["login_url"] = login }
        return ServerMessage(code: errorString, message: detail ?? errorString, details: details)
    }

    /// HTTP 상태와 본문을 계약 12절 표대로 분류한다(성공 상태에는 쓰지 않는다).
    static func classify(status: Int, body: Data) -> HejoError {
        let m = parseMessage(from: body)
        switch m.code {
        case "invalid_request": return .invalidRequest(m)
        case "invalid_workspace": return .invalidWorkspace(m)
        case "invalid_value": return .invalidValue(m)
        case "unsupported_setting": return .unsupportedSetting(m)
        case "invalid_cursor": return .invalidCursor(m)
        case "project_not_found": return .notFound(.project, m)
        case "topic_not_found": return .notFound(.topic, m)
        case "pending_not_found": return .notFound(.pending, m)
        case "template_not_found": return .notFound(.template, m)
        case "attachment_not_found": return .notFound(.attachment, m)
        case "delivery_not_found": return .notFound(.delivery, m)
        case "avatar_not_found": return .notFound(.avatar, m)
        case "app_release_not_found": return .notFound(.appRelease, m)
        case "app_release_changed": return .conflict(.appReleaseChanged, m)
        case "delivery_not_retryable": return .conflict(.deliveryNotRetryable, m)
        case "agent_busy": return .conflict(.agentBusy, m)
        case "workspace_in_use": return .conflict(.workspaceInUse, m)
        case "customer_channel_in_use": return .conflict(.customerChannelInUse, m)
        case "confirmation_required": return .conflict(.confirmationRequired, m)
        case "attachment_too_large": return .attachmentTooLarge(m)
        case "too_many_attachments": return .tooManyAttachments(m)
        case "profile_not_found": return .notFound(.profile, m)
        case "topic_archived": return .conflict(.topicArchived, m)
        case "topic_deleted": return .conflict(.topicDeleted, m)
        case "already_resolved": return .conflict(.alreadyResolved, m)
        case "member_busy": return .conflict(.memberBusy, m)
        case "project_busy": return .conflict(.projectBusy, m)
        case "topic_busy": return .conflict(.topicBusy, m)
        case "topic_pin_limit": return .conflict(.topicPinLimit, m)
        case "profile_exists": return .conflict(.profileExists, m)
        case "no_recipient": return .noRecipient(m)
        case "not_a_member":
            var profiles: [String] = []
            if case .array(let list)? = m.details["profiles"] { profiles = list.compactMap(\.stringValue) }
            return .notAMember(profiles: profiles, m)
        case "cursor_expired":
            let reason = m.details["reason"]?.stringValue.flatMap(CursorExpiredReason.init(rawValue:))
            return .cursorExpired(reason: reason, m)
        case "hermes_unavailable": return .hermesUnavailable(m)
        case "hermes_error": return .hermesError(m)
        case "db_unavailable": return .databaseUnavailable(m)
        case "internal_error": return .internalError(m)
        default: break
        }
        // 코드가 없거나 모르는 코드: HTTP 상태로 분류한다.
        switch status {
        case 401: return .unauthorized(m)
        case 403: return .forbidden(m)
        case 404 where m.message == "Plugin not found": return .pluginNotEnabled
        case 503 where m.message == "no auth providers registered": return .noAuthProviders
        case 409: return .conflict(.other, m)
        case 410: return .cursorExpired(reason: nil, m)
        default: return .http(status: status, m)
        }
    }

    /// 전송 계층 오류(`URLError` 등)를 연결 실패로 바꾼다. 취소는 `CancellationError`로 그대로 올린다.
    static func fromTransport(_ error: Error) -> Error {
        if let hejo = error as? HejoError { return hejo }
        if error is CancellationError || error is DownloadLimitExceeded { return error }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return CancellationError()
            case .timedOut:
                return HejoError.connectionFailed(.timeout)
            case .cannotConnectToHost:
                return HejoError.connectionFailed(.refused)
            default:
                return HejoError.connectionFailed(.other(code: urlError.errorCode))
            }
        }
        return HejoError.unexpected(String(describing: type(of: error)))
    }
}

extension HejoError: CustomStringConvertible {
    /// 사람이 읽는 짧은 설명. 인증 정보나 요청 본문은 담지 않는다.
    public var description: String {
        switch self {
        case .unauthorized: return "인증이 필요하거나 만료됐습니다(401)"
        case .forbidden: return "권한이 없습니다(403)"
        case .connectionFailed(.refused): return "Hermes에 연결할 수 없습니다(연결 거부)"
        case .connectionFailed(.timeout): return "Hermes 응답이 없습니다(시간 초과)"
        case .connectionFailed(.other(let code)): return "Hermes에 연결할 수 없습니다(네트워크 오류 \(code))"
        case .pluginNotEnabled: return "hejo_app 플러그인이 켜져 있지 않습니다"
        case .passwordLoginRequired: return "Hermes에서 비밀번호 로그인을 켜야 합니다"
        case .noAuthProviders: return "Hermes에 로그인 제공자가 없습니다"
        case .invalidRequest(let m), .invalidWorkspace(let m), .invalidValue(let m), .unsupportedSetting(let m), .invalidCursor(let m),
             .noRecipient(let m), .attachmentTooLarge(let m), .tooManyAttachments(let m),
             .hermesUnavailable(let m), .hermesError(let m),
             .databaseUnavailable(let m), .internalError(let m):
            return m.message ?? m.code ?? "오류"
        case .notFound(_, let m), .conflict(_, let m), .notAMember(_, let m), .cursorExpired(_, let m):
            return m.message ?? m.code ?? "오류"
        case .http(let status, _) where isUnsupportedByServer:
            return "서버가 이 기능을 아직 지원하지 않아요(HTTP \(status)). 서버의 Hermes와 hejo_app 플러그인을 최신으로 업데이트해 주세요."
        case .http(let status, let m): return "HTTP \(status): \(m.message ?? "오류")"
        case .invalidAddress(let s): return "주소가 올바르지 않다: \(s)"
        case .decoding(let s): return "응답 해석 실패: \(s)"
        case .credentialStore(let s): return "인증 정보 저장소 오류: \(s)"
        case .unexpected(let s): return "예상하지 못한 오류: \(s)"
        }
    }
}
