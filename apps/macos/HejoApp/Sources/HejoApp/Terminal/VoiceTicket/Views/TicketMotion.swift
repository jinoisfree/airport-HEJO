import SwiftUI

/// 탑승권의 사진과 말이 움직이는 규칙. 시각만 받아 셈한다.
enum TicketMotion {
    /// 초당 최대 30번 그린다.
    static let step: TimeInterval = 1.0 / 30
    static let riseLength: TimeInterval = 0.28
    static let swapLength: TimeInterval = 0.35

    struct Pose: Equatable {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var degrees: Double = 0
    }

    /// 상태마다 사진이 따라가는 길. `loop`이면 `length`마다 되풀이하고, 아니면 상태가 바뀐 때부터 `delay` 뒤에 한 번 지나간다.
    private struct Path {
        let delay: TimeInterval
        let length: TimeInterval
        let loop: Bool
        let ease: UnitCurve
        let keys: [(at: Double, pose: Pose)]
    }

    private static func path(_ phase: TicketPhase) -> Path? {
        switch phase {
        case .working:
            Path(delay: 0, length: 1.5, loop: true, ease: .easeInOut, keys: [
                (0, Pose()), (0.25, Pose(y: -2, degrees: -4)), (0.55, Pose(degrees: 3)), (0.78, Pose(y: -2, degrees: 3)), (1, Pose()),
            ])
        case .asking:
            Path(delay: 0, length: 1, loop: true, ease: .easeInOut, keys: [(0, Pose()), (0.2, Pose(y: -4)), (0.55, Pose()), (1, Pose())])
        case .arrived:
            Path(delay: 0.7, length: 0.55, loop: false, ease: .easeOut, keys: [
                (0, Pose()), (0.3, Pose(y: -5, degrees: -5)), (0.6, Pose(degrees: 3)), (1, Pose()),
            ])
        case .failed:
            Path(delay: 0.5, length: 0.6, loop: false, ease: .easeOut, keys: [
                (0, Pose()), (0.3, Pose(x: -3)), (0.6, Pose(x: 2)), (1, Pose(y: 1, degrees: -6)),
            ])
        case .stopped: nil
        }
    }

    /// 쉬지 않고 되풀이하는 상태인가.
    static func loops(_ phase: TicketPhase) -> Bool { path(phase)?.loop ?? false }

    /// `time`은 되풀이하는 상태면 아무 기준의 시각, 아니면 상태가 바뀐 뒤의 초다. `nil`이면 멈춘 모습이다.
    static func pose(_ phase: TicketPhase, at time: TimeInterval?) -> Pose {
        guard let path = path(phase) else { return Pose() }
        guard let time else { return path.loop ? Pose() : path.keys.last?.pose ?? Pose() }
        let progress = path.loop
            ? time.truncatingRemainder(dividingBy: path.length) / path.length
            : min(max((time - path.delay) / path.length, 0), 1)
        guard let end = path.keys.firstIndex(where: { $0.at >= progress }), end > 0 else { return Pose() }
        let (from, to) = (path.keys[end - 1], path.keys[end])
        let part = path.ease.value(at: (progress - from.at) / (to.at - from.at))
        return Pose(
            x: from.pose.x + (to.pose.x - from.pose.x) * part,
            y: from.pose.y + (to.pose.y - from.pose.y) * part,
            degrees: from.pose.degrees + (to.pose.degrees - from.pose.degrees) * part)
    }

    /// 사진의 `✓`·`!`가 튀어나오는 크기.
    static func markScale(at elapsed: TimeInterval?) -> CGFloat {
        let pop = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.2, y: 1.5), endControlPoint: UnitPoint(x: 0.4, y: 1))
        return share(elapsed, of: 0.4, pop)
    }

    /// 새 말이 올라온 정도(0~1).
    static func rise(at elapsed: TimeInterval?) -> CGFloat { share(elapsed, of: riseLength, .easeOut) }

    /// 앞자리에 새로 나온 사진이 자리 잡은 정도(0~1).
    static func swap(at elapsed: TimeInterval?) -> CGFloat { share(elapsed, of: swapLength, .easeOut) }

    private static func share(_ elapsed: TimeInterval?, of length: TimeInterval, _ curve: UnitCurve) -> CGFloat {
        guard let elapsed, elapsed < length else { return 1 }
        return elapsed <= 0 ? 0 : curve.value(at: elapsed / length)
    }
}
