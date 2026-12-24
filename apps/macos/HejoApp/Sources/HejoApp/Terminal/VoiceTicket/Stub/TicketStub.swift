import SwiftUI

/// 탑승권의 오른쪽 조각(`width`×40). 누르기와 접근성, 바깥 모서리와 테두리는 카드가 맡는다.
struct TicketStub: View {
    let phase: TicketPhase
    let flightCode: String
    let width: CGFloat
    /// 상태가 바뀐 시각. `nil`이면 움직임 없이 끝난 모습이다.
    let flippedAt: Date?
    let visible: Bool
    let reduceMotion: Bool

    static let height: CGFloat = 40

    /// 여러 명이 한 줄에 설 때의 좁은 조각(폭 40)인가.
    static func isCompact(_ width: CGFloat) -> Bool { width < 50 }

    var body: some View {
        let moves = visible && !reduceMotion
        Group {
            switch phase {
            case .working, .asking, .stopped:
                StubFront(phase: phase, flightCode: flightCode, width: width, barsMove: moves && phase == .working)
            case .arrived, .failed:
                let duration = StubMotion.duration(phase)
                if moves, let flippedAt {
                    TimelineView(StubFlipSchedule(end: flippedAt.addingTimeInterval(duration))) { timeline in
                        flip(elapsed: timeline.date.timeIntervalSince(flippedAt))
                    }
                } else {
                    flip(elapsed: duration)
                }
            }
        }
        .frame(width: width, height: Self.height)
        .accessibilityHidden(true)
    }

    private func flip(elapsed: TimeInterval) -> some View {
        StubFlip(phase: phase, flightCode: flightCode, width: width, elapsed: elapsed)
    }
}

/// 위아래로 뒤집히는 조각의 한 순간. 결과 도착과 실패가 함께 쓰고 뒷면만 다르다.
struct StubFlip: View {
    let phase: TicketPhase
    let flightCode: String
    let width: CGFloat
    /// 상태가 바뀐 뒤의 초.
    let elapsed: TimeInterval

    var body: some View {
        let degrees = StubMotion.degrees(at: elapsed)
        let size = CGSize(width: width, height: TicketStub.height)
        if degrees < 90 {
            StubFront(phase: phase, flightCode: flightCode, width: width)
                .projectionEffect(StubMotion.turn(degrees, size: size))
        } else {
            StubBack(phase: phase, width: width)
                .overlay(.black.opacity(1 - StubMotion.brightness(phase, at: elapsed)))
                .projectionEffect(StubMotion.turn(degrees - 180, size: size))
        }
    }
}
