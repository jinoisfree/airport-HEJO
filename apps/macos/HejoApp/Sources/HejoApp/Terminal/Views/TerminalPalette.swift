// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import SwiftUI

extension Color {
    /// `0xRRGGBB`와 투명도로 만든 색.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// 시안 v23의 색 토큰. 다크 = 설계도 바탕(`.bp`), 라이트 = 종이 설계도(`.bp.paper`).
/// 출발 안내판은 두 테마 모두 검은 바탕이고, 다크 테마의 채팅 카드는 어둡다(시안 v22 이후).
struct TerminalPalette {
    let isDark: Bool
    // 설계도 바탕
    let background: Color
    let ink: Color
    let line: Color
    let line2: Color
    let dim: Color
    let room: Color
    /// 호박색(허락·질문 대기, 강조).
    let accent: Color
    /// 초록(작업 중).
    let ok: Color
    // 채팅 카드
    let cardBackground: Color
    let cardInk: Color
    let cardSubtle: Color
    let cardBorder: Color
    let userBubble: Color
    let userBubbleInk: Color
    let agentBubble: Color
    let agentBubbleBorder: Color
    let ticket: Color
    let ticketStub: Color
    let ticketInk: Color
    let ticketNumber: Color
    // 입력창
    let composerBackground: Color
    let composerBorder: Color
    let composerInk: Color
    let composerDim: Color
    let composerHover: Color
    let composerTrack: Color
    let composerArc: Color
    let composerVoice: Color
    // 도장
    let stamp: Color
    let stampOpacity: Double

    static let amberInk = Color(hex: 0x1A1400)
    static let error = Color(hex: 0xFF7B72)

    static func make(isDark: Bool) -> TerminalPalette {
        if isDark {
            return TerminalPalette(
                isDark: true,
                background: Color(hex: 0x0C1522), ink: Color(hex: 0xDFE6F0),
                line: Color(hex: 0x8CAAD2, opacity: 0.35), line2: Color(hex: 0x8CAAD2, opacity: 0.15),
                dim: Color(hex: 0x7D8BA0), room: Color(hex: 0x142236, opacity: 0.72),
                accent: Color(hex: 0xF2B01E), ok: Color(hex: 0x4CC38A),
                cardBackground: Color(hex: 0x1F2126), cardInk: Color(hex: 0xE4E6EB), cardSubtle: Color(hex: 0x8B8D94),
                cardBorder: Color(hex: 0xFFFFFF, opacity: 0.06),
                userBubble: Color(hex: 0x3A3D46), userBubbleInk: Color(hex: 0xF1F2F4),
                agentBubble: Color(hex: 0x2B2D34), agentBubbleBorder: Color(hex: 0x3A3D45),
                ticket: Color(hex: 0x2B2D34), ticketStub: Color(hex: 0x302C22), ticketInk: Color(hex: 0xF1F2F4),
                ticketNumber: Color(hex: 0xFFC53D),
                composerBackground: Color(hex: 0x2B2D34), composerBorder: Color(hex: 0x474A52),
                composerInk: Color(hex: 0xD4D6DC), composerDim: Color(hex: 0x8B8D94),
                composerHover: Color.white.opacity(0.07), composerTrack: Color(hex: 0x3D4047),
                composerArc: Color(hex: 0xA1A3AA), composerVoice: Color(hex: 0x4A4C53),
                stamp: Color(hex: 0x5FE0A0), stampOpacity: 0.5)
        }
        return TerminalPalette(
            isDark: false,
            background: Color(hex: 0xF3EFE6), ink: Color(hex: 0x24324A),
            line: Color(hex: 0x24324A, opacity: 0.45), line2: Color(hex: 0x24324A, opacity: 0.07),
            dim: Color(hex: 0x6B7689), room: Color(hex: 0xFFFDF8, opacity: 0.85),
            accent: Color(hex: 0xC98A00), ok: Color(hex: 0x1F8A5B),
            cardBackground: Color(hex: 0xF7F8FA), cardInk: Color(hex: 0x171717), cardSubtle: Color(hex: 0x8A8A8F),
            cardBorder: Color(hex: 0x24324A, opacity: 0.12),
            userBubble: Color(hex: 0x171717), userBubbleInk: .white,
            agentBubble: .white, agentBubbleBorder: Color(hex: 0x171717, opacity: 0.08),
            ticket: .white, ticketStub: Color(hex: 0xFFFAF0), ticketInk: Color(hex: 0x171717),
            ticketNumber: Color(hex: 0x8A5C00),
            composerBackground: .white, composerBorder: Color(hex: 0x171717, opacity: 0.16),
            composerInk: Color(hex: 0x3F3F46), composerDim: Color(hex: 0x8A8A90),
            composerHover: Color(hex: 0x171717, opacity: 0.06), composerTrack: Color(hex: 0xE4E4E7),
            composerArc: Color(hex: 0x71717A), composerVoice: Color(hex: 0xE9E9EC),
            stamp: Color(hex: 0x1A7A50), stampOpacity: 0.72)
    }

    // MARK: 출발 안내판(두 테마 공통)

    static let boardBackground = Color(hex: 0x0A0D12)
    static let boardTile = Color(hex: 0x151A21)
    static let boardFlightInk = Color(hex: 0xCFD3DA)
    static let boardAmber = Color(hex: 0xFFC53D)
    static let boardGreen = Color(hex: 0x5FE0A0)
    /// 새 답 도착(ARRIVED) 표시: 안내판 주제 줄과 GATES 프로젝트 박스가 같이 쓴다.
    static let boardBlue = Color(hex: 0x75BAFF)
    static let boardDim = Color(hex: 0x5D6470)
    static let boardText = Color(hex: 0xE9E4D4)

    /// 글자판 칸의 글자 색(상태 색 의미).
    static func tileInk(_ tone: StatusTone) -> Color {
        switch tone {
        case .waiting: return boardAmber
        case .running: return boardGreen
        case .idle: return boardDim
        case .error: return error
        }
    }

    /// 상태 점·글씨 색(설계도 바탕 위).
    func toneColor(_ tone: StatusTone) -> Color {
        switch tone {
        case .waiting: return accent
        case .running: return ok
        case .idle: return line
        case .error: return Self.error
        }
    }

    static func avatar(_ profile: String) -> Color { Color(hex: AvatarPalette.hex(for: profile)) }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = TerminalPalette.make(isDark: true)
}

extension EnvironmentValues {
    var palette: TerminalPalette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

extension Font {
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
