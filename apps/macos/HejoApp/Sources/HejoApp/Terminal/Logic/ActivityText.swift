// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 직원 답의 도구·스킬 사용 표시 글(H4·H5). 순수 함수라 시험한다.
enum ActivityText {
    /// 활동 이름은 고정 문구를 고르는 데만 쓴다. 과거 활동에 들어 있는 라벨·설명도 표시하지 않는다.
    static func action(for activity: Activity) -> String {
        switch activity.kind {
        case .thinking:
            return "생각"
        case .skill:
            return switch activity.name {
            case "skill_view": "스킬 읽기"
            case "skill_manage": "스킬 관리"
            case "skills_list": "스킬 목록 확인"
            default: "스킬 확인"
            }
        case .tool:
            return switch activity.name {
            case "web_search": "웹 검색"
            case "web_extract": "웹페이지 읽기"
            case "read_file": "파일 읽기"
            case "write_file": "파일 쓰기"
            case "patch": "파일 수정"
            case "search_files": "파일 검색"
            case "terminal": "명령 실행"
            case "execute_code": "코드 실행"
            case "delegate_task": "작업 위임"
            case "browser_vault": "저장된 로그인·카드 입력"
            case "browser_cdp": "브라우저 조작"
            case "computer_use": "컴퓨터 조작"
            case "hejo_secure_input": "보안 입력"
            case "hejo_vault_request": "금고 접근 요청"
            case "hejo_vault_wait": "금고 확인 대기"
            default: summary(for: activity) == nil ? "도구 사용" : "브라우저 조작"
            }
        }
    }

    /// 브라우저 조작의 자세한 동작은 확인된 도구 이름으로 구분한다.
    static func summary(for activity: Activity) -> String? {
        guard activity.kind == .tool else { return nil }
        return switch activity.name {
        case "browser_click": "화면 요소 누르기"
        case "browser_exec": "브라우저 명령 실행"
        case "browser_navigate": "페이지 열기"
        case "browser_snapshot": "페이지 상태 확인"
        case "browser_type": "화면에 글 입력"
        default: nil
        }
    }

    /// 실행 중인 활동에만 `중`을 붙인다.
    static func line(for activity: Activity, detail: Bool = true) -> String {
        let title = action(for: activity)
        let action = activity.state == .running ? title + " 중" : title
        guard detail, let summary = summary(for: activity) else { return action }
        return action + " · " + summary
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
