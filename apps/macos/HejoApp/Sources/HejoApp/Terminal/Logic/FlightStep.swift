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
                id: activity.id, number: rows.count + skipped + 1, text: text(for: activity, detail: mode == .detailed),
                trailing: trailing, state: activity.state))
        }
        return rows
    }

    private static func text(for activity: Activity, detail: Bool) -> String {
        let action: String
        var summary = detail ? activity.context : nil
        if ActivityText.isSkillRead(activity) {
            action = activity.name == "skill_view" ? "스킬 읽기" : "스킬 관리"
            let (skill, path) = ActivityText.skillContext(activity.context)
            summary = detail ? [skill, path].compactMap { $0 }.joined(separator: " · ") : skill
        } else if let browser = ActivityText.browserStep(activity) {
            action = browser.action
            summary = detail ? browser.summary : nil
        } else {
            action = switch activity.name {
            case "skills_list": "스킬 목록 확인"
            case "web_search": "웹 검색"
            case "web_extract": "웹페이지 읽기"
            case "read_file": "파일 읽기"
            case "write_file": "파일 쓰기"
            case "patch": "파일 수정"
            case "search_files": "파일 검색"
            case "terminal": "명령 실행"
            case "execute_code": "코드 실행"
            case "delegate_task": "작업 위임"
            default: activity.kind == .skill ? "스킬 확인" : "도구 사용"
            }
        }
        let title = activity.state == .running ? action + " 중" : action
        guard let summary, !summary.isEmpty else { return title }
        return title + " · " + summary
    }
}
