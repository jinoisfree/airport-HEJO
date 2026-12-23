// 둘러보기의 칸 고르기와 검색 흐름(핸드오프 6.2절). M1 갈래가 채운다.
import Foundation
import HejoCore

extension SkillMarketModel {
    func selectSection(_ section: SkillSection) {
        guard section != state.browse.section else { return }
        state.browse.section = section
        browseQueryChanged()
    }

    func submitQuery() {}
    func listScrolled() {}
    func retryTerms() {}
    func applyBetterResults() {}

    /// 검색어나 칸이 바뀌었다. 늦게 온 옛 결과는 `searchEpoch`로 버린다.
    func browseQueryChanged() {
        searchEpoch += 1
        raw.hermes = []
        state.browse.notice = nil
        state.browse.searching = false
        render()
    }

    /// Hermes의 검색으로 직접 찾는다. 결과는 `Hermes에서 찾음` 묶음에 더한다.
    func searchHermes() {
        let query = state.browse.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let service, let profile = state.selectedStaff?.profile else { return }
        searchEpoch += 1
        let epoch = searchEpoch
        let scope = self.scope
        raw.hermes = []
        state.browse.notice = nil
        state.browse.searching = true
        render()
        spawn {
            do {
                let found = try await service.search(query: query, source: "all", profile: profile)
                guard epoch == self.searchEpoch, scope == self.scope else { return }
                self.raw.hermes = found.results
                if !found.timedOut.isEmpty {
                    let names = found.timedOut.map(self.sourceLabel).joined(separator: ", ")
                    self.state.browse.notice = "시간이 넘어 결과가 빠진 출처가 있어요: \(names)"
                } else if self.raw.hubSources.contains(where: \.rateLimited) {
                    self.state.browse.notice = "요청 제한에 걸린 출처가 있어 일부 결과가 빠질 수 있어요"
                }
            } catch {
                guard epoch == self.searchEpoch, scope == self.scope else { return }
                self.state.browse.notice = "찾지 못했어요. " + SkillServerText.korean(error)
            }
            self.state.browse.searching = false
            self.render()
        }
    }

    func sourceLabel(_ id: String) -> String {
        switch id {
        case "official": "공식 장터"
        default: raw.hubSources.first { $0.id == id }?.label ?? id
        }
    }
}
