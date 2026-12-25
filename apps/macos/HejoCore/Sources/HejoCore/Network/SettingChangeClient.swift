/// 헤드가 바꾼 설정의 카드·되돌리기와 맥 앱 설정 동기화(계약 6절 **헤드가 바꾸는 설정**·**맥 앱 설정**).
extension PluginClient {
    /// 확인 카드에 답한다. `only`를 주면 그 줄만 바꾸고 나머지는 취소한다. `deviceID`는 이 맥에서만 실행할 줄에 필요하다.
    public func answerSettingCard(
        id: String, action: SettingCardAction, only: [String]? = nil, deviceID: String? = nil
    ) async throws -> SettingChangeResult {
        try await core.sendJSON(
            SettingChangeResult.self, method: "POST", path: "/head/setting-cards/\(pathSegment(id))",
            body: CardAnswer(action: action, only: only, deviceID: deviceID))
    }

    public func undoSettingChange(id: String) async throws -> SettingChangeResult {
        try await core.sendJSON(
            SettingChangeResult.self, method: "POST", path: "/head/setting-changes/\(pathSegment(id))",
            body: ["action": "undo"])
    }

    public func appSettings(deviceID: String) async throws -> AppSettings {
        try await core.getJSON(AppSettings.self, path: "/app-settings", query: [("device_id", deviceID)])
    }

    public func reportAppSettings(_ report: AppSettingsReport) async throws -> AppSettings {
        try await core.sendJSON(AppSettings.self, method: "PUT", path: "/app-settings", body: report)
    }
}

private struct CardAnswer: Encodable {
    let action: SettingCardAction
    let only: [String]?
    let deviceID: String?
    enum CodingKeys: String, CodingKey {
        case action, only
        case deviceID = "device_id"
    }
}
