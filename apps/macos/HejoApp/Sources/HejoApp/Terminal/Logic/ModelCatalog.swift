// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// Hermes가 준 모델 목록을 입력창·설정 창이 보여 줄 모양으로 바꾼 것(순수 계산).
///
/// - 후보: 구독 로그인 경로가 확인된 모델(`subscriptionRoute` 참)과, 현재 모델의 제공자 slug와 같은 제공자의 모델(판정과 무관)이다.
///   - 판정이 거짓인 이유(API 키 로그인, 근거 부족)는 구별하지 않는다. 현재 제공자가 아닌 제공자의 거짓 모델은 숨긴다.
///   - 현재 모델이 없으면 예외도 없다. 현재 선택은 목록에 없어도 유지한다(`outsideCurrent`).
/// - 제공자 계열: Hermes 제공자 식별자(slug)만 보고 정한다(`Provider.family(of:)` 한 곳).
///   - 직원별 Claude·Codex 제공자도 포함한다. 모델 ID로 제공자를 추정하지 않는다.
/// - 구역마다 제공자는 하나: 한 계열의 제공자가 여럿이면 그중 하나의 모델만 보인다. 고르면 그 제공자 slug가 모델 ID와 함께 간다.
///   1. 현재 모델의 제공자가 그 계열이고 목록에 있으면 그 제공자(이름이 같은 모델이 있어도 직원을 다른 제공자로 옮기지 않는다).
///   2. 아니면(현재가 다른 계열·모름·목록에 없음) 그 계열에서 모델을 가장 많이 준 제공자, 개수가 같으면 Hermes 목록에 먼저 나온 제공자.
/// - 구역 순서는 Claude, Codex이고 모델이 없는 구역은 없다.
/// - 최신·이전: 구역 제공자 안에서 같은 계열(`VersionKey`) 중 버전이 가장 큰 하나가 최신, 나머지는 이전이다.
/// - 표시 이름은 계열·버전·별칭을 읽고 날짜는 보조 글에만 쓴다. 규칙 밖은 ID 그대로다.
///
/// 앱은 모델 이름·버전을 적어 두지 않는다. 목록이 바뀌면 이 값을 새로 만들면 분류도 새로 계산된다.
struct ModelCatalog: Equatable, Sendable {
    /// 제공자 계열(구역). 선언 순서가 구역 순서다.
    enum Provider: CaseIterable, Sendable {
        case claude
        case codex

        /// 구역 이름(흐린 글).
        var title: String {
            switch self {
            case .claude: return "Claude"
            case .codex: return "Codex"
            }
        }

        /// Hermes 제공자 slug의 계열. 어느 계열도 아니면 `nil`. 규칙은 타입 설명에 있다.
        static func family(of slug: String) -> Provider? {
            if slug == "anthropic" || slug == "claude" || slug.hasPrefix("claude-") { return .claude }
            if slug == "openai-codex" || slug == "codex" || slug.hasPrefix("codex-") { return .codex }
            return nil
        }
    }

    static func providerLabel(for slug: String) -> String {
        Provider.family(of: slug)?.title ?? slug
    }

    /// 계산의 입력 한 줄(Hermes가 준 순서 그대로 넘긴다).
    struct Source: Equatable, Sendable {
        var provider: String
        var id: String
        /// 문맥 한도(토큰). 모르면 `nil`.
        var contextWindow: Int?

        var subscriptionRoute: Bool

        init(provider: String, id: String, contextWindow: Int? = nil, subscriptionRoute: Bool = false) {
            self.provider = provider
            self.id = id
            self.contextWindow = contextWindow
            self.subscriptionRoute = subscriptionRoute
        }
    }

    /// 보이는 모델 한 줄.
    struct Entry: Equatable, Hashable, Sendable, Identifiable {
        /// 계열(구역). 실제 제공자 slug는 `ref.provider`.
        var provider: Provider
        /// 고를 때 보낼 `{provider, id}`.
        var ref: ModelRef
        var contextWindow: Int?
        var isLatest: Bool

        var id: ModelRef { ref }
        /// Hermes 모델 ID.
        var modelID: String { ref.id }
        /// 설정 창(`setModel`)에 넘기는 같은 값.
        var agentRef: AgentModelRef { AgentModelRef(provider: ref.provider, id: ref.id) }
        /// 줄의 이름(규칙 밖 ID는 그대로).
        let displayName: String
        /// 날짜 꼬리와 문맥 한도를 표시한다.
        var subtitle: String { ModelCatalog.subtitle(id: ref.id, contextWindow: contextWindow) }

