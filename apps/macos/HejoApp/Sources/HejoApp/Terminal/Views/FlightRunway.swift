import SwiftUI

/// H4. 메시지 시계만 사용하므로 활동이 바뀌거나 접었다 펼쳐도 같은 궤적을 따른다.
struct FlightRunway: View {
    static let departureDuration: TimeInterval = 1.5
    let elapsed: TimeInterval
    let departureElapsed: TimeInterval?
    let reduceMotion: Bool
    @Environment(\.palette) private var palette

    struct Pose: Equatable {
        let center: CGPoint
        let degrees: Double
        let opacity: Double
        let dashPhase: CGFloat
        let glintPhase: CGFloat
        let beacon: Double
    }

    func pose(width: CGFloat) -> Pose {
        let time = reduceMotion ? 0 : max(0, elapsed)
        let lift = reduceMotion ? 0 : min(1, max(0, (departureElapsed ?? 0) / Self.departureDuration))
        // 끝 시각을 알 수 없다. 기체는 계속 전진하고 장시간 작업에서도 점선은 일정한 속도로 흐른다.
        let travel = time / (time + 12)
        let inset = min(13, width / 2)
        let x = inset + (width - 2 * inset) * travel
        let climb = min(1, max(0, (lift - 0.30) / 0.55))
        let rise = climb * climb * (3 - 2 * climb)
        let flash = time.truncatingRemainder(dividingBy: 1.8) / 1.8
        return Pose(
            center: CGPoint(x: x + 8 * rise, y: 13 - 23 * rise),
            degrees: -8 * min(1, lift / 0.30) - 22 * rise,
            opacity: 1 - rise,
            dashPhase: (time * 10).truncatingRemainder(dividingBy: 13),
            glintPhase: 13 - 40 * time.truncatingRemainder(dividingBy: 1.4),
            beacon: max(0, min(flash / 0.08, (0.18 - flash) / 0.10)))
    }

    var body: some View {
        Canvas { context, size in
            let pose = self.pose(width: size.width)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: 13))
            line.addLine(to: CGPoint(x: size.width, y: 13))
            context.stroke(line, with: .color(palette.line),
                           style: StrokeStyle(lineWidth: 2, dash: [7, 6], dashPhase: pose.dashPhase))
            context.opacity = pose.opacity
            context.translateBy(x: pose.center.x, y: pose.center.y)
            context.rotate(by: .degrees(pose.degrees))
            context.translateBy(x: -13, y: -13)
            drawTrails(in: &context, phase: pose.glintPhase)
            context.fill(Self.plane, with: .color(palette.accent))
            context.fill(Path(ellipseIn: CGRect(x: 8, y: 0, width: 4, height: 4)),
                         with: .color(.white.opacity(pose.beacon)))
        }
        .frame(height: 26)
        .accessibilityHidden(true)
    }

    private static let plane = Path { path in
        path.addLines([CGPoint(x: 1, y: 7), CGPoint(x: 3, y: 7), CGPoint(x: 7, y: 11),
                       CGPoint(x: 11, y: 11), CGPoint(x: 8, y: 1), CGPoint(x: 11, y: 1),
                       CGPoint(x: 17, y: 11), CGPoint(x: 22, y: 11)])
        path.addQuadCurve(to: CGPoint(x: 22, y: 15), control: CGPoint(x: 27, y: 13))
        for point in [CGPoint(x: 17, y: 15), CGPoint(x: 11, y: 25), CGPoint(x: 8, y: 25),
                      CGPoint(x: 11, y: 15), CGPoint(x: 7, y: 15), CGPoint(x: 3, y: 19),
                      CGPoint(x: 1, y: 19), CGPoint(x: 3, y: 13)] {
            path.addLine(to: point)
        }
        path.closeSubpath()
    }

    private func drawTrails(in context: inout GraphicsContext, phase: CGFloat) {
        let color = Color(hex: palette.isDark ? 0xCCEAFF : 0x477294)
        let vapor = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [color.opacity(0), color.opacity(0.55), color.opacity(0.92)]),
            startPoint: CGPoint(x: -36, y: 0), endPoint: CGPoint(x: 9, y: 0))
        for side: CGFloat in [-1, 1] {
            let tip = CGPoint(x: -36, y: 13 + side * 12)
            var trail = Path()
            trail.addLines([tip, CGPoint(x: 9, y: tip.y), CGPoint(x: 9, y: tip.y - side * 2)])
            trail.closeSubpath()
            context.fill(trail, with: vapor)
            var glint = Path()
            glint.move(to: CGPoint(x: 9, y: tip.y - side))
            glint.addLine(to: tip)
            context.stroke(glint, with: vapor, style: StrokeStyle(lineWidth: 1.6, dash: [13, 43], dashPhase: phase))
        }
    }
}
