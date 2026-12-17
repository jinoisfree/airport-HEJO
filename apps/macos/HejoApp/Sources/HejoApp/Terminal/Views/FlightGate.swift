import HejoCore
import SwiftUI

/// 같은 활동 행에서 실행 번호판이 완료 면으로 넘어갈 때만 회전한다.
struct FlightGate: View {
    nonisolated static let flipDuration: TimeInterval = 0.64
    let number: Int
    let state: ActivityState
    let reduceMotion: Bool

    var body: some View {
        FlightGatePlate(number: number, state: state, reduceMotion: reduceMotion)
            .animation(
                state == .done && !reduceMotion
                    ? .timingCurve(0.45, 0, 0.2, 1, duration: Self.flipDuration) : nil,
                value: state
            )
            .frame(width: 36, height: 25)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(number)단계 \(status)")
    }

    private var status: String {
        switch state {
        case .running: "실행 중"
        case .done: "완료"
        case .failed: "실패"
        }
    }
}

struct FlightGateFrame: Equatable {
    let face: ActivityState
    let degrees: Double

    init(state: ActivityState, progress: Double, reduceMotion: Bool) {
        guard state == .done && !reduceMotion else {
            face = state
            degrees = 0
            return
        }
        // 뒷면의 글자가 뒤집혀 보이지 않도록 옆면에서 교체한다.
        face = progress < 0.5 ? .running : .done
        degrees = progress < 0.5 ? progress * 180 : (progress - 1) * 180
    }
}

struct FlightGatePlate: View, Animatable {
    let number: Int
    let state: ActivityState
    let reduceMotion: Bool
    @Environment(\.palette) private var palette
    nonisolated var animatableData: Double

    init(number: Int, state: ActivityState, reduceMotion: Bool) {
        self.number = number
        self.state = state
        self.reduceMotion = reduceMotion
        // SwiftUI가 같은 id에서 직전 값부터 보간한다. 처음부터 종료된 행은 1에서 시작한다.
        animatableData = state == .running ? 0 : 1
    }

    var frameState: FlightGateFrame {
        FlightGateFrame(state: state, progress: animatableData, reduceMotion: reduceMotion)
    }

    var body: some View {
        let frame = frameState
        let running = frame.face == .running
        let mint = Color(hex: palette.isDark ? 0x7CDDC4 : 0x11725E)
        let error = palette.isDark ? TerminalPalette.error : Color(hex: 0xB3261E)
        let tint = frame.face == .failed ? error : mint
        let label = running ? String(format: "%02ld", number) : (frame.face == .done ? "OK" : "✕")
        Text(verbatim: label)
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .tracking(1).lineLimit(1).minimumScaleFactor(0.5)
            .foregroundStyle(running ? TerminalPalette.amberInk : tint)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(running ? Color(hex: 0xFFC452) : tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
            .overlay { Rectangle().fill(palette.cardBackground.opacity(0.35)).frame(height: 1) }
            .overlay {
                if state == .running {
                    if reduceMotion {
                        trace(turns: 0)
                    } else {
                        TimelineView(.animation) { context in
                            let period: TimeInterval = 1.65
                            let time = context.date.timeIntervalSinceReferenceDate
                            trace(turns: time.truncatingRemainder(dividingBy: period) / period)
                        }
                    }
                }
            }
            .rotation3DEffect(.degrees(frame.degrees), axis: (x: 1, y: 0, z: 0), perspective: 0.16)
    }

    private func trace(turns: Double) -> some View {
        let green = Color(hex: 0x00DC73)
        let gradient = AngularGradient(
            stops: [
                .init(color: green.opacity(0), location: 0.30),
                .init(color: green.opacity(0.08), location: 0.42),
                .init(color: green.opacity(0.35), location: 0.62),
                .init(color: green, location: 0.91),
                .init(color: Color(hex: 0x00ED86), location: 1),
            ], center: .center, angle: .degrees(turns * 360 - 90))
        return RoundedRectangle(cornerRadius: 7)
            .strokeBorder(gradient, lineWidth: 2)
            .padding(-2)
    }
}