        /// 검색어가 표시 이름이나 ID에 대소문자 구분 없이 들어 있으면 참. 빈 검색어(공백만 포함)는 모두 참.
        func matches(_ query: String) -> Bool {
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { return true }
            return displayName.range(of: needle, options: .caseInsensitive) != nil
                || ref.id.range(of: needle, options: .caseInsensitive) != nil
        }
    }

    /// 제공자 구역 하나. `latest`·`previous` 모두 Hermes가 준 순서다.
    struct Section: Equatable, Sendable, Identifiable {
        var provider: Provider
        /// 이 구역에 보이는 Hermes 제공자 slug(구역마다 하나).
        var slug: String
        var latest: [Entry]
        var previous: [Entry]

        var id: String { slug }
        var title: String { provider.title }
        /// 접힌 줄의 글(`이전 모델 (N)`). 이전 모델이 없으면 `nil`.
        var previousToggleTitle: String? { previous.isEmpty ? nil : "이전 모델 (\(previous.count))" }
        var entries: [Entry] { latest + previous }
        var isEmpty: Bool { latest.isEmpty && previous.isEmpty }
    }

    /// 보이는 구역(Claude, Codex 순, 빈 구역 없음).
    let sections: [Section]
    /// 직원의 현재 모델(보이지 않는 제공자일 수도 있다). 모르면 `nil`.
    let current: ModelRef?
    let currentTitle: String?
    /// 추천 필터 적용 전 원본 항목 수.
    let sourceCount: Int

    init(sources: [Source], current: ModelRef?) {
        self.current = current
        self.sourceCount = sources.count
        currentTitle = current.map { Self.displayName(for: $0.id) }
        // 현재 제공자 예외가 거짓 판정보다 앞선다(규칙은 타입 설명의 "후보").
        let eligible = sources.filter { $0.subscriptionRoute || $0.provider == current?.provider }
        sections = Provider.allCases.compactMap { provider in
            guard let slug = ModelCatalog.chosenSlug(for: provider, sources: eligible, current: current) else { return nil }
            let mine = Self.representatives(eligible.filter { $0.provider == slug }, currentID: current?.provider == slug ? current?.id : nil)
            let latest = ModelCatalog.latestIndices(ids: mine.map(\.id))
            let entries = mine.enumerated().map { index, source in
                let ref = ModelRef(provider: source.provider, id: source.id)
                return Entry(provider: provider, ref: ref, contextWindow: source.contextWindow,
                             isLatest: latest.contains(index), displayName: Self.displayName(for: ref.id))
            }
            let section = Section(provider: provider, slug: slug, latest: entries.filter(\.isLatest), previous: entries.filter { !$0.isLatest })
            return section.isEmpty ? nil : section
        }
    }

    /// 입력창의 주제 지정 모델이나 직원 기본 모델을 현재 모델로 받는다.
    init(list: ModelList, current: ModelRef?) {
        self.init(sources: list.models.map { Source(provider: $0.provider, id: $0.id, contextWindow: $0.contextWindow,
                                                      subscriptionRoute: $0.subscriptionRoute) }, current: current)
    }

    /// 설정 창 직원 탭: `ModelOptions`(문맥 한도 없음).
    init(options: ModelOptions) {
        self.init(sources: options.models.map { Source(provider: $0.ref.provider, id: $0.ref.id, subscriptionRoute: $0.subscriptionRoute) },
                  current: options.current.map { ModelRef(provider: $0.provider, id: $0.id) })
    }

    // MARK: 조회

    /// 계열 구역에 보일 제공자 slug. 규칙은 타입 설명의 "구역마다 제공자는 하나".
    static func chosenSlug(for family: Provider, sources: [Source], current: ModelRef?) -> String? {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for source in sources where Provider.family(of: source.provider) == family {
            if counts[source.provider] == nil { order.append(source.provider) }
            counts[source.provider, default: 0] += 1
        }
        if let current, counts[current.provider] != nil { return current.provider }
        // 개수가 더 많을 때만 바꾼다(같으면 Hermes 목록에서 앞선 것이 남는다).
        var best: (slug: String, count: Int)?
        for slug in order {
            let count = counts[slug, default: 0]
            if count > (best?.count ?? 0) { best = (slug, count) }
        }
        return best?.slug
    }

    /// 보이는 모델이 하나도 없다.
    var isEmpty: Bool { sections.isEmpty }
    /// 모든 보이는 모델(구역 순, 구역 안에서 최신 다음 이전).
    var entries: [Entry] { sections.flatMap(\.entries) }
    /// 보이는 최신 모델(Claude → Codex 구역 순, 구역 안은 Hermes 순). ⌘/ 순환의 대상이다(구역에 고른 제공자의 모델만).
    var latestEntries: [Entry] { sections.flatMap(\.latest) }

