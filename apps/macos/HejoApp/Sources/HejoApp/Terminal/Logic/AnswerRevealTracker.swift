// 답마다 어디까지 나타났는지 기억하는 상자. 목록이 관찰하지 않으므로 장면마다 바뀌어도 목록을 다시 그리지 않는다.
// 게으른 목록이 행을 다시 만들어도 나타내기를 되풀이하지 않는다.
import Foundation

@MainActor final class AnswerRevealTracker {
    /// 덜 나타난 채 이보다 오래 그리지 못했으면(창 가림 등) 모두 보인다.
    private static let longestGap: TimeInterval = 1
    /// 이보다 짧은 사이에 다시 물으면 같은 장면이다. 화면 갱신 한 번에 여러 번 그려져도 배치를 다시 하지 않고, 120Hz 화면도 60Hz로 그린다.
    private static let shortestStep: TimeInterval = 0.012

    /// 한 번이라도 그린 답. 끝난 답도 남겨 두어 `begin`이 다시 와도 되돌리지 않는다.
    private var reveals: [String: AnswerReveal] = [:]
    private var revealing: Set<String> = []
    /// 아직 그리지 않은 글이 있는 답과 그 글이 처음 온 시각.
    private var waiting: [String: TimeInterval] = [:]
    /// 행이 목록보다 먼저 그려질 수 있다. 같은 원문을 뒤늦게 받은 것으로 세지 않는다.
    private var latest: [String: Int] = [:]

    /// 답 하나가 다 나타나 선명해졌다. 상자는 관찰되지 않으므로 목록이 이때 한 번 다시 그린다.
    var onFinished: (@MainActor () -> Void)?

    /// 0자에서 시작할 답(`BubbleEntrance.arrival`이 고른 말풍선). `now`는 `frame`과 같은 시계다.
    func begin(_ ids: Set<String>, now: TimeInterval) {
        for id in ids where reveals[id] == nil && waiting[id] == nil {
            waiting[id] = now
            revealing.insert(id)
        }
    }

    /// 나타내는 중인 답이 이 길이까지 왔다. 목록이 그릴 때마다 부른다.
    /// 행이 화면 밖이라 그리지 못한 동안 온 글을 방금 온 글과 구별하는 데 쓴다.
    func received(_ id: String, length: Int, now: TimeInterval) {
        guard latest[id] != length else { return }
        latest[id] = length
        if waiting[id] == nil { waiting[id] = now }
    }

    /// 효과를 쓸 답인가. 진행 중인 답은 다 따라잡아 쉬는 동안에도 참이다(글이 더 올 수 있다).
    func isRevealing(_ id: String) -> Bool { revealing.contains(id) }

    /// 한 장면. 효과가 끝났거나 쓰지 않는 답은 `.all`이다. 같은 `now`로 여러 번 불러도 결과가 같다.
    func frame(_ id: String, total: Int, phase: AnswerRevealPhase, reduceMotion: Bool, now: TimeInterval, sourceLength: Int? = nil) -> RevealFrame {
        if let sourceLength { latest[id] = sourceLength }
        // 이미 완료된 채 처음 보는 답(옛 답)과 효과가 끝난 답은 글이 바뀌어도 바로 보인다.
        guard phase != .stopped, !reduceMotion, phase == .streaming || isRevealing(id) else {
            return finish(id, total: total, now: now)
        }
        var reveal = reveals[id] ?? AnswerReveal(shown: isRevealing(id) ? 0 : total, now: now)
        // 화면 밖이라 이제야 그리는 글은 그 글이 온 때부터 센다.
        let arrived = waiting.removeValue(forKey: id) ?? now
        if now - (reveal.isBehind ? reveal.time : arrived) > Self.longestGap {
            reveal = AnswerReveal(shown: total, now: now)
        } else if !(0..<Self.shortestStep).contains(now - reveal.time) {
            reveal.advance(to: now, total: total, phase: phase)
        }
        if phase == .completed, reveal.isIdle(at: reveal.time, total: total) { return finish(id, total: total, now: now) }
        reveals[id] = reveal
        revealing.insert(id)
        return reveal.frame(at: reveal.time)
    }

    private func finish(_ id: String, total: Int, now: TimeInterval) -> RevealFrame {
        reveals[id] = AnswerReveal(shown: total, now: now)
        revealing.remove(id)
        waiting[id] = nil
        latest[id] = nil
        return .all
    }
}
