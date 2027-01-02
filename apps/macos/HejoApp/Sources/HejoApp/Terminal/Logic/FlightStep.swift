import HejoCore

/// H4의 번호판 한 줄. ActivityMerge가 같은 id를 제자리에서 갱신한 시작 순서를 따른다.
struct FlightStep: Identifiable, Equatable {
    let id: String
    let number: Int
    let text: String
    let trailing: String
    let state: ActivityState

    /// 진행 줄은 실행 중인 단계 전부와 최근에 끝난 단계만 그린다. 접힌 단계는 번호만 세고 설명과 소요 시간은 만들지 않는다.
    static func visibleRows(message: Message, preferences: ChatPreferences) -> (rows: [FlightStep], earlier: Int) {
        let finished = message.activities.lazy.filter { $0.kind != .thinking && $0.state != .running }.count
        let earlier = max(0, finished - ActivityText.pastStepLimit)
        return (rows(message: message, preferences: preferences, skippingFinished: earlier), earlier)
    }

    static func rows(message: Message, preferences: ChatPreferences, skippingFinished: Int = 0) -> [FlightStep] {
        let mode = preferences.toolDisplay
        guard mode != .off else { return [] }
        var rows: [FlightStep] = []
        var skipped = 0
        for activity in message.activities where activity.kind != .thinking {
            if activity.state != .running, skipped < skippingFinished {
                skipped += 1
                continue
            }
            let failure = activity.state == .failed ? ActivityText.stateLabel(.failed) : nil
            let trailing = [failure, ActivityText.duration(of: activity)].compactMap { $0 }.joined(separator: " · ")
            rows.append(FlightStep(
                id: activity.id, number: rows.count + skipped + 1,
                text: ActivityText.line(for: activity, detail: mode == .detailed),
                trailing: trailing, state: activity.state))
        }
        return rows
    }
}
