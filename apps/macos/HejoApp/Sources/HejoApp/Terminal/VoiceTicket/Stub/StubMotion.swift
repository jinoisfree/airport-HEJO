import SwiftUI

/// 탑승권 오른쪽 조각이 움직이는 규칙. 시각만 받아 셈한다.
enum StubMotion {
    /// 초당 최대 30번 그린다.
    static let step: TimeInterval = 1.0 / 30

    // MARK: 뒤집힘

    static let flipDelay: TimeInterval = 0.2
    static let flipDuration: TimeInterval = 0.75
    static let lampDuration: TimeInterval = 1.1
    static let dimmed = 0.45
    static let perspective: CGFloat = 260

    /// 끝에서 180도를 살짝 넘었다 돌아온다.
    private static let flipCurve = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.4, y: 0), endControlPoint: UnitPoint(x: 0.2, y: 1.3))

    /// 상태가 바뀐 뒤 움직임이 모두 끝나는 초. 뒤집히지 않는 상태는 0이다.
    static func duration(_ phase: TicketPhase) -> TimeInterval {
        switch phase {
        case .arrived: flipDelay + flipDuration
        case .failed: flipDelay + flipDuration + lampDuration
        case .working, .asking, .stopped: 0
        }
    }

    /// 조각이 가로축으로 돌아간 각도. 90도부터 뒷면이 보인다.
    static func degrees(at elapsed: TimeInterval) -> Double {
        let progress = (elapsed - flipDelay) / flipDuration
        if progress <= 0 { return 0 }
        if progress >= 1 { return 180 }
        return 180 * flipCurve.value(at: progress)
    }

    /// 실패 뒷면의 밝기. 뒤집힌 뒤 다섯 토막 가운데 둘째와 넷째에서 어두워지고, 켜진 채 끝난다.
    static func brightness(_ phase: TicketPhase, at elapsed: TimeInterval) -> Double {
        guard phase == .failed else { return 1 }
        let progress = (elapsed - flipDelay - flipDuration) / lampDuration
        return (0.2..<0.4).contains(progress) || (0.6..<0.8).contains(progress) ? dimmed : 1
    }

    /// 조각 가운데의 가로축으로 돌린 원근 그림. `rotation3DEffect`의 원근은 크기에 따라 달라져 거리를 직접 정한다.
    static func turn(_ degrees: Double, size: CGSize) -> ProjectionTransform {
        var eye = CATransform3DIdentity
        eye.m34 = -1 / perspective
        let turned = CATransform3DRotate(eye, degrees * .pi / 180, 1, 0, 0)
        let centered = CATransform3DConcat(CATransform3DMakeTranslation(-size.width / 2, -size.height / 2, 0), turned)
        return ProjectionTransform(
            CATransform3DConcat(centered, CATransform3DMakeTranslation(size.width / 2, size.height / 2, 0)))
    }

    // MARK: 바코드

    static let barHeight: CGFloat = 15

    /// 막대마다 다른 빠르기를 섞는다(`index`는 0부터).
    static func barPeriod(_ index: Int) -> TimeInterval {
        let n = index + 1
        if n % 5 == 0 { return 1.5 }
        if n % 4 == 1 { return 0.6 }
        return n % 3 == 0 ? 0.75 : 1
    }

    static func barWidth(_ index: Int) -> CGFloat { (index + 1) % 3 == 0 ? 3 : 2 }

    /// 막대 높이의 비율(0.28~1). `time`이 `nil`이면 멈춘 바코드다.
    static func barScale(_ index: Int, at time: TimeInterval?) -> CGFloat {
        guard let time else { return 1 }
        return 0.64 + 0.36 * cos(time / barPeriod(index) * 2 * .pi)
    }
}

/// 움직임이 끝날 때까지만 그림의 시각을 낸다. 이미 끝났으면 한 번만 그린다.
struct StubFlipSchedule: TimelineSchedule, Equatable {
    let end: Date

    /// `TimelineView`는 여럿 가운데 맨 끝 시각을 그리지 않는다. 그래서 끝난 모습 뒤에 하나를 더 낸다.
    func entries(from startDate: Date, mode: Mode) -> some Sequence<Date> {
        let last = end.addingTimeInterval(StubMotion.step)
        return sequence(first: startDate) { $0 < last ? $0.addingTimeInterval(StubMotion.step) : nil }
    }
}
