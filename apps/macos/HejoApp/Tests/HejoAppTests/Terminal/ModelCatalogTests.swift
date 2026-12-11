// 모델 목록 계산 시험: 제공자 거르기·구역 순서, 최신·이전 분류, 표시 이름, 다른 제공자의 현재 모델, ⌘/ 순환.
// 모델 이름은 모두 가상의 시험 입력이다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

private func source(_ id: String, _ provider: String = "anthropic", context: Int? = nil) -> ModelCatalog.Source {
    ModelCatalog.Source(provider: provider, id: id, contextWindow: context)
}

private func claude(_ ids: String...) -> [ModelCatalog.Source] { ids.map { source($0) } }
private func codex(_ ids: String...) -> [ModelCatalog.Source] { ids.map { source($0, "openai-codex") } }

private func ref(_ id: String, _ provider: String = "anthropic") -> ModelRef { ModelRef(provider: provider, id: id) }

@Suite struct ModelCatalogTests {
    // 최신·이전 분류: 계열마다 버전이 가장 큰 하나가 최신. 최신 구역은 Hermes 순서.
    @Test func classifiesClaudeExample() {
        let catalog = ModelCatalog(sources: claude(
            "claude-opus-5-5", "claude-opus-5-1", "claude-opus-4-8-20260101", "claude-sonnet-5-5", "claude-sonnet-5-0", "claude-haiku-5-5"), current: nil)
        #expect(catalog.sections.count == 1)
        #expect(catalog.sections[0].latest.map(\.modelID) == ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"])
        #expect(catalog.sections[0].previous.map(\.modelID) == ["claude-opus-5-1", "claude-opus-4-8-20260101", "claude-sonnet-5-0"])
        #expect(catalog.sections[0].previousToggleTitle == "이전 모델 (3)")
    }

    @Test func classifiesCodexExample() {
        let catalog = ModelCatalog(sources: codex("gpt-5.6-codex", "gpt-5.5-codex", "gpt-5.6"), current: nil)
        #expect(catalog.sections.map(\.title) == ["Codex"])
        #expect(catalog.sections[0].latest.map(\.modelID) == ["gpt-5.6-codex", "gpt-5.6"])
        #expect(catalog.sections[0].previous.map(\.modelID) == ["gpt-5.5-codex"])
    }

    // 문자 비교가 아니라 숫자 비교: 5-10 > 5-9 (어느 순서로 와도).
    @Test func comparesVersionsNumerically() {
        for ids in [["claude-opus-5-9", "claude-opus-5-10"], ["claude-opus-5-10", "claude-opus-5-9"]] {
            let section = ModelCatalog(sources: ids.map { source($0) }, current: nil).sections[0]
            #expect(section.latest.map(\.modelID) == ["claude-opus-5-10"])
            #expect(section.previous.map(\.modelID) == ["claude-opus-5-9"])
        }
    }

    // 버전이 같으면 날짜 꼬리가 없는 ID가 최신.
    @Test func sameVersionPrefersNoDateTail() {
        for ids in [["claude-opus-4-8-20260101", "claude-opus-4-8"], ["claude-opus-4-8", "claude-opus-4-8-20260101"]] {
            let section = ModelCatalog(sources: ids.map { source($0) }, current: nil).sections[0]
            #expect(section.latest.map(\.modelID) == ["claude-opus-4-8"])
            #expect(section.previous.map(\.modelID) == ["claude-opus-4-8-20260101"])
        }
    }

    // 날짜 꼬리만 있는 쌍: 날짜가 늦은 쪽이 최신. 날짜까지 같으면 Hermes 순서에서 앞선 것.
    @Test func dateTailOnlyPairPrefersLaterDate() {
        for ids in [["claude-opus-4-8-20260101", "claude-opus-4-8-20260301"], ["claude-opus-4-8-20260301", "claude-opus-4-8-20260101"]] {
            let section = ModelCatalog(sources: ids.map { source($0) }, current: nil).sections[0]
            #expect(section.latest.map(\.modelID) == ["claude-opus-4-8-20260301"])
            #expect(section.previous.map(\.modelID) == ["claude-opus-4-8-20260101"])
        }
        #expect(ModelCatalog.latestIndices(ids: ["model-x-1-0", "model-x-1.0"]) == [0])
    }

    // 숫자가 없는 ID는 그 자체로 한 계열이며 최신.
    @Test func idsWithoutNumbersAreTheirOwnLatest() {
        let section = ModelCatalog(sources: codex("codex-mini", "codex-max", "gpt-5.6", "gpt-5.5"), current: nil).sections[0]
        #expect(section.latest.map(\.modelID) == ["codex-mini", "codex-max", "gpt-5.6"])
        #expect(section.previous.map(\.modelID) == ["gpt-5.5"])
    }

    // 계열은 제공자 안에서만 묶인다.
    @Test func familiesDoNotCrossProviders() {
        let catalog = ModelCatalog(sources: [source("shared-1-2"), source("shared-1-1", "openai-codex")], current: nil)
        #expect(catalog.latestEntries.map(\.modelID) == ["shared-1-2", "shared-1-1"])
    }

