import SwiftUI

struct BoardAlertPulse {
    let opacity: Double
    let whiteMix: Double

    init(at seconds: Double) {
        let period = 2.8
        let phase = seconds.truncatingRemainder(dividingBy: period) / period
        let intensity = (1 + cos(2 * .pi * phase)) / 2
        opacity = 0.44 + 0.56 * intensity
        whiteMix = 0.28 * intensity
    }

    func tint(_ ink: Color.Resolved) -> Color {
        func mix(_ channel: Float) -> Double {
            Double(channel) * (1 - whiteMix) + whiteMix
        }
        return Color(.sRGB, red: mix(ink.red), green: mix(ink.green), blue: mix(ink.blue))
    }
}

struct BoardAlertText: View {
    let presentation: BoardPresentation
    @EffectiveReduceMotion private var reduceMotion
    @Environment(\.self) private var environment

    var body: some View {
        let kind = presentation.kind
        let label = Text(presentation.alert)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
        if kind.animates(reduceMotion: reduceMotion) && !presentation.alert.isEmpty {
            let ink = kind.boardInk.resolve(in: environment)
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let pulse = BoardAlertPulse(at: context.date.timeIntervalSinceReferenceDate)
                label.foregroundStyle(pulse.tint(ink)).opacity(pulse.opacity)
            }
        } else {
            label.foregroundStyle(kind.boardInk)
        }
    }
}
