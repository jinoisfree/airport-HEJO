// 둘러보기의 칸 고르기와 검색 흐름(핸드오프 6.2절): 기다리기 → 간단한 묶음 → 풀이 → 전체 목록 → AI 풀이.
// 검색어는 메모리에만 둔다. UserDefaults와 로그에 남기지 않는다.
import Foundation
import HejoCore

/// 지금 목록을 찾은 검색. 글이 바뀌면 새로 만든다.
struct SkillBrowseSearch {
    enum AI { case idle, asking, done, failed }

    var text = ""
    /// 공식 목록을 거르고 전체 목록에 보낸 묶음.
    var groups: [[String]] = []
    var isAddress = false
    /// 글이 바뀌었지만 아직 찾기 시작하지 않았다.
    var pending = false
    /// 풀이의 답(또는 실패)을 받았다. 그 뒤에 전체 목록을 읽는다.
    var answered = true
    /// 풀이 요청이 실패해 간단한 묶음을 쓰고 있다.
    var lost = false
    /// 거짓이면 풀지 못한 한글 낱말이 남아 AI에 물을 수 있다.
    var complete = true
    /// Enter를 눌렀거나 글이 1.5초 그대로다. 이때부터 AI를 부를 수 있다.
    var due = false
    var ai = AI.idle
    /// 사용자가 이 결과를 보고 있어 저절로 바꾸지 않은 더 나은 묶음.
    var better: [[String]]?
    /// 이 결과를 스크롤했거나 여기서 줄을 골랐다.
    var touched = false
}

/// `Hermes에서 직접 찾기`. 직원별 요청이라 직원을 바꾸면 같은 것을 다시 보낸다.
struct SkillHermesSearch {
    enum Ask: Equatable {
        case word(String)
        /// `SKILL.md`를 바로 가리키는 주소.
        case document(String)
        case address(String)
    }
    /// 보냈거나 답을 받은 요청. 실패하면 비워 다시 찾을 수 있게 한다.
    var ask: Ask?
    var running = false
}

extension SkillMarketModel {
    static let filterDelay = Duration.milliseconds(400)
    /// 글이 멈춘 뒤 AI를 부르기까지. `filterDelay`를 뺀 나머지를 이어서 기다린다.
    static let termsDelay = Duration.milliseconds(1500)
    static let manyResultsLimit = 10_000
    static let tooLongNotice = "검색어가 너무 길어요(200자까지)"

    // MARK: 칸

    func selectSection(_ section: SkillSection) {
        guard section != state.browse.section else { return }
        state.browse.section = section
        // 주소로 찾은 한 줄은 칸과 관계없이 보인다.
        guard !search.isAddress || search.pending else { return renderBrowse() }
        dropSearchRequests()
        resumeSearch()
        render()
    }

    /// 떠 있던 `catalog`·`terms`·`hub/search`의 답을 쓰지 않는다.
    private func dropSearchRequests() {
        searchEpoch += 1
        dropCatalogRequests()
        hermes = SkillHermesSearch()
        raw.hermes = SkillLines()
        state.browse.notice = nil
    }

    /// 같은 검색을 새 칸에서 이어 간다. 받은 풀이는 다시 묻지 않고, 버린 요청만 다시 보낸다.
    private func resumeSearch() {
        if !search.pending {
            if let better = search.better { search.groups = better }
            search.better = nil
            search.touched = false
            if search.ai == .asking { search.ai = .idle }
        }
        // 다른 칸의 줄을 새 칸의 결과처럼 보이지 않는다.
        if let wanted = wantedCatalog, wanted != raw.catalog.key { clearCatalogLines() }
        guard !search.pending else { return }
        guard !search.isAddress else { return askAddress() }
        guard search.answered else { return requestTerms() }
        openCatalogIfNeeded()
        askAIIfDue()
    }

    // MARK: 글

    /// 검색칸의 글이 바뀌었다. 조합 중인 글자까지 든 글이고, 이 값을 칸에 되쓰지 않는다.
    func browseQueryChanged() {
        let text = SkillSearch.clean(state.browse.query)
        typing += 1
        if SkillSearch.isTooLong(text) {
            // 앞의 목록과 쓴 글을 그대로 둔다.
            if search.pending {
                search.pending = false
                resumeSearch()
            }
            state.browse.notice = Self.tooLongNotice
            return renderBrowse()
        }
        if !search.pending, text == search.text {
            // 빈칸만 바뀌었다. 결과는 그대로 두고 AI를 부르기까지의 시간만 다시 센다.
            if state.browse.notice == Self.tooLongNotice { state.browse.notice = nil }
            if !text.isEmpty { waitForTyping(applies: false) }
            return renderBrowse()
        }
        dropSearchRequests()
        guard !text.isEmpty else { return startSearch(text) }
        search.pending = true
        renderBrowse()
        waitForTyping(applies: true)
    }