    // 제공자 거르기: anthropic → Claude, openai-codex → Codex만. 구역 순서는 Claude, Codex. 빈 구역은 없다.
    @Test func filtersProvidersAndOrdersSections() {
        let sources = codex("gpt-5.6") + [source("model-example-1", "example-provider")] + claude("claude-opus-5-5")
        let catalog = ModelCatalog(sources: sources, current: nil)
        #expect(catalog.sections.map(\.title) == ["Claude", "Codex"])
        #expect(catalog.sections.map(\.provider) == [.claude, .codex])
        #expect(catalog.entries.map(\.modelID) == ["claude-opus-5-5", "gpt-5.6"])
        #expect(catalog.sourceCount == 3)

        let onlyClaude = ModelCatalog(sources: claude("claude-opus-5-5") + [source("m", "example-provider")], current: nil)
        #expect(onlyClaude.sections.map(\.title) == ["Claude"])

        let none = ModelCatalog(sources: [source("model-example-1", "example-provider")], current: nil)
        #expect(none.isEmpty && none.sections.isEmpty && none.sourceCount == 1)
        #expect(ModelCatalog(sources: [], current: nil).sourceCount == 0)
    }

    // 표시 이름 규칙. 규칙 밖 ID는 그대로.
    @Test func displayNames() {
        #expect(ModelCatalog.displayName(for: "claude-opus-5-5") == "Opus 5.5")
        #expect(ModelCatalog.displayName(for: "claude-sonnet-5-10") == "Sonnet 5.10")
        #expect(ModelCatalog.displayName(for: "gpt-5.6-codex") == "GPT-5.6 Codex")
        #expect(ModelCatalog.displayName(for: "gpt-5.6") == "GPT-5.6")
        for id in ["claude-opus-4-8-20260101", "claude-opus-5", "codex-mini", "gpt-5", "gpt-5.6-20260101", "model-example-1", "claude-3-5-sonnet"] {
            #expect(ModelCatalog.displayName(for: id) == id)
        }
    }

    // 보조 글: ID와, 알 때만 문맥 한도.
    @Test func subtitleShowsIDAndKnownContextLimit() {
        let catalog = ModelCatalog(sources: [source("claude-opus-5-5", context: 200_000), source("claude-sonnet-5-5")], current: nil)
        #expect(catalog.entries.map(\.subtitle) == ["claude-opus-5-5 · 200K", "claude-sonnet-5-5"])
        #expect(catalog.entries.map(\.displayName) == ["Opus 5.5", "Sonnet 5.5"])
    }

    // 현재 모델: 보이는 모델이면 표시 이름. 이전 모델이면 그 구역을 펼친다.
    @Test func currentInsideVisibleList() {
        let sources = claude("claude-opus-5-5", "claude-opus-5-1")
        let latest = ModelCatalog(sources: sources, current: ref("claude-opus-5-5"))
        #expect(latest.currentTitle == "Opus 5.5" && latest.outsideCurrent == nil && latest.outsideCurrentLine == nil)
        #expect(latest.expandedProviderForCurrent == nil)

        let previous = ModelCatalog(sources: sources, current: ref("claude-opus-5-1"))
        #expect(previous.currentEntry?.isLatest == false && previous.expandedProviderForCurrent == .claude)
    }

    // 다른 제공자가 현재 모델: 칩은 ID 그대로, 맨 위 `현재: <ID>` 줄, 다른 제공자의 다른 모델은 보이지 않는다.
    @Test func currentFromOtherProvider() {
        let sources = claude("claude-opus-5-5") + [source("model-example-1", "example-provider"), source("model-example-2", "example-provider")]
        let catalog = ModelCatalog(sources: sources, current: ref("model-example-1", "example-provider"))
        #expect(catalog.currentEntry == nil)
        #expect(catalog.currentTitle == "model-example-1")
        #expect(catalog.outsideCurrent == ref("model-example-1", "example-provider"))
        #expect(catalog.outsideCurrentLine == "현재: model-example-1")
        #expect(catalog.entries.map(\.modelID) == ["claude-opus-5-5"])
        #expect(ModelCatalog(sources: sources, current: nil).currentTitle == nil)
    }

    // 검색: 표시 이름·ID에 대소문자 무시, 이전 모델 포함, 결과 없음.
    @Test func searchMatchesNameAndIDIncludingPrevious() {
        let catalog = ModelCatalog(sources: claude("claude-opus-5-5", "claude-opus-5-1", "claude-sonnet-5-5") + codex("gpt-5.6-codex"), current: nil)
        #expect(catalog.search("").map(\.title) == ["Claude", "Codex"] && catalog.search("  ") == catalog.sections)
        let opus = catalog.search("OPUS")
        #expect(opus.map(\.title) == ["Claude"])
        #expect(opus[0].latest.map(\.modelID) == ["claude-opus-5-5"] && opus[0].previous.map(\.modelID) == ["claude-opus-5-1"])
        #expect(catalog.search("5.1").flatMap(\.entries).map(\.modelID) == ["claude-opus-5-1"])        // 표시 이름 `Opus 5.1`
        #expect(catalog.search("opus-5-1").flatMap(\.entries).map(\.modelID) == ["claude-opus-5-1"])   // ID
        #expect(catalog.search("gpt-5.6 codex").flatMap(\.entries).map(\.modelID) == ["gpt-5.6-codex"])
        #expect(catalog.search("없는 모델").isEmpty)
    }

