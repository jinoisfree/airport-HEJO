import Foundation
import HejoCore

/// 헤드가 바꿀 수 있는 이 맥의 설정 값(계약 6절 **맥 앱 설정** 표).
@MainActor
final class RemoteSettingValues: RemoteValuing {
    private let context: SettingsContext

    init(context: SettingsContext) { self.context = context }

    func current() -> [String: JSONValue] { [:] }
    func apply(key: String, value: JSONValue) async -> RemoteOutcome { .failed("이 앱에서 바꿀 수 없는 설정입니다.") }
}