    private func waitForTyping(applies: Bool) {
        let id = typing
        spawn {
            var rest = Self.termsDelay
            if applies {
                try? await self.sleep(Self.filterDelay)
                guard id == self.typing else { return }
                self.startSearch(SkillSearch.clean(self.state.browse.query))
                rest -= Self.filterDelay
            }
            try? await self.sleep(rest)
            guard id == self.typing else { return }
            self.search.due = true
            self.askAIIfDue()
        }
    }

    /// 검색칸의 Enter. 기다리지 않고 바로 찾고, 풀지 못한 낱말이 있으면 AI도 바로 부른다.
    func submitQuery() {
        let text = SkillSearch.clean(state.browse.query)
        guard !text.isEmpty, !SkillSearch.isTooLong(text) else { return }
        typing += 1
        if search.pending {
            startSearch(text)
        } else if search.isAddress {
            askAddress()
        }
        search.due = true
        askAIIfDue()
    }

    private func startSearch(_ text: String) {
        search = SkillBrowseSearch(text: text, groups: SkillSearch.simpleGroups(text), isAddress: SkillSearch.isAddress(text))
        if search.isAddress {
            search.groups = []
            askAddress()
        } else if text.isEmpty {
            if let wanted = wantedCatalog, wanted != raw.catalog.key { clearCatalogLines() }
            openCatalogIfNeeded()
        } else {
            search.answered = false
            requestTerms()
        }
        renderBrowse()
    }

    // MARK: 풀이

    /// 뺄 말과 낱말표로 푼다(AI 없음). 답이 없어도 간단한 묶음으로 전체 목록을 읽는다.
    private func requestTerms() {
        let text = search.text
        guard let service else {
            search.answered = true
            search.lost = true
            if SkillSearch.hasHangul(text) { search.ai = .failed }
            return
        }
        let epoch = searchEpoch
        spawn {
            do {
                let terms = try await service.terms(query: text, generate: false)
                guard epoch == self.searchEpoch else { return }
                self.search.groups = terms.groups
                self.search.complete = terms.complete
            } catch {
                guard epoch == self.searchEpoch else { return }
                self.search.lost = true
                // 예전 플러그인이면 풀 길이 없다. 다른 실패이고 한글이면 `다시 시도`를 보인다.
                if error as? SkillHubError != .catalogUnavailable, SkillSearch.hasHangul(text) { self.search.ai = .failed }
            }
            self.search.answered = true
            self.openCatalogIfNeeded()
            self.askAIIfDue()
            self.renderBrowse()
        }
    }

    /// 풀지 못한 한글 낱말이 있고 글이 멈췄을 때 AI를 한 번 부른다.
    private func askAIIfDue() {
        guard search.due, search.answered, !search.complete, search.ai == .idle, !search.pending, let service else { return }
        search.ai = .asking
        renderBrowse()
        let text = search.text
        let epoch = searchEpoch
        spawn {
            do {
                let terms = try await service.terms(query: text, generate: true)
                guard epoch == self.searchEpoch else { return }
                self.search.ai = .done
                if terms.groups != self.search.groups {
                    if self.search.touched { self.search.better = terms.groups } else { self.useGroups(terms.groups) }
                }
            } catch {
                guard epoch == self.searchEpoch else { return }
                self.search.ai = .failed
            }
            self.renderBrowse()
        }
    }

    private func useGroups(_ groups: [[String]]) {
        search.groups = groups
        search.better = nil
        search.touched = false
        if !hermes.running, raw.hermes.count == 0 {
            // 앞 묶음의 낱말로 찾아 없었던 것이다. 새 낱말로 다시 찾을 수 있게 그 기록과 안내를 지운다.
            hermes = SkillHermesSearch()
            if state.browse.notice != Self.tooLongNotice { state.browse.notice = nil }
        }
        openCatalogIfNeeded()
    }

    func listScrolled() {
        if !search.text.isEmpty { search.touched = true }
    }

    func retryTerms() {
        guard search.ai == .failed, !search.pending else { return }
        search.ai = .idle
        search.due = true
        if search.lost {
            search.lost = false
            search.answered = false
            requestTerms()
        } else {
            askAIIfDue()
        }
        renderBrowse()
    }

    func applyBetterResults() {
        guard let better = search.better else { return }
        useGroups(better)
        renderBrowse()
    }

    var wording: SkillSearchWording {
        guard !search.pending, !search.text.isEmpty, !search.isAddress else { return .none }
        if search.better != nil { return .better }
        switch search.ai {
        case .asking: return .looking
        case .failed: return .failed
        case .idle, .done: break
        }
        let found = SkillSearch.meanings(search.groups)
        return found.isEmpty ? .none : .found(found)
    }

