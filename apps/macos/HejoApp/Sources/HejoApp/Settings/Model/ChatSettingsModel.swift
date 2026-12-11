// HEJO v1 10단계 추가 7(갈래 S). 채팅 탭의 서버 설정(S27): '직원 답 서식 안내'. 값은 서버 `GET·PUT /settings {format_guide}`가 원본이다.
import Foundation

@MainActor
final class ChatSettingsModel: ObservableObject {
    static let formatGuideTitle = "직원 답 서식 안내"
    static let formatGuideNote = "직원 탭에서 따로 정하지 않은 직원에게 쓰는 기본값이에요. 켜면 직원이 대화 첫 답에서 HEJO 서식 규칙을 안내받아요(고객에게 보내는 글에는 쓰지 않아요)"
    /// 접근성 식별자(AX 스모크가 찾는다).
    static let formatGuideIdentifier = "settings.chat.formatGuide"

    private let api: any SettingsServerAPI

    /// 서버 기본은 켬. 읽기 전에도 켬으로 보인다.
    @Published private(set) var formatGuide = true
    @Published private(set) var message: String?

    init(api: any SettingsServerAPI) { self.api = api }

    func load() async {
        do { formatGuide = try await api.formatGuide(); message = nil } catch { message = Self.text(error) }
    }

    /// S27. 화면 값을 먼저 바꾸고 `PUT /settings {format_guide}`를 보낸다. 서버가 돌려준 값을 쓰고, 실패하면 이전 값으로 되돌린다.
    @discardableResult
    func setFormatGuide(_ on: Bool) async -> Bool {
        let previous = formatGuide
        formatGuide = on
        do {
            formatGuide = try await api.setFormatGuide(on)
            message = nil
            return true
        } catch {
            formatGuide = previous
            message = "서식 안내 설정을 저장하지 못했어요. \(Self.text(error))"
            return false
        }
    }

    private static func text(_ error: Error) -> String {
        (error as? SettingsAPIError)?.displayText ?? "서버에 요청하지 못했어요."
    }
}
