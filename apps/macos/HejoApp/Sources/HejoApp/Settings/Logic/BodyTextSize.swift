// HEJO v1-1 신규(갈래 FONT, REQ-HV11-14). 채팅 말풍선 본문 글자 크기 설정의 해석 규칙(순수).
// 저장은 UserDefaults 키 `SettingsKeys.chatBodySize`(숫자). 화면 반영은 `Terminal/Markdown`의 `BodyTextSizeSource`가 한다.
import Foundation

/// 본문 글자 크기 선택지. 값은 pt. 기본은 `MarkdownMetrics.referenceBodySize`(13.5)와 같다.
enum BodyTextSize: Double, CaseIterable, Identifiable, Sendable {
    case small = 12
    case standard = 13.5
    case large = 15
    case extraLarge = 17

    var id: Double { rawValue }

    /// 설정 창 선택지 글.
    var title: String {
        switch self {
        case .small: return "작게"
        case .standard: return "기본"
        case .large: return "크게"
        case .extraLarge: return "아주 크게"
        }
    }

    /// 선택지에 보이는 글(`작게 12` 등).
    var label: String {
        let number = rawValue == rawValue.rounded() ? String(Int(rawValue)) : String(rawValue)
        return "\(title) \(number)"
    }

    static let defaultValue: BodyTextSize = .standard
    /// 저장 키(UserDefaults, 숫자).
    static let key = SettingsKeys.chatBodySize

    /// 저장값 해석. 없거나 네 값 중 하나가 아니면(문자열·다른 숫자·NaN 포함) 기본(13.5).
    static func resolve(_ stored: Any?) -> BodyTextSize {
        let number: Double?
        switch stored {
        case let value as NSNumber where CFGetTypeID(value) != CFBooleanGetTypeID(): number = value.doubleValue
        case let value as Double: number = value
        case let value as Int: number = Double(value)
        default: number = nil
        }
        guard let number, number.isFinite else { return defaultValue }
        return allCases.first { abs($0.rawValue - number) < 0.0001 } ?? defaultValue
    }

    /// 저장소에서 읽는다.
    static func read(from defaults: UserDefaults) -> BodyTextSize { resolve(defaults.object(forKey: key)) }

    /// 저장소에 쓴다(숫자).
    static func write(_ size: BodyTextSize, to defaults: UserDefaults) { defaults.set(size.rawValue, forKey: key) }
}
