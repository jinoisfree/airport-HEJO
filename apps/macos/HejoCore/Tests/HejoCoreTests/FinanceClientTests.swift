import Testing

@testable import HejoCore

@Suite("개인 가계부 명령")
struct FinanceClientTests {
    @Test("가계부를 다시 조회하면 직전 응답을 재사용하지 않는다")
    func freshSnapshot() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let fields = ["action": "snapshot", "month": "2026-01"]
        server.stub(.json(200, #"{"rows":[{"type":"summary","currency":"USD","total":"9007199254740993"}]}"#))
        let first = try await client.finance(fields)
        #expect(first.rows == [["type": "summary", "currency": "USD", "total": "9007199254740993"]])

        server.stub(.json(200, #"{"rows":[]}"#))
        let second = try await client.finance(fields)
        #expect(second.rows.isEmpty)
        #expect(server.requests.count == 2)
    }

    @Test("숫자로 들어온 금액은 문자열 계약 위반으로 처리한다")
    func invalidAmount() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        server.stub(.json(200, #"{"rows":[{"type":"transaction","amount":8400}]}"#))
        await #expect {
            _ = try await client.finance(["action": "snapshot"])
        } throws: { error in
            if case .decoding? = error as? HejoError { return true }
            return false
        }
    }
}
