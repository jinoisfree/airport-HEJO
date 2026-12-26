import Foundation

/// 헤드가 보낼 문자의 확인 카드(계약 6절 **헤드 문자**).
extension PluginClient {
    /// 서버가 문자 도우미를 기다리는 최대 시간(30초)보다 길게 기다린다. 짧으면 보낸 문자의 결과를 놓친다.
    static let smsCardTimeout: TimeInterval = 45

    /// 확인 카드에 답한다. 실패해도 다시 보내지 않는다. 답을 받지 못했으면 메시지를 다시 읽어 카드 상태를 확인한다.
    public func answerSmsCard(id: String, action: SmsCardAction) async throws -> SmsCardResult {
        let response = try await core.execute(
            method: "POST", path: "/head/sms-cards/\(pathSegment(id))",
            body: try HTTPCore.encodeBody(["action": action]), timeout: Self.smsCardTimeout)
        return try core.decode(SmsCardResult.self, from: response)
    }
}
