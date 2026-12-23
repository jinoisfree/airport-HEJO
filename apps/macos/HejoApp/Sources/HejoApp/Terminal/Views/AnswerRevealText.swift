import SwiftUI

/// 답 하나를 흐르듯 나타내는 데 필요한 것. 목록이 만들어 말풍선 본문에 넘긴다.
@MainActor struct AnswerRevealContext {
    let id: String
    let phase: AnswerRevealPhase
    let tracker: AnswerRevealTracker
    /// 글이 다 나타나고 다 선명해졌을 때 한 번 부른다.
    var onFinished: (@MainActor () -> Void)?
}

/// 장면마다 무엇을 그렸는지 적는 상자(시험용, 기본은 없음). 화면 동작에는 영향이 없다.
@MainActor final class AnswerRevealProbe {
    struct Record {
        let id: String
        let shown: Int
        let total: Int
        let solid: Int
        /// 장면 계산에 든 시간(초, 파싱 제외).
        let cost: Double
        let time: ContinuousClock.Instant
    }

    private(set) var records: [Record] = []

    func record(id: String, shown: Int, total: Int, solid: Int, cost: Double) {
        records.append(Record(id: id, shown: shown, total: total, solid: solid, cost: cost, time: .now))
    }
}

private struct AnswerRevealProbeKey: EnvironmentKey {
    static let defaultValue: AnswerRevealProbe? = nil
}

extension EnvironmentValues {
    var answerRevealProbe: AnswerRevealProbe? {
        get { self[AnswerRevealProbeKey.self] }
        set { self[AnswerRevealProbeKey.self] = newValue }
    }
}
