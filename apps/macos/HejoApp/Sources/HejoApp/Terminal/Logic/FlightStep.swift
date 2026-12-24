import HejoCore

/// H4의 번호판 한 줄. ActivityMerge가 같은 id를 제자리에서 갱신한 시작 순서를 따른다.
struct FlightStep: Identifiable, Equatable {
    let id: String
    let number: Int
    let text: String
    let trailing: String
    let state: ActivityState

    static func rows(message: Message, preferences: ChatPreferences) -> [FlightStep] {
        let mode = preferences.toolDisplay
        guard mode != .off else { return [] }
        var rows: [FlightStep] = []
        for activity in message.activities where activity.kind != .thinking {
            let failure = activity.state == .failed ? ActivityText.stateLabel(.failed) : nil
            let trailing = [failure, ActivityText.duration(of: activity)].compactMap { $0 }.joined(separator: " · ")
            rows.append(FlightStep(
                id: activity.id, number: rows.count + 1, text: text(for: activity, detail: mode == .detailed),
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
