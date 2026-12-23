// 둘러보기 화면과 설치 안내판이 무엇을 보일지 정하는 규칙. 화면은 이 값을 그리기만 한다(시험이 창 없이 확인한다).
import Foundation

/// 목록 자리에 보일 것.
enum SkillBrowseContent: Equatable {
    case loading
    case failed(String)
    case searching
    /// 다른 출처인데 검색어가 비었다.
    case needsQuery
    /// 맞는 스킬이 없다. 공식 장터면 `모든 출처에서 찾기`를 권한다.
    case empty(query: String, offersAllSources: Bool)
    case list
}

/// 목록 줄 오른쪽에 보일 것.
enum SkillRowTrailing: Equatable {
    enum Tone: Equatable { case ok, dim, bad, warn }
    case install
    case status(String, tone: Tone, busy: Bool)
}

enum SkillBrowseRules {
    static let navWidth: CGFloat = 192
    static let officialSource = "official"
    static let allSources = "all"

    static func content(_ state: SkillBrowseState) -> SkillBrowseContent {
        switch state.phase {
        case .idle, .loading: return .loading
        case let .failed(reason): return .failed(reason)
        case .ready: break
        }
        if !items(state).isEmpty { return .list }
        if state.searching { return .searching }
        let query = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if state.source != officialSource, query.isEmpty { return .needsQuery }
        return .empty(query: query, offersAllSources: state.source == officialSource)
    }

    /// 빈 묶음은 제목도 그리지 않는다.
    static func groups(_ state: SkillBrowseState) -> [SkillGroup] { state.groups.filter { !$0.items.isEmpty } }

    static func items(_ state: SkillBrowseState) -> [SkillItem] { state.groups.flatMap(\.items) }

    static func trailing(_ mark: SkillInstallMark) -> SkillRowTrailing {
        switch mark {
        case .none: .install
        case .installing: .status("설치 중", tone: .dim, busy: true)
        case .checking: .status("확인 중", tone: .dim, busy: true)
        case .installed: .status("설치됨", tone: .ok, busy: false)
        case .disabled: .status("꺼짐", tone: .dim, busy: false)
        case .blocked: .status("차단됨", tone: .bad, busy: false)
        case .conflict: .status("같은 이름 있음", tone: .warn, busy: false)
        }
    }

    /// 한글 이름이 따로 있을 때만 원래 영어 이름을 옆에 보인다.
    static func showsName(_ item: SkillItem) -> Bool { !item.name.isEmpty && item.title != item.name }

    /// VoiceOver가 읽는 줄 이름: 이름, 원래 이름, 출처, 설치 상태.
    static func rowLabel(_ item: SkillItem) -> String {
        var parts = [item.title]
        if showsName(item) { parts.append(item.name) }
        if let source = item.sourceLabel, !source.isEmpty { parts.append(source) }
        switch trailing(item.mark) {
        case .install: parts.append("설치 안 됨")
        case let .status(text, _, _): parts.append(text)
        }
        return parts.joined(separator: ", ")
    }

    static func installLabel(_ item: SkillItem) -> String { "\(item.title) 설치" }

    static func sourceLabel(_ state: SkillBrowseState) -> String {
        if let option = state.sources.first(where: { $0.id == state.source }) { return option.label }
        switch state.source {
        case officialSource: return "공식 장터"
        case allSources: return "모든 출처"
        default: return state.source
        }
    }

    /// `모든 출처에서 찾기`를 누를 수 없는 이유. 누를 수 있으면 `nil`.
    static func allSourcesBlockedReason(_ state: SkillBrowseState) -> String? {
        state.sources.first { $0.id == allSources }?.blockedReason
    }

    static func sourceOptionLabel(_ option: SkillSourceOption) -> String {
        guard let reason = option.blockedReason else { return option.label }
        return "\(option.label), 지금은 고를 수 없어요. \(reason)"
    }

    /// 화살표 키로 옮길 다음 줄. 고른 줄이 없으면 첫 줄(위로 가면 마지막 줄)이다.
    static func neighbor(of selectedID: String?, step: Int, in state: SkillBrowseState) -> String? {
        let all = items(state)
        guard !all.isEmpty else { return nil }
        guard let selectedID, let index = all.firstIndex(where: { $0.id == selectedID }) else {
            return (step < 0 ? all.last : all.first)?.id
        }
        return all[min(max(index + step, 0), all.count - 1)].id
    }

    /// Return 키로 설치할 줄. 고른 줄에 설치 버튼이 있을 때만이다.
    static func installTarget(_ state: SkillBrowseState) -> String? {
        guard let id = state.selectedID, let item = items(state).first(where: { $0.id == id }), item.mark == .none else { return nil }
        return id
    }

    static func emptyTitle(query: String) -> String {
        query.isEmpty ? "여기에는 스킬이 없어요" : "‘\(query)’에 맞는 스킬이 없어요"
    }
}

enum SkillJobBoardRules {
    static let visibleRows = 3
    static let rowHeight: CGFloat = 42

    /// 끝난 기록만 지울 수 있다(핸드오프 4절 `안내판 지우기`).
    static func canDismiss(_ job: SkillJob) -> Bool { job.phase.finished }

    /// `BOARDING · 설치 중`처럼 상태 단어와 한국어 설명을 잇는다.
    static func statusLine(_ job: SkillJob) -> String {
        job.detail.isEmpty ? job.phase.word : "\(job.phase.word) · \(job.detail)"
    }

    static func rowLabel(_ job: SkillJob) -> String { "\(job.title), \(job.staffName), \(statusLine(job))" }

    static func dismissLabel(_ job: SkillJob) -> String { "\(job.title) 기록 지우기" }

    /// 3줄까지는 그대로, 넘으면 3줄 높이에서 스크롤한다.
    static func listHeight(count: Int) -> CGFloat { CGFloat(min(max(count, 0), visibleRows)) * rowHeight }
}