    func entry(for ref: ModelRef?) -> Entry? {
        guard let ref else { return nil }
        for section in sections {
            if let entry = section.latest.first(where: { $0.ref == ref })
                ?? section.previous.first(where: { $0.ref == ref }) { return entry }
        }
        return nil
    }

    /// 현재 모델의 줄(보이는 목록에 있을 때만).
    var currentEntry: Entry? { entry(for: current) }

    /// 현재 모델이 있는데 보이는 목록에 없으면(두 계열 밖이거나 Hermes 목록에 없음) 그 값. 선택 창·선택 상자 맨 위의 고를 수 없는 줄에 쓴다.
    var outsideCurrent: ModelRef? {
        guard let current, currentEntry == nil else { return nil }
        return current
    }

    var outsideCurrentLine: String? { outsideCurrent == nil ? nil : currentTitle.map { "현재: " + $0 } }

    /// 현재 모델이 이전 모델인 구역의 제공자(그 구역은 펼친 채로 연다). 해당 없으면 `nil`.
    var expandedProviderForCurrent: Provider? {
        guard let currentEntry, !currentEntry.isLatest else { return nil }
        return currentEntry.provider
    }

    /// 검색 결과 구역. 빈 검색어면 `sections` 그대로. 검색어가 있으면 이전 모델까지 표시 이름·ID로(대소문자 무시) 걸러 남은 줄이 있는 구역만 돌려준다.
    /// 결과가 비면 화면은 `맞는 모델이 없습니다`를 보인다.
    func search(_ query: String) -> [Section] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return sections }
        return sections.compactMap { section in
            let filtered = Section(provider: section.provider, slug: section.slug,
                                   latest: section.latest.filter { $0.matches(query) },
                                   previous: section.previous.filter { $0.matches(query) })
            return filtered.isEmpty ? nil : filtered
        }
    }

    /// ⌘/의 다음 모델: 보이는 최신 모델만 Claude → Codex 순으로 돈다. 현재가 이전·다른 제공자·모름이면 첫 최신 모델.
    /// 최신 모델이 둘 미만이면 `nil`(아무것도 하지 않는다).
    func nextForCycle() -> ModelRef? {
        SettingsCycle.nextModel(current: current, among: latestEntries.map(\.ref))
    }

    // MARK: 규칙

    /// 같은 ID의 문맥 변형 중 현재 선택을 우선하고, 현재 선택이 없으면 일반형을 쓴다.
    private static func representatives(_ sources: [Source], currentID: String?) -> [Source] {
        var selected: [String: Int] = [:]
        for (index, source) in sources.enumerated() {
            let base = visibleID(source.id)
            if let previous = selected[base] {
                if sources[previous].id == currentID { continue }
                if source.id != base && source.id != currentID { continue }
            }
            selected[base] = index
        }
        return selected.values.sorted().map { sources[$0] }
    }

    fileprivate static func visibleID(_ id: String) -> String {
        guard id.lowercased().hasSuffix("[1m]") else { return id }
        return String(id.dropLast(4))
    }

    static func displayName(for id: String) -> String {
        let visible = visibleID(id)
        let (base, variant) = splitVariant(visible)
        guard let name = baseDisplayName(for: splitDate(base).base) else { return visible }
        return name + (variant.map { " " + $0 } ?? "")
    }

    /// 끝의 `[...]` 변형 표시를 뗀 ID와 그 표시. 없으면 `(id, nil)`.
    static func splitVariant(_ id: String) -> (base: Substring, variant: String?) {
        guard let match = id.firstMatch(of: /\[[^\[\]]*\]$/), match.range.lowerBound > id.startIndex else { return (Substring(id), nil) }
        return (id[..<match.range.lowerBound], String(id[match.range]))
    }

    fileprivate static func splitDate(_ base: Substring) -> (base: Substring, date: String?) {
        if let match = base.firstMatch(of: /-(\d{4})-(\d{2})-(\d{2})$/) {
            return (base[..<match.range.lowerBound], String(match.1) + String(match.2) + String(match.3))
        }
        guard let match = base.firstMatch(of: /[-_.](\d{8})$/) else { return (base, nil) }
        return (base[..<match.range.lowerBound], String(match.1))
    }

    private static func isAlias(_ id: Substring) -> Bool { id.wholeMatch(of: /[A-Za-z]+/) != nil }

    private static func claudeVersion(_ id: Substring) -> String? {
        guard let match = id.wholeMatch(of: /claude-([A-Za-z]+)-([0-9]{1,3}(?:-[0-9]{1,3})*)/) else { return nil }
        return match.1.capitalized + " " + match.2.replacingOccurrences(of: "-", with: ".")
    }

    private static func baseDisplayName(for id: Substring) -> String? {
        if isAlias(id) { return id.capitalized }
        if let name = claudeVersion(id) { return name }
        if let match = id.wholeMatch(of: /claude-([0-9]{1,3}(?:-[0-9]{1,3})*)-([A-Za-z]+)/) {
            return match.2.capitalized + " " + match.1.replacingOccurrences(of: "-", with: ".")
        }
        guard let match = id.wholeMatch(of: /(gpt-[0-9]{1,3}(?:\.[0-9]{1,3})*[a-z]?|codex)((?:-[A-Za-z0-9.]+)*)/) else { return nil }
        var words = [match.1 == "codex" ? "Codex" : "GPT-" + String(match.1.dropFirst(4))]
        for token in match.2.split(separator: "-") {
            if token.wholeMatch(of: /[A-Za-z][A-Za-z0-9]*/) != nil {
                words.append(token.capitalized)
            } else if token.wholeMatch(of: /[0-9]+(?:\.[0-9]+)?[kKmM]/) != nil {
                words.append(token.uppercased())
            } else if token.wholeMatch(of: /[0-9]+(?:\.[0-9]+)*[A-Za-z0-9]*/) != nil {
                words.append(String(token))
            } else {
                return nil
            }
        }
        return words.joined(separator: " ")
    }

    static func subtitle(id: String, contextWindow: Int?) -> String {
        var parts: [String] = []
        let base = splitVariant(id).base
        if let date = splitDate(base).date {
            parts.append("\(date.prefix(4)).\(date.dropFirst(4).prefix(2)).\(date.suffix(2))")
        }
        if visibleID(id) == id, let contextWindow, contextWindow > 0, contextWindow != 1_000_000 {
            parts.append(TerminalFormat.tokens(contextWindow))
        }
        return parts.joined(separator: " · ")
    }

    /// 한 제공자 안의 ID 목록에서 최신인 위치들.
    static func latestIndices(ids: [String]) -> Set<Int> {
        var best: [String: Int] = [:]
        for (index, id) in ids.enumerated() {
            let key = VersionKey(id)
            guard let other = best[key.family] else { best[key.family] = index; continue }
            if key.isNewer(than: VersionKey(ids[other])) { best[key.family] = index }
        }
        return Set(best.values)
    }

}

