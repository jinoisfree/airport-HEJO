import HejoCore

/// 탑승권에서 직원이 하는 말. 검색어나 파일 이름 같은 내용은 싣지 않는다.
enum TicketSpeech {
    static let idle = "일하고 있어요"

    /// 도구 이름마다 하는 말. 새 도구는 한 줄을 더한다.
    private static let lines: [String: String] = [
        "web_search": "웹에서 찾고 있어요",
        "web_extract": "웹페이지 읽고 있어요",
        "read_file": "파일 살펴보고 있어요",
        "search_files": "파일 찾고 있어요",
        "write_file": "파일 쓰고 있어요",
        "patch": "파일 고치고 있어요",
        "terminal": "명령 실행하고 있어요",
        "execute_code": "코드 돌려 보고 있어요",
        "delegate_task": "일을 나눠 맡기고 있어요",
        "skill_view": "스킬 읽고 있어요",
    ]

    /// `showsTools`는 설정의 도구·스킬 표시가 켜져 있는가(요약과 자세히는 같다).
    static func line(phase: TicketPhase, activity: Activity?, showsTools: Bool) -> String {
        switch phase {
        case .asking(let question): return question ? "여쭤볼 게 있어요" : "이거 해도 될까요?"
        case .arrived: return "다 했어요, 결과 보세요"
        case .failed: return "앗, 여기서 막혔어요"
        case .stopped: return "여기서 멈췄어요"
        case .working:
            guard showsTools, let activity, activity.kind != .thinking else { return idle }
            if let line = lines[activity.name] { return line }
            // `skills_list`·`skill_manage`는 도구로 올 수 있다.
            return activity.kind == .skill || activity.name.hasPrefix("skill") ? "스킬 확인하고 있어요" : "도구 쓰고 있어요"
        }
    }
}
