// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 입력창 칩과 선택 창 줄 앞의 기호 종류.
/// 제공자 기호는 코드로 그린다(상표 그림 파일을 저장소에 넣지 않는다). 나머지는 시스템 기호다.
enum ComposerGlyph: Equatable, Sendable {
    /// Claude는 비대칭 방사형, Codex는 여섯 고리의 매듭.
    case provider(ModelCatalog.Provider)
    /// 두 제공자 밖의 모델이거나 현재 모델을 모름.
    case otherModel
    /// 추론 능력(뇌).
    case reasoning
    /// 허용 정도. 값에 따라 방패 모양이 다르다.
    case permission(PermissionMode)

    /// 시스템 기호 이름. 코드로 그리는 제공자 기호는 `nil`.
    var systemImage: String? {
        switch self {
        case .provider: return nil
        case .otherModel: return "cpu"
        case .reasoning: return "brain"
        case .permission(let mode):
            switch mode {
            case .ask: return "checkmark.shield"
            case .acceptEdits, .plan: return "shield"
            case .bypass: return "shield.slash"
            }
        }
    }
}

/// 기호 하나를 글자 크기에 맞춰 그린다.
struct ComposerGlyphView: View {
    let glyph: ComposerGlyph
    var size: CGFloat = 13

    var body: some View {
        Group {
            switch glyph {
            case .provider(.claude):
                ClaudeAsteriskShape()
                    .fill()
                    .frame(width: size, height: size)
            case .provider(.codex):
                CodexPromptShape()
                    .fill(style: FillStyle(eoFill: true))
                    .frame(width: size, height: size)
            default:
                Image(systemName: glyph.systemImage ?? "circle").font(.system(size: size))
            }
        }
        .accessibilityHidden(true)
    }
}

/// 작은 크기에서도 끝이 뭉치지 않도록 갈래마다 길이와 각도를 달리한다.
struct ClaudeAsteriskShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = min(rect.width, rect.height) / 2
        let rays: [(CGFloat, CGFloat)] = [
            (-98, 0.99), (-69, 0.77), (-43, 0.98), (-15, 0.86),
            (14, 0.98), (46, 0.79), (73, 0.98), (103, 0.84),
            (132, 0.99), (161, 0.82), (189, 0.99), (216, 0.87), (238, 0.72)
        ]
        for (degrees, length) in rays {
            let angle = degrees * .pi / 180
            func point(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
                CGPoint(x: rect.midX + radius * (along * cos(angle) - across * sin(angle)),
                        y: rect.midY + radius * (along * sin(angle) + across * cos(angle)))
            }
            path.move(to: point(0, -0.12))
            path.addLine(to: point(length, -0.09))
            path.addLine(to: point(length - 0.03, 0.08))
            path.addLine(to: point(0, 0.12))
            path.closeSubpath()
        }
        return path
    }
}

/// 같은 곡선을 60°씩 돌려 외곽을 잇고 고리 안쪽과 중앙 육각형을 비운다.
struct CodexPromptShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var center = Path()
        var openings = Path()
        let radius = min(rect.width, rect.height) / 2
        for index in 0..<6 {
            let angle = CGFloat(index) * .pi / 3
            let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
                .scaledBy(x: radius, y: radius).rotated(by: angle)
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x, y: y).applying(transform)
            }
            if index == 0 {
                path.move(to: point(-0.60, -0.60))
                center.move(to: point(0, -0.25))
            } else {
                center.addLine(to: point(0, -0.25))
            }
            path.addCurve(to: point(0.219615, -0.819615),
                          control1: point(-0.50, -0.99), control2: point(-0.06, -1.00))
            openings.move(to: point(-0.52, 0))
            openings.addLine(to: point(-0.52, -0.45))
            openings.addCurve(to: point(0.10, -0.76),
                              control1: point(-0.52, -0.78), control2: point(-0.15, -0.95))
            openings.addLine(to: point(-0.37, -0.49))
            openings.addLine(to: point(-0.37, -0.09))
            openings.closeSubpath()
        }
        path.closeSubpath()
        center.closeSubpath()
        path.addPath(center)
        path.addPath(openings)
        return path
    }
}
