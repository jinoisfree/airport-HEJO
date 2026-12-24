// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 직원 답의 도구·스킬 사용 표시 글(H4·H5). 순수 함수라 시험한다.
enum ActivityText {
    /// 스킬 이름을 그대로 보일 최대 글자 수. 넘으면 39자와 `…`.
    static let skillNameLimit = 40

    /// 활동 하나의 한 줄 글.
    /// - 생각: `생각 중`(라벨이 있으면 라벨).
    /// - 도구: `도구 사용 중 · <label 또는 name>`, `detail`이면 뒤에 ` · <요약(context)>`.
    /// - `browser_*` 도구: `브라우저 조작 중`, `detail`이고 읽을 설명이 있으면 뒤에 ` · <설명>`(`browserStep`).
    /// - `skill_view`·`skill_manage`: `스킬 읽는 중 · <스킬 이름>`, `detail`이면 뒤에 ` · <파일 경로>`.
    ///   스킬 이름은 `context`의 ` → ` 앞부분에서만 얻는다(`label`은 도구 이름과 같아 스킬을 구별하지 못한다). 없으면 `스킬 읽는 중`.
    /// - 그 밖의 `skill*` 도구: `스킬 확인 중 · <name>`.
    static func line(for activity: Activity, detail: Bool = true) -> String {
        switch activity.kind {
        case .thinking:
            return activity.label.isEmpty ? "생각 중" : activity.label
        case .tool, .skill:
            if isSkillRead(activity) {
                let (skill, path) = skillContext(activity.context)
                guard let skill else { return "스킬 읽는 중" }
                var parts = ["스킬 읽는 중", skill]
                if detail, let path { parts.append(path) }
                return parts.joined(separator: " · ")
            }
            if activity.kind == .skill || activity.name.hasPrefix("skill") {
                return "스킬 확인 중 · " + activity.name
            }
            if let browser = browserStep(activity) {
                return [browser.action + " 중", detail ? browser.summary : nil].compactMap { $0 }.joined(separator: " · ")
            }
            var parts = ["도구 사용 중", activity.label.isEmpty ? activity.name : activity.label]
            if detail, let context = activity.context, !context.isEmpty { parts.append(context) }
            return parts.joined(separator: " · ")
        }
    }

    /// 브라우저 도구(`browser_*`)의 동작 이름과 보일 설명. 다른 도구면 `nil`. 작업 줄과 번호판이 함께 쓴다.
    static func browserStep(_ activity: Activity) -> (action: String, summary: String?)? {
        guard activity.kind == .tool, activity.name.hasPrefix("browser_") else { return nil }
        switch activity.name {
        case "browser_vault": return ("저장된 로그인·카드 입력", nil)
        case "browser_type": return ("브라우저 조작", nil)   // context가 설명이 아니라 화면에 입력한 글이다.
        default: return ("브라우저 조작", browserSummary(activity.context))
        }
    }