    // MARK: Hermes에서 직접 찾기

    /// Hermes의 검색으로 직접 찾는다. 결과는 `Hermes에서 찾음` 묶음에 더한다.
    func searchHermes() {
        let text = SkillSearch.clean(state.browse.query)
        guard !text.isEmpty, !SkillSearch.isTooLong(text), !hermes.running else { return }
        if SkillSearch.isAddress(text) { return askHermes(Self.addressAsk(text)) }
        let groups = !search.pending && search.text == text ? (search.better ?? search.groups) : SkillSearch.simpleGroups(text)
        askHermes(.word(SkillSearch.hermesWord(groups, text: text)))
    }

    private static func addressAsk(_ text: String) -> SkillHermesSearch.Ask {
        SkillSearch.isDocumentAddress(text) ? .document(text) : .address(text)
    }

    /// 지금 검색의 주소로 찾는다. 찾는 중이거나 답을 받았으면 다시 보내지 않는다(실패했으면 보낸다).
    private func askAddress() {
        if !hermes.running, hermes.ask == nil { askHermes(Self.addressAsk(search.text)) }
    }

    func repeatHermesSearch() {
        if let ask = hermes.ask { askHermes(ask) }
    }

    private func askHermes(_ ask: SkillHermesSearch.Ask) {
        guard let service, let profile = state.selectedStaff?.profile else { return }
        let epoch = searchEpoch
        let scope = self.scope
        hermes = SkillHermesSearch(ask: ask, running: true)
        raw.hermes = SkillLines()
        state.browse.notice = nil
        renderBrowse()
        spawn {
            var skills: [HubSkill] = []
            var notice: String?
            var failed = false
            do {
                switch ask {
                case .document(let address):
                    let preview = try await service.preview(identifier: address, profile: profile)
                    skills = [HubSkill(identifier: preview.identifier.isEmpty ? address : preview.identifier, name: preview.name,
                                       description: preview.description, source: preview.source, trustLevel: preview.trustLevel, repo: preview.repo)]
                case .address(let address):
                    let found = try await service.search(query: address, source: "all", profile: profile)
                    skills = found.results
                    notice = skills.isEmpty ? "SKILL.md 주소를 넣어 주세요" : self.missedSources(found)
                case .word(let word):
                    let found = try await service.search(query: word, source: "all", profile: profile)
                    skills = found.results
                    notice = [Self.hermesNotice(word, empty: skills.isEmpty), self.missedSources(found)].compactMap(\.self).joined(separator: ". ")
                }
            } catch {
                failed = true
                notice = "찾지 못했어요. " + SkillServerText.korean(error)
            }
            guard epoch == self.searchEpoch, scope == self.scope else { return }
            self.hermes = SkillHermesSearch(ask: failed ? nil : ask, running: false)
            var lines = SkillLines()
            lines.append(skills, by: self)
            self.raw.hermes = lines
            // 그 사이 글이 너무 길어졌으면 그 안내가 먼저다.
            if self.state.browse.notice != Self.tooLongNotice { self.state.browse.notice = notice }
            self.renderBrowse()
        }
    }

    /// 어떤 말로 찾았는지 알린다. 한글로 찾았으면 영어로도 찾아보게 한다.
    private static func hermesNotice(_ word: String, empty: Bool) -> String {
        if SkillSearch.isEnglish(word) { return empty ? "\(word)로 찾았지만 결과가 없어요" : "\(word)로 찾았어요" }
        return "‘\(word)’ 그대로 찾았어요. 영어로도 찾아보세요"
    }

    private func missedSources(_ found: HubSearchResult) -> String? {
        if !found.timedOut.isEmpty {
            return "시간이 넘어 결과가 빠진 출처가 있어요: " + found.timedOut.map(sourceLabel).joined(separator: ", ")
        }
        return raw.hubSources.contains(where: \.rateLimited) ? "요청 제한에 걸린 출처가 있어 일부 결과가 빠질 수 있어요" : nil
    }

    /// 출처 이름(핸드오프 6.1절). skills.sh는 전체 목록과 Hermes 검색이 다른 이름으로 준다. 모르는 출처는 받은 이름 그대로다.
    func sourceLabel(_ id: String) -> String {
        switch id {
        case "official": "공식 장터"
        case "clawhub": "ClawHub"
        case "skills.sh", "skills-sh": "skills.sh"
        case "github": "GitHub"
        case "lobehub": "LobeHub"
        case "browse-sh": "browse.sh"
        default: raw.hubSources.first { $0.id == id }?.label ?? id
        }
    }
}
