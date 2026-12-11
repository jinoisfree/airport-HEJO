// HEJO 공용 버튼 반응(올림·누름). 모든 화면의 맞춤 버튼은 이 스타일 이름만 쓴다.
// 수치는 `HejoButtonMetrics` 한 곳에 두고, AppKit 버튼(펫 말풍선)도 같은 상수를 읽는다.
import SwiftUI

/// 버튼 올림·누름 효과의 수치 원본. SwiftUI 스타일과 AppKit 버튼이 함께 쓴다.
enum HejoButtonMetrics {
    /// 올림(마우스가 위에 있음) 전환 시간(초).
    static let hoverDuration: Double = 0.12
    /// 누름 전환 시간(초).
    static let pressDuration: Double = 0.10
    /// 누를 때 크기 배율(기본 모양만, `.row`는 줄지 않는다).
    static let pressedScale: CGFloat = 0.97
    /// 올림 때 밝기 변화(기본 모양). 양수면 밝아진다.
    static let hoverBrightness: Double = 0.06
    /// 누름 때 밝기 변화(기본 모양). 음수면 어두워진다.
    static let pressedBrightness: Double = -0.06
    /// 쉬는 상태의 불투명도(기본 모양). 올리면 1로 올라간다.
    static let restingOpacity: Double = 0.92
    /// `.row`의 올림 바탕 불투명도(글자색 위에 얹는 옅은 바탕).
    static let rowHoverFill: Double = 0.06
    /// `.row`의 누름 바탕 불투명도.
    static let rowPressedFill: Double = 0.12

    /// 상태별 크기 배율. 비활성은 반응하지 않고, '동작 줄이기'에서는 크기를 바꾸지 않는다.
    static func scale(kind: HejoButtonStyle.Kind, pressed: Bool, enabled: Bool, reduceMotion: Bool) -> CGFloat {
        guard enabled, pressed, !reduceMotion, kind == .standard else { return 1 }
        return pressedScale
    }

    /// 상태별 밝기 변화(기본 모양만). 비활성은 0.
    static func brightness(kind: HejoButtonStyle.Kind, hovered: Bool, pressed: Bool, enabled: Bool) -> Double {
        guard enabled, kind == .standard else { return 0 }
        if pressed { return pressedBrightness }
        return hovered ? hoverBrightness : 0
    }

    /// 상태별 불투명도(기본 모양만). 비활성은 SwiftUI의 비활성 표시에 맡기고 1을 쓴다.
    static func opacity(kind: HejoButtonStyle.Kind, hovered: Bool, pressed: Bool, enabled: Bool) -> Double {
        guard enabled, kind == .standard else { return 1 }
        return (hovered || pressed) ? 1 : restingOpacity
    }

    /// 상태별 바탕 불투명도(`.row`만). 비활성은 0.
    static func rowFill(kind: HejoButtonStyle.Kind, hovered: Bool, pressed: Bool, enabled: Bool) -> Double {
        guard enabled, kind == .row else { return 0 }
        if pressed { return rowPressedFill }
        return hovered ? rowHoverFill : 0
    }
}

/// HEJO 공용 버튼 스타일. `.buttonStyle(.hejo)` 또는 큰 누름 영역은 `.buttonStyle(.hejo(.row))`.
struct HejoButtonStyle: ButtonStyle {
    enum Kind: Sendable, Equatable {
        /// 작은 버튼·아이콘: 올림에 밝아지고, 누름에 줄며 어두워진다.
        case standard
        /// 줄·상자: 크기는 그대로, 옅은 바탕이 깔리고 누르면 진해진다.
        case row
    }

    var kind: Kind = .standard

    func makeBody(configuration: Configuration) -> some View {
        HejoButtonBody(configuration: configuration, kind: kind)
    }
}

private struct HejoButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: HejoButtonStyle.Kind
    @Environment(\.isEnabled) private var isEnabled
    @EffectiveReduceMotion private var reduceMotion
    @Local private var hovered = false

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .contentShape(Rectangle())
            .background {
                if kind == .row {
                    Rectangle().fill(Color.primary.opacity(
                        HejoButtonMetrics.rowFill(kind: kind, hovered: hovered, pressed: pressed, enabled: isEnabled)))
                }
            }
            .opacity(HejoButtonMetrics.opacity(kind: kind, hovered: hovered, pressed: pressed, enabled: isEnabled))
            .brightness(HejoButtonMetrics.brightness(kind: kind, hovered: hovered, pressed: pressed, enabled: isEnabled))
            .scaleEffect(HejoButtonMetrics.scale(
                kind: kind, pressed: pressed, enabled: isEnabled, reduceMotion: reduceMotion))
            .animation(.easeOut(duration: HejoButtonMetrics.pressDuration), value: pressed)
            .animation(.easeOut(duration: HejoButtonMetrics.hoverDuration), value: hovered)
            .onHover { hovered = $0 }
    }
}

extension ButtonStyle where Self == HejoButtonStyle {
    /// 기본 HEJO 버튼 반응.
    static var hejo: HejoButtonStyle { HejoButtonStyle() }
    /// 모양을 고른 HEJO 버튼 반응(`.row`: 줄·상자).
    static func hejo(_ kind: HejoButtonStyle.Kind) -> HejoButtonStyle { HejoButtonStyle(kind: kind) }
}