    /// 브라우저 도구의 `context`에서 사람이 읽을 설명만 고른다. Hermes는 코드의 첫 줄이 주석이면 그 글을,
    /// 아니면 코드 원문이나 주소를 한 줄로 보낸다. 코드·주소로 보이면 `nil`.
    private static func browserSummary(_ context: String?) -> String? {
        let text = normalized(context ?? "").replacingOccurrences(of: #"^(#+|//)( |$)"#, with: "", options: .regularExpression)
        let isRaw = rawBrowserPatterns.contains { text.range(of: $0, options: .regularExpression) != nil }
        return text.isEmpty || isRaw ? nil : text
    }

    /// 주소나 코드로 보는 모양. 한국어 설명 속 괄호·따옴표(`'다음' 버튼 누르기 (왕복)`)는 걸리지 않게 영문에 붙은 것만 본다.
    private static let rawBrowserPatterns = [
        #"://|^/|^[a-z][a-z0-9+.-]*:\S"#,                       // 스킴·경로·`localhost:8080`
        #"\.[A-Za-z]{2,}[/?]|\.\d+(:\d|/[A-Za-z0-9])"#,         // example.com/path, 127.0.0.1:80
        #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#,                  // example.com
        #"[;{}=`]|[a-z_$][(\[]|[A-Za-z]_[A-Za-z]"#,             // 문장 끝·대입·호출·첨자·snake_case
        #"^["'][^"']*["']$|(^|\s)[#.@][A-Za-z]|[A-Za-z]#[A-Za-z]"#,   // 따옴표로 감싼 값, 선택자(#id, .class, @e5)
    ]

    /// 스킬을 읽는 도구(`skill_view`·`skill_manage`)인가.
    static func isSkillRead(_ activity: Activity) -> Bool {
        activity.name == "skill_view" || activity.name == "skill_manage"
    }

    /// 스킬 활동의 `context`(`<스킬 이름>` 또는 `<스킬 이름> → <파일 경로>`)를 나눈다. 공백을 정리하고 이름은 40자로 줄인다.
    static func skillContext(_ context: String?) -> (skill: String?, path: String?) {
        guard let context else { return (nil, nil) }
        let pieces = context.components(separatedBy: " → ")
        let skill = normalized(pieces[0])
        let path = pieces.count > 1 ? normalized(pieces.dropFirst().joined(separator: " → ")) : ""
        let shown = skill.count > skillNameLimit ? String(skill.prefix(skillNameLimit - 1)) + "…" : skill
        return (shown.isEmpty ? nil : shown, path.isEmpty ? nil : path)
    }

    /// 앞뒤 공백을 지우고 안쪽 연속 공백을 한 칸으로 줄인다.
    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// 작업 줄 글. 진행 중인 활동이 있으면 가장 최근 것, 없으면 답이 써지고 있는지에 따라 안내.
    static func workLine(activities: [Activity], hasText: Bool, detail: Bool = true) -> String {
        if let running = activities.last(where: { $0.state == .running }) { return line(for: running, detail: detail) }
        return idleText(hasText: hasText)
    }

    /// 진행 중 활동이 없을 때(또는 표시를 끈 때)의 안내.
    static func idleText(hasText: Bool) -> String {
        hasText ? "답변을 작성하고 있습니다" : "답변을 준비하고 있습니다"
    }

    /// 작업 줄의 지나간 단계 목록에 보일 최대 줄 수.
    static let pastStepLimit = 3

    /// 작업 줄의 지나간 단계: 끝난 도구·스킬 단계를 시작 순서대로 최근 3개까지.
    /// 생각은 넣지 않는다. 끝난 단계가 4개 이상이면 앞의 나머지는 `이전 N단계` 한 줄로 접는다.
    static func pastSteps(activities: [Activity], detail: Bool) -> WorkSteps {
        let finished = activities.filter { $0.kind != .thinking && $0.state != .running }
        let shown = finished.suffix(pastStepLimit)
        return WorkSteps(
            earlierCount: finished.count - shown.count,
            steps: shown.map { activity in
                WorkSteps.Step(
                    id: activity.id, text: line(for: activity, detail: detail), failed: activity.state == .failed,
                    trailing: [activity.state == .failed ? stateLabel(.failed) : nil, duration(of: activity)].compactMap { $0 }
                        .joined(separator: " · "))
            })
    }

    /// 끝난 답 아래 접힌 줄: `도구 2개 · 스킬 1개 사용`. 생각은 세지 않는다. 쓴 것이 없으면 `nil`.
    static func usageSummary(_ activities: [Activity]) -> String? {
        let tools = activities.filter { $0.kind == .tool }.count
        let skills = activities.filter { $0.kind == .skill }.count
        var parts: [String] = []
        if tools > 0 { parts.append("도구 \(tools)개") }
        if skills > 0 { parts.append("스킬 \(skills)개") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ") + " 사용"
    }

    static func stateLabel(_ state: ActivityState) -> String {
        switch state {
        case .running: return "진행"
        case .done: return "완료"
        case .failed: return "실패"
        }
    }

    /// 걸린 시간. 아직 끝나지 않았거나 시각을 읽지 못하면 `nil`.
    static func duration(of activity: Activity) -> String? {
        guard let endedAt = activity.endedAt,
              let start = Timestamp.date(from: activity.startedAt), let end = Timestamp.date(from: endedAt) else { return nil }
        let seconds = Int(end.timeIntervalSince(start).rounded())
        if seconds <= 0 { return "1초 미만" }
        if seconds < 60 { return "\(seconds)초" }
        let minutes = seconds / 60, rest = seconds % 60
        return rest == 0 ? "\(minutes)분" : "\(minutes)분 \(rest)초"
    }

    /// 작업 줄의 경과 초(답이 만들어진 때부터). 시각을 읽지 못하면 `nil`.
    static func elapsedSeconds(since iso: String, now: Date) -> Int? {
        guard let start = Timestamp.date(from: iso) else { return nil }
        return max(0, Int(now.timeIntervalSince(start)))
    }

    /// 경과 초 표시(`12초`, `1분 5초`).
    static func elapsedText(seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)초" }
        let rest = seconds % 60
        return rest == 0 ? "\(seconds / 60)분" : "\(seconds / 60)분 \(rest)초"
    }

    static let stopRequestedText = "중지를 요청했어요"
}

/// 작업 줄 위에 쌓이는 지나간 단계 묶음.
struct WorkSteps: Equatable {
    struct Step: Equatable, Identifiable {
        let id: String
        /// 단계 글(`ActivityText.line`).
        let text: String
        /// 실패한 단계인가(표시·색이 다르다).
        let failed: Bool
        /// 글 뒤에 붙는 상태·걸린 시간(`2초`, `실패 · 2초`). 없으면 빈 글.
        let trailing: String
    }

