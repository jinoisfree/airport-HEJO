extension PluginClient {
    public func financeChat(_ command: FinanceChatCommand) async throws -> FinanceResponse {
        if case .analyze = command { try Task.checkCancellation() }
        return try await finance(command.fields)
    }

    /// 변경이 성공하면 호출자가 선택한 월의 snapshot을 다시 요청한다.
    public func finance(_ command: FinanceCommand) async throws -> FinanceResponse {
        try await finance(command.fields)
    }

    /// 기기 등록·교체 응답에는 일회성 키가 포함될 수 있어 페이지 캐시에 넣지 않는다.
    public func finance(_ fields: [String: String]) async throws -> FinanceResponse {
        try await core.sendJSON(FinanceResponse.self, method: "POST", path: "/finance", body: fields)
    }
}
