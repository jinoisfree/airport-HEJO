// 둘러보기 화면과 설치 안내판이 무엇을 보일지 정하는 규칙. 화면은 이 값을 그리기만 한다(시험이 창 없이 확인한다).
import Foundation

/// 목록 자리에 보일 것.
enum SkillBrowseContent: Equatable {
    case loading
    case failed(String)
    case searching
    /// 맞는 스킬이 없다.
    case empty(query: String)
    case list
}

/// 목록 줄 오른쪽에 보일 것.
enum SkillRowTrailing: Equatable {
    enum Tone: Equatable { case ok, dim, bad, warn }
    case install
    case status(String, tone: Tone, busy: Bool)
}

/// 목록 줄의 글. 번역이 오면 바뀐다.
struct SkillRowText: Equatable {
    let title: String
    /// 옆에 작게 둘 원래 이름. 보이는 이름과 같으면 없다.
    let name: String?
    let summary: String
    /// `자동 번역` 표시의 자리. 이름과 설명이 모두 번역돼도 한 번만 보인다.
    let tag: Tag?
    enum Tag: Equatable { case title, summary }
}

/// 목록 끝(또는 빈 화면)의 안내 한 줄.
struct SkillTailLine: Equatable {
    let text: String
    var busy = false
    var retries = false
}

enum SkillBrowseRules {
    static let navWidth: CGFloat = 192

    /// 천 단위 쉼표를 넣은 수. Mac의 지역 설정에 따라 달라지지 않는다.
    static func count(_ value: Int) -> String { value.formatted(.number.locale(Locale(identifier: "ko_KR"))) }

    static func content(_ state: SkillBrowseState) -> SkillBrowseContent {
        switch state.phase {
        case .idle, .loading: return .loading
        case let .failed(reason): return .failed(reason)
        case .ready: break
        }
        if state.groups.contains(where: { !$0.items.isEmpty }) { return .list }
        if state.searching || state.tail == .loading { return .searching }
        return .empty(query: state.query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: 검색어 풀이

    /// `유튜브 → youtube, video transcript로 찾았어요`. 풀린 낱말이 없으면 `nil`.
    static func foundLine(_ meanings: [SkillWordMeaning]) -> String? {
        let parts = meanings.filter { !$0.english.isEmpty }.map { "\($0.word) → \($0.english.joined(separator: ", "))" }
        return parts.isEmpty ? nil : parts.joined(separator: " · ") + "로 찾았어요"
    }

    // MARK: 줄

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

    /// `name`과 `summary`는 번역기를 거친 이름과 설명이다.
    static func text(_ item: SkillItem, name: SkillLineShown, summary: SkillLineShown) -> SkillRowText {
        let title = name.translated ? name.text : item.title
        let lacksSummary = lacksSummary(item)
        let tag: SkillRowText.Tag? = if summary.translated, !lacksSummary { .summary } else if name.translated { .title } else { nil }
        return SkillRowText(
            title: title, name: item.name.isEmpty || item.name == title ? nil : item.name,
            summary: lacksSummary ? (["설명이 없는 스킬이에요"] + repo(item)).joined(separator: " · ") : summary.text, tag: tag)
    }

    static func lacksSummary(_ item: SkillItem) -> Bool { item.summary.allSatisfy(\.isWhitespace) }

    private static func repo(_ item: SkillItem) -> [String] { [item.repo ?? ""].filter { !$0.isEmpty } }

    /// VoiceOver가 읽는 줄 이름: 이름, 원래 이름, 출처, (설명이 없으면) 저장소, 설치 상태.
    static func rowLabel(_ item: SkillItem, text: SkillRowText) -> String {
        var parts = [text.title]
        if let name = text.name { parts.append(name) }
        if let source = item.sourceLabel, !source.isEmpty { parts.append(source) }
        if lacksSummary(item) { parts += repo(item) }
        switch trailing(item.mark) {
        case .install: parts.append("설치 안 됨")
        case let .status(text, _, _): parts.append(text)
        }
        return parts.joined(separator: ", ")
    }

    // MARK: 목록 끝과 빈 화면

    static func tailLine(_ tail: SkillListTail) -> SkillTailLine? {
        switch tail {
        case .none: nil
        case .loading: SkillTailLine(text: "불러오는 중이에요", busy: true)
        case .end: SkillTailLine(text: "다 봤어요")
        case .preparing: SkillTailLine(text: "전체 스킬 목록을 받는 중이에요. 공식 스킬은 지금 쓸 수 있어요", busy: true)
        case let .failed(reason): SkillTailLine(text: reason.isEmpty ? "전체 스킬 목록을 불러오지 못했어요" : reason, retries: true)
        case .unsupported: SkillTailLine(text: "HEJO 플러그인을 업데이트하면 전체 스킬 목록을 볼 수 있어요")
        }
    }

    /// 전체 목록을 아직 보지 못했으면 없다고 잘라 말하지 않는다.
    static func emptyTitle(query: String, tail: SkillListTail) -> String {
        if missesCatalog(tail) { return query.isEmpty ? "아직 보여 줄 스킬이 없어요" : "아직 ‘\(query)’에 맞는 스킬을 찾지 못했어요" }
        return query.isEmpty ? "여기에는 스킬이 없어요" : "‘\(query)’에 맞는 스킬이 없어요"
    }

    static func emptyDetail(query: String, tail: SkillListTail) -> String? {
        if missesCatalog(tail) { return tailLine(tail)?.text }
        return query.isEmpty ? nil : "다른 낱말로 찾아보세요."
    }

    private static func missesCatalog(_ tail: SkillListTail) -> Bool {
        switch tail {
        case .preparing, .failed, .unsupported: true
        case .none, .loading, .end: false
        }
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