/// 모델 ID 하나의 계열·버전·날짜 꼬리.
///
/// - 변형 표시: `[1m]`은 무시한다. 그 외 끝의 `[...]`는 떼어 계열 이름에 붙인다. 변형이 다른 ID는 서로 다른 계열이고, 그 안의 숫자는 버전으로 읽지 않는다.
/// - 날짜 꼬리: 끝의 `-`·`_`·`.` 뒤 8자리 숫자 또는 `-YYYY-MM-DD`. 계열·버전 계산에서 뺀다.
/// - 버전: 남은 ID의 숫자 부분. `-`·`.`로 이어진 숫자들(`5-5`, `5.6`)은 한 덩어리의 버전 `[5, 5]`·`[5, 6]`이고, 계열은 그 자리를 비운 나머지다.
/// - 숫자가 없는 ID(날짜 꼬리도 없음)는 그 자체로 한 계열이다.
struct VersionKey: Equatable {
    let family: String
    let version: [Int]
    let date: String?

    init(_ id: String) {
        let (base, variant) = ModelCatalog.splitVariant(ModelCatalog.visibleID(id))
        let (rest, date) = ModelCatalog.splitDate(base)
        var version: [Int] = []
        var family = ""
        var cursor = rest.startIndex
        for match in rest.matches(of: /\d+(?:[-.]\d+)*/) {
            family += rest[cursor..<match.range.lowerBound] + "\u{1}"
            version += match.output.split(whereSeparator: { $0 == "-" || $0 == "." }).compactMap { Int($0) }
            cursor = match.range.upperBound
        }
        family += rest[cursor...]
        if let variant { family += variant }
        let hasNumber = date != nil || !version.isEmpty
        self.family = (hasNumber ? "v:" : "n:") + family
        self.version = version
        self.date = date
    }

    /// 같은 계열 안에서 이 ID가 `other`보다 최신인가. 같으면 거짓(앞선 것이 남는다).
    func isNewer(than other: VersionKey) -> Bool {
        let count = max(version.count, other.version.count)
        for index in 0..<count {
            let mine = index < version.count ? version[index] : 0
            let theirs = index < other.version.count ? other.version[index] : 0
            if mine != theirs { return mine > theirs }
        }
        switch (date, other.date) {
        case (nil, .some): return true
        case (.some, nil): return false
        case let (.some(mine), .some(theirs)): return mine > theirs
        case (nil, nil): return false
        }
    }
}
