// 답 글자를 흐르듯 나타내는 계산: 지금 몇 글자까지, 얼마나 선명하게 보일까. 시각을 받아 쓰는 순수 값이라 시험한다.
import Foundation

enum AnswerRevealPhase: Equatable, Sendable {
    case streaming, completed
    /// 실패·중단.
    case stopped
}

struct AnswerReveal: Equatable, Sendable {
    /// 새 글자가 선명해지는 시간(초).
    static let fade: Double = 0.52

    /// 밀린 글자를 이 시간에 따라잡는 속도가 목표다.
    private static let catchUp: Double = 0.42
    /// 목표 속도로 바뀌어 가는 시간.
    private static let easing: Double = 0.18
    /// 밀린 글자가 있을 때의 가장 느린 속도(초당 글자).
    private static let slowest: Double = 20
    /// 완료 뒤 남은 글자를 모두 나타내는 시간의 한도.
    private static let finish: Double = 0.6
    /// 계산 걸음. 장면 간격이 길거나 들쭉날쭉해도 같은 빠르기로 흐른다.
    private static let step: Double = 1.0 / 120
    /// 투명도 단계 수.
    private static let levels: Double = 16

    /// 마지막으로 계산한 시각.
    private(set) var time: TimeInterval
    private var total: Int
    /// 나타난 글자 수(소수까지).
    private var position: Double
    private var velocity: Double = 0
    /// 완료 뒤의 가장 느린 속도. 완료 시점에 남은 글자로 한 번 정한다.
    private var finishVelocity: Double?
    private var shown: Int
    /// 아직 옅은 끝 글자들이 나타난 시각(`shown` 바로 앞까지, 이른 것부터).
    private var births: [TimeInterval] = []

    init(shown: Int, now: TimeInterval) {
        self.shown = max(0, shown)
        total = self.shown
        position = Double(self.shown)
        time = now
    }

    /// 앞 장면에서 다 나타나지 못한 글자가 있었다.
    var isBehind: Bool { shown < total }

    mutating func advance(to now: TimeInterval, total newTotal: Int, phase: AnswerRevealPhase) {
        if phase == .stopped {
            self = AnswerReveal(shown: newTotal, now: now)
            return
        }
        if now < time {
            // 시계가 뒤로 갔다. 선명해지던 정도를 지키고 지금부터 이어 간다.
            let back = time - now
            for index in births.indices { births[index] -= back }
            time = now
        }
        var elapsed = now - time
        let rested = !isBehind
        let grew = newTotal > total
        total = max(0, newTotal)
        if shown > total {
            births.removeLast(min(shown - total, births.count))
            shown = total
        }
        position = min(position, Double(total))
        if rested {
            // 쉰 시간은 세지 않는다. 새 글은 지금 막 온 것이다.
            velocity *= exp(-elapsed / Self.easing)
            elapsed = min(elapsed, 1.0 / 60)
        }
        if phase == .streaming {
            finishVelocity = nil
        } else if isBehind, finishVelocity == nil || grew {
            finishVelocity = max(finishVelocity ?? 0, (Double(total) - position) / Self.finish)
        }
        if isBehind { flow(for: elapsed) }
        appear(until: Int(position), from: now - elapsed, to: now)
        time = now
        births.removeFirst(faded(at: now))
    }

    func frame(at now: TimeInterval) -> RevealFrame {
        let faded = faded(at: now)
        var alphas: [Double] = []
        alphas.reserveCapacity(births.count - faded)
        for birth in births[faded...] { alphas.append(Self.alpha(age: now - birth)) }
        return RevealFrame(shown: shown, solid: shown - alphas.count, alphas: alphas)
    }

    /// 보일 것도 선명해질 것도 없다.
    func isIdle(at now: TimeInterval, total: Int) -> Bool {
        shown >= total && faded(at: now) == births.count
    }

    private mutating func flow(for elapsed: Double) {
        let count = max(1, Int((elapsed / Self.step).rounded(.up)))
        let step = elapsed / Double(count)
        let ease = 1 - exp(-step / Self.easing)
        let end = Double(total)
        for _ in 0..<count {
            velocity += ((end - position) / Self.catchUp - velocity) * ease
            velocity = max(velocity, Self.slowest, finishVelocity ?? 0)
            position += velocity * step
            // 소수 오차로 마지막 글자가 한 장면 늦지 않게 한다.
            if end - position < 1e-6 {
                position = end
                return
            }
        }
    }

    /// 한 장면에 여러 글자가 나타나면 나타난 시각을 장면 사이에 고르게 나눈다.
    private mutating func appear(until next: Int, from start: TimeInterval, to end: TimeInterval) {
        let count = next - shown
        guard count > 0 else { return }
        for index in 1...count { births.append(start + (end - start) * Double(index) / Double(count)) }
        shown = next
    }

    /// 앞에서부터 다 선명해진 글자 수.
    private func faded(at now: TimeInterval) -> Int {
        births.firstIndex { now - $0 < Self.fade } ?? births.count
    }

    /// smoothstep을 단계로 묶는다. 이웃 글자의 값이 같아야 한 조각으로 합칠 수 있다.
    private static func alpha(age: Double) -> Double {
        let part = min(max(age / fade, 0), 1)
        return max(1, (part * part * (3 - 2 * part) * levels).rounded()) / levels
    }
}
