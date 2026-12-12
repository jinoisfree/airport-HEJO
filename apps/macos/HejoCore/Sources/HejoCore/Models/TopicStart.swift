import Foundation

/// 주제와 첫 글 한 번에 만들기(`POST /projects/{project_id}/topics/start`, hejo-v1-2)에 실어 보내는 첨부 하나.
/// 바이트는 요청 본문(`data_base64`)에만 담고 어디에도 기록하지 않는다.
public struct TopicStartAttachment: Sendable, Equatable {
    public var name: String
    public var mime: String
    public var data: Data

    public init(name: String, mime: String, data: Data) {
        self.name = name
        self.mime = mime
        self.data = data
    }
}

/// 시작 경로의 성공 응답 `201 {topic, message, deliveries, recipient_rule}`.
/// `message`·`deliveries`·`recipient_rule`은 메시지 전송 응답과 같은 모양이고 `topic`은 만든 직후의 주제다.
public struct TopicStartResult: Sendable, Equatable, Codable {
    public var topic: Topic
    public var message: Message
    public var deliveries: [Delivery]
    public var recipientRule: RecipientRule

    public init(topic: Topic, message: Message, deliveries: [Delivery], recipientRule: RecipientRule) {
        self.topic = topic
        self.message = message
        self.deliveries = deliveries
        self.recipientRule = recipientRule
    }

    enum CodingKeys: String, CodingKey {
        case topic, message, deliveries
        case recipientRule = "recipient_rule"
    }
}

/// 시작 요청의 실패를 '확정된 거절'과 '결과 모름' 두 가지로만 나눈다(hejo-v1-2 REQ-HV12-03 AC-04·05).
///
/// - `rejected`: 상태가 **4xx**이고 본문이 계약 오류 본문(`{"error": {"code": "...", ...}}`)이다. 시작 경로의 4xx는 모두
///   쓰기 전 검사에서 나오므로 아무것도 만들어지지 않았음이 보장된다. 값은 기존 분류(`HejoError.classify`)의 결과다.
/// - `unknown`: 그 밖의 모든 실패. HTTP 응답이 없음(연결 실패·시간 초과·취소), 계약 오류 본문이 없는 4xx,
///   **모든 5xx**(계약 형식 `internal_error`·`db_unavailable` 포함. 커밋 뒤의 예외도 5xx라 만들어졌는지 알 수 없다),
///   상태는 2xx인데 본문을 해석하지 못함. 서버에 주제가 만들어졌을 수 있다.
public enum TopicStartFailure: Error, Sendable, Equatable {
    case rejected(HejoError)
    case unknown(HejoError)

    /// 안에 든 오류(안내 글을 만들 때 쓴다).
    public var error: HejoError {
        switch self {
        case .rejected(let error), .unknown(let error): return error
        }
    }

    /// 상태·본문으로 실패를 나눈다(2xx 해석 실패는 호출자가 `unknown(.decoding)`으로 만든다).
    static func classify(status: Int, body: Data) -> TopicStartFailure {
        let error = HejoError.classify(status: status, body: body)
        if (400..<500).contains(status), HejoError.hasContractErrorBody(body) { return .rejected(error) }
        return .unknown(error)
    }
}

extension HejoError {
    /// 본문이 계약 오류 본문(계약 12절: 최상위 객체의 `error`가 객체이고 그 안에 문자열 `code`가 있다)인가.
    /// Hermes 본체의 `{"detail": ...}`·`{"error": "문자열"}`은 계약 오류 본문이 아니다.
    static func hasContractErrorBody(_ body: Data) -> Bool {
        guard !body.isEmpty, case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: body),
              case .object(let error)? = object["error"], let code = error["code"]?.stringValue else { return false }
        return !code.isEmpty
    }
}