    // ⌘/ 순환: 최신만 Claude → Codex 순, 끝에서 처음으로.
    @Test func cycleVisitsOnlyLatestInSectionOrder() {
        let sources = codex("gpt-5.6-codex", "gpt-5.5-codex") + claude("claude-opus-5-5", "claude-opus-5-1", "claude-sonnet-5-5")
        func next(_ current: ModelRef?) -> ModelRef? { ModelCatalog(sources: sources, current: current).nextForCycle() }
        #expect(next(ref("claude-opus-5-5")) == ref("claude-sonnet-5-5"))
        #expect(next(ref("claude-sonnet-5-5")) == ref("gpt-5.6-codex", "openai-codex"))
        #expect(next(ref("gpt-5.6-codex", "openai-codex")) == ref("claude-opus-5-5"))
        // 현재가 이전 모델·다른 제공자·모름이면 첫 최신 모델.
        #expect(next(ref("claude-opus-5-1")) == ref("claude-opus-5-5"))
        #expect(next(ref("gpt-5.5-codex", "openai-codex")) == ref("claude-opus-5-5"))
        #expect(next(ref("model-example-1", "example-provider")) == ref("claude-opus-5-5"))
        #expect(next(nil) == ref("claude-opus-5-5"))
        #expect(SettingsCycle.nextModel(in: ModelCatalog(sources: sources, current: ref("claude-opus-5-5"))) == ref("claude-sonnet-5-5"))
    }

    // 최신 모델이 둘 미만이면 아무 일도 하지 않는다(이전 모델이 있어도).
    @Test func cycleNeedsTwoLatest() {
        let one = claude("claude-opus-5-5", "claude-opus-5-1") + [source("model-example-1", "example-provider")]
        #expect(ModelCatalog(sources: one, current: ref("claude-opus-5-1")).nextForCycle() == nil)
        #expect(ModelCatalog(sources: one, current: ref("claude-opus-5-5")).nextForCycle() == nil)
        let none = [source("model-example-1", "example-provider"), source("model-example-2", "example-provider")]
        #expect(ModelCatalog(sources: none, current: ref("model-example-1", "example-provider")).nextForCycle() == nil)
    }

    // 목록이 바뀌면 분류도 그 목록으로 다시 계산된다(새 모델이 곧바로 최신).
    @Test func newModelFromHermesBecomesLatest() {
        let before = ModelCatalog(sources: claude("claude-opus-5-5"), current: nil)
        let after = ModelCatalog(sources: claude("claude-opus-5-6", "claude-opus-5-5"), current: nil)
        #expect(before.latestEntries.map(\.modelID) == ["claude-opus-5-5"])
        #expect(after.latestEntries.map(\.modelID) == ["claude-opus-5-6"] && after.sections[0].previous.map(\.modelID) == ["claude-opus-5-5"])
    }

    // 입력 모양 둘(입력창의 `ModelList`, 설정 창의 `ModelOptions`)이 같은 결과를 낸다.
    @Test func buildsFromModelListAndModelOptions() {
        let list = ModelList(agent: "atlas", current: ref("claude-opus-5-1"), models: [
            ModelOption(provider: "anthropic", providerName: "Anthropic", id: "claude-opus-5-5", label: "x", contextWindow: 200_000),
            ModelOption(provider: "anthropic", providerName: "Anthropic", id: "claude-opus-5-1", label: "y"),
            ModelOption(provider: "example-provider", providerName: "Example", id: "model-example-1", label: "z"),
        ])
        let fromList = ModelCatalog(list: list, current: list.current)
        #expect(fromList.latestEntries.map(\.modelID) == ["claude-opus-5-5"] && fromList.currentEntry?.isLatest == false)
        #expect(fromList.latestEntries.first?.contextWindow == 200_000)

        let options = ModelOptions(current: AgentModelRef(provider: "example-provider", id: "model-example-1"), models: [
            .init(ref: AgentModelRef(provider: "anthropic", id: "claude-opus-5-5"), label: "x"),
            .init(ref: AgentModelRef(provider: "anthropic", id: "claude-opus-5-1"), label: "y"),
            .init(ref: AgentModelRef(provider: "example-provider", id: "model-example-1"), label: "z"),
        ])
        let fromOptions = ModelCatalog(options: options)
        #expect(fromOptions.sections[0].latest.map(\.agentRef) == [AgentModelRef(provider: "anthropic", id: "claude-opus-5-5")])
        #expect(fromOptions.sections[0].previous.map(\.agentRef) == [AgentModelRef(provider: "anthropic", id: "claude-opus-5-1")])
        #expect(fromOptions.outsideCurrentLine == "현재: model-example-1")
    }
}
