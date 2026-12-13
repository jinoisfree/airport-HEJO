extension PluginClient {
    /// 기기 등록·교체 응답에는 일회성 키가 포함될 수 있어 페이지 캐시에 넣지 않는다.
    public func finance(_ fields: [String: String]) async throws -> FinanceResponse {
        try await core.sendJSON(FinanceResponse.self, method: "POST", path: "/finance", body: fields)
    }
}
