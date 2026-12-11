// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 입력창 칩과 선택 창 줄 앞의 기호 종류.
/// 제공자 기호는 코드로 그린다(상표 그림 파일을 저장소에 넣지 않는다). 나머지는 시스템 기호다.
enum ComposerGlyph: Equatable, Sendable {
    /// 제공자 기호: Claude는 여덟 갈래 별표, Codex는 프롬프트 모양(`>_`).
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
                    .stroke(style: StrokeStyle(lineWidth: size * 0.15, lineCap: .round))
                    .frame(width: size, height: size)
            case .provider(.codex):
                CodexPromptShape()
                    .stroke(style: StrokeStyle(lineWidth: size * 0.13, lineCap: .round, lineJoin: .round))
                    .frame(width: size, height: size)
            default:
                Image(systemName: glyph.systemImage ?? "circle").font(.system(size: size))
            }
        }
        .accessibilityHidden(true)
    }
}

/// 여덟 갈래 별표: 가운데에서 45°마다 뻗는 선 여덟 개(세로·가로 선이 조금 더 길다).
struct ClaudeAsteriskShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        for index in 0..<8 {
            let angle = Double(index) * .pi / 4 - .pi / 2
            let length = index.isMultiple(of: 2) ? radius * 0.92 : radius * 0.72
            let inner = radius * 0.12
            path.move(to: CGPoint(x: center.x + CGFloat(cos(angle)) * inner, y: center.y + CGFloat(sin(angle)) * inner))
            path.addLine(to: CGPoint(x: center.x + CGFloat(cos(angle)) * length, y: center.y + CGFloat(sin(angle)) * length))
        }
        return path
    }
}

/// 프롬프트 모양 `>_`: 왼쪽의 꺾쇠와 오른쪽 아래의 밑줄.
struct CodexPromptShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width, h = rect.height
        path.move(to: CGPoint(x: rect.minX + w * 0.10, y: rect.minY + h * 0.22))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.45, y: rect.minY + h * 0.50))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.10, y: rect.minY + h * 0.78))
        path.move(to: CGPoint(x: rect.minX + w * 0.55, y: rect.minY + h * 0.80))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.92, y: rect.minY + h * 0.80))
        return path
    }
}
