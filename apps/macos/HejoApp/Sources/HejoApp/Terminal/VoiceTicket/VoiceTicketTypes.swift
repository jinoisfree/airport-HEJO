import HejoCore
import SwiftUI

/// 헤드가 맡긴 일 하나가 말하는 탑승권에서 보이는 상태.
enum TicketPhase: Equatable {
    case working
    /// 내 답이 필요하다. `question`이면 허락이 아니라 질문이다.
    case asking(question: Bool)
    case arrived, failed, stopped
}

/// 위임 줄 하나와 그 일을 맡은 직원의 지금 상태.
struct TicketHolder: Equatable, Identifiable {
    var link: DelegationLink
    /// `nil`이면 접힌 상태다(보고까지 끝났거나 모른다). 여러 명이 한 탑승권에 있을 때는 먼저 끝난 직원이다.
    var phase: TicketPhase?
    /// 진행 중인 가장 최근 단계(생각은 단계로 치지 않는다).
    var activity: Activity?

    var id: String { link.id }
}

/// 탑승권의 상태색. 카드와 조각이 함께 쓴다.
enum TicketTone {
    /// 바탕·테두리·고리에 쓰는 색.
    static func color(_ phase: TicketPhase, scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        return switch phase {
        case .working: Color(hex: dark ? 0x5FE0A0 : 0x23A56B)
        case .asking: Color(hex: dark ? 0xFFC53D : 0xD99A00)
        case .arrived: Color(hex: dark ? 0x75BAFF : 0x2F86E0)
        case .failed: Color(hex: dark ? 0xFF7B72 : 0xD9443A)
        case .stopped: Color(hex: dark ? 0x8B8D94 : 0x74747B)
        }
    }

    /// 글자와 바코드에 쓰는 색. 밝은 화면에서는 흐린 바탕 위에서 읽히도록 더 진하다.
    static func ink(_ phase: TicketPhase, scheme: ColorScheme) -> Color {
        guard scheme != .dark else { return color(phase, scheme: scheme) }
        return switch phase {
        case .working: Color(hex: 0x1A7A50)
        case .asking: Color(hex: 0x8A5C00)
        case .arrived: Color(hex: 0x1F66B5)
        case .failed: Color(hex: 0xB3261E)
        case .stopped: Color(hex: 0x5C5C63)
        }
    }

    /// 상태색을 섞기 전의 카드 바탕.
    static func card(scheme: ColorScheme) -> Color { scheme == .dark ? Color(hex: 0x262930) : .white }
}