    /// 목록에 보이지 않는 더 오래된 끝난 단계 수.
    var earlierCount: Int
    /// 보일 단계(시작 순서).
    var steps: [Step]

    static let empty = WorkSteps(earlierCount: 0, steps: [])

    /// 맨 위 `이전 N단계` 줄. 접힌 단계가 없으면 `nil`.
    var earlierText: String? { earlierCount > 0 ? "이전 \(earlierCount)단계" : nil }
}

/// 작업 줄 한 줄의 가로 배치. 경과 시간(또는 걸린 시간)은 글 바로 오른쪽 `gap`에 붙고,
/// 글이 줄 폭을 넘으면 글만 줄여(말줄임) 경과 시간은 잘리지 않는다.
enum WorkLineMetrics {
    /// 글과 경과 시간 사이 간격.
    static let gap: CGFloat = 6

    /// 지나간 단계 줄의 글이 시작하는 자리(상태 표시 칸 14 + 간격 6).
    static let stepIndent: CGFloat = 20

    /// 현재 줄 글의 왼쪽 들여쓰기. 위에 지나간 단계나 '이전 N단계' 줄이 있으면 그 글과 같은 자리(`stepIndent`), 없으면 0.
    static func currentIndent(hasRowsAbove: Bool) -> CGFloat {
        hasRowsAbove ? stepIndent : 0
    }

    struct Frames: Equatable {
        /// 글에 줄 폭.
        var textWidth: CGFloat
        /// 경과 시간이 시작하는 x(줄 왼쪽 기준).
        var trailingX: CGFloat
        /// 둘을 합친 실제 내용 폭.
        var contentWidth: CGFloat
    }

    /// `text`·`trailing`은 한 줄로 펼친 자연 폭, `available`은 줄 폭(`nil`이면 제한 없음). `trailing`이 0이면 간격도 두지 않는다.
    static func frames(text: CGFloat, trailing: CGFloat, available: CGFloat?) -> Frames {
        let spacing = trailing > 0 ? gap : 0
        let room = available.map { max(0, $0 - trailing - spacing) } ?? text
        let textWidth = min(text, room)
        let trailingX = textWidth + spacing
        return Frames(textWidth: textWidth, trailingX: trailingX, contentWidth: trailingX + trailing)
    }
}
