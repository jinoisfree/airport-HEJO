/// 계약 17절. 금액과 스위치도 서버가 보낸 문자열 그대로 유지한다.
public struct FinanceResponse: Codable, Sendable {
    public let rows: [[String: String]]
}
