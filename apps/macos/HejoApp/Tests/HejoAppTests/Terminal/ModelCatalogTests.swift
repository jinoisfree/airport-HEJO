// 모델 목록 계산 시험: 제공자 계열·구역마다 제공자 하나·구역 순서, 최신·이전 분류, 표시 이름, 다른 제공자의 현재 모델, ⌘/ 순환.
// 모델 이름은 모두 가상의 시험 입력이다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

private func source(_ id: String, _ provider: String = "anthropic", context: Int? = nil) -> ModelCatalog.Source {
    ModelCatalog.Source(provider: provider, id: id, contextWindow: context, subscriptionRoute: true)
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
    @Test func numericVersionOrder() {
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

    // 구역 순서는 Claude, Codex. 빈 구역은 없다.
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

    // AC-2: 버전, 별칭, 날짜, 변형과 규칙 밖의 ID.
    @Test func displayNames() {
        for (id, expected) in [
            ("claude-opus-5-5", "Opus 5.5"), ("claude-opus-4-8-20260101", "Opus 4.8"),
            ("claude-sonnet-5-5", "Sonnet 5.5"), ("claude-sonnet-5-10", "Sonnet 5.10"),
            ("claude-opus-5", "Opus 5"), ("claude-haiku-4-5-20251001", "Haiku 4.5"),
            ("claude-opus-4-20250514", "Opus 4"), ("claude-3-5-sonnet", "Sonnet 3.5"),
            ("claude-3-5-sonnet-20241022", "Sonnet 3.5"), ("claude-3-haiku-20240307", "Haiku 3"),
            ("claude-sonnet-5-5[1m]", "Sonnet 5.5"), ("claude-sonnet-5", "Sonnet 5"),
            ("claude-sonnet-5[1m]", "Sonnet 5"), ("sonnet", "Sonnet"), ("opus", "Opus"),
            ("haiku", "Haiku"), ("fable", "Fable"), ("sonnet[1m]", "Sonnet"), ("o3[1m]", "o3"),
            ("gpt-5", "GPT-5"), ("gpt-5.6", "GPT-5.6"), ("gpt-5-codex", "GPT-5 Codex"),
            ("gpt-5.6-codex", "GPT-5.6 Codex"), ("gpt-5.1-codex-max", "GPT-5.1 Codex Max"),
            ("gpt-6.1-sol-pro", "GPT-6.1 Sol Pro"), ("gpt-6-astra", "GPT-6 Astra"),
            ("gpt-6.1-terra-900k", "GPT-6.1 Terra 900K"), ("gpt-6-luna-900k", "GPT-6 Luna 900K"),
            ("gpt-6-astra-900k", "GPT-6 Astra 900K"), ("gpt-6-sol-900k", "GPT-6 Sol 900K"),
            ("codex-mini-1.5m-12", "Codex Mini 1.5M 12"), ("gpt-6-1m-3b", "GPT-6 1M 3b"),
            ("gpt-4o", "GPT-4o"), ("gpt-4o-mini", "GPT-4o Mini"), ("gpt-5.6-20260101", "GPT-5.6"),
            ("gpt-5.6-codex[fast]", "GPT-5.6 Codex [fast]"), ("codex-mini", "Codex Mini"),
            ("codex-mini-latest", "Codex Mini Latest"), ("claude-new-123-456", "New 123.456"),
        ] {
            #expect(ModelCatalog.displayName(for: id) == expected)
        }
        for id in ["model-example-1", "o3", "x[", "x]", "", "claude-new-1234", "gpt-1.2345", "o3[fast]"] {
            #expect(ModelCatalog.displayName(for: id) == id)
        }
    }

    // AC-3: 보조 글에는 날짜와 문맥 한도만 남긴다.
    @Test func subtitleShowsDateAndKnownContextLimit() {
        let catalog = ModelCatalog(sources: [source("claude-opus-5-5", context: 200_000), source("claude-sonnet-5-5")], current: nil)
        #expect(catalog.entries.map(\.subtitle) == ["200K", ""])
        #expect(catalog.entries.map(\.displayName) == ["Opus 5.5", "Sonnet 5.5"])
        #expect(ModelCatalog.subtitle(id: "claude-haiku-4-5-20251001", contextWindow: 200_000) == "2025.10.01 · 200K")
        #expect(ModelCatalog.subtitle(id: "claude-haiku-4-5-20251001[1m]", contextWindow: nil) == "2025.10.01")
        for query in ["claude-sonnet-5-5", "5-5", "5.5"] {
            #expect(catalog.search(query).flatMap(\.entries).contains { $0.modelID == "claude-sonnet-5-5" })
        }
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

    // AC-4: 목록 밖에서도 같은 표시 이름을 쓴다.
    @Test func currentFromOtherProvider() {
        let sources = claude("claude-opus-5-5") + [source("model-example-1", "example-provider"), source("model-example-2", "example-provider")]
        let outside = ModelCatalog(sources: sources, current: ref("claude-sonnet-5-5", "example-provider"))
        #expect(outside.outsideCurrentLine == "현재: Sonnet 5.5")
        #expect(outside.currentTitle == "Sonnet 5.5")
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
            ModelOption(provider: "anthropic", providerName: "Anthropic", id: "claude-opus-5-5", label: "x", contextWindow: 200_000, subscriptionRoute: true),
            ModelOption(provider: "anthropic", providerName: "Anthropic", id: "claude-opus-5-1", label: "y", subscriptionRoute: true),
            ModelOption(provider: "example-provider", providerName: "Example", id: "model-example-1", label: "z"),
        ])
        let fromList = ModelCatalog(list: list, current: list.current)
        #expect(fromList.latestEntries.map(\.modelID) == ["claude-opus-5-5"] && fromList.currentEntry?.isLatest == false)
        #expect(fromList.latestEntries.first?.contextWindow == 200_000)

        let options = ModelOptions(current: AgentModelRef(provider: "example-provider", id: "model-example-1"), models: [
            .init(ref: AgentModelRef(provider: "anthropic", id: "claude-opus-5-5"), label: "x", subscriptionRoute: true),
            .init(ref: AgentModelRef(provider: "anthropic", id: "claude-opus-5-1"), label: "y", subscriptionRoute: true),
            .init(ref: AgentModelRef(provider: "example-provider", id: "model-example-1"), label: "z"),
        ])
        let fromOptions = ModelCatalog(options: options)
        #expect(fromOptions.sections[0].latest.map(\.agentRef) == [AgentModelRef(provider: "anthropic", id: "claude-opus-5-5")])
        #expect(fromOptions.sections[0].previous.map(\.agentRef) == [AgentModelRef(provider: "anthropic", id: "claude-opus-5-1")])
        #expect(fromOptions.outsideCurrentLine == "현재: model-example-1")
    }

    // 같은 계열의 제공자가 여럿일 때 구역에 보일 제공자 하나.
    private static let subscription = "claude-example"
    private static let twoClaudeProviders: [ModelCatalog.Source] =
        claude("claude-sonnet-5-5", "claude-opus-5-5")
        + ["claude-sonnet-5-5", "claude-sonnet-5-5[1m]", "claude-opus-5-5", "sonnet", "opus"].map { source($0, subscription) }
        + codex("gpt-5.6-codex", "gpt-5.5-codex")

    // AC-1 개정·AC-12: 직원의 제공자와 별칭을 선택·순환에서 그대로 유지한다.
    @Test func currentAliasKeepsEmployeeProvider() throws {
        let current = ref("sonnet", Self.subscription)
        let catalog = ModelCatalog(sources: Self.twoClaudeProviders, current: current)
        let section = try #require(catalog.sections.first { $0.provider == .claude })
        #expect(section.slug == Self.subscription && section.id == Self.subscription)
        #expect(section.entries.allSatisfy { $0.ref.provider == Self.subscription })
        #expect(section.entries.map(\.modelID) == ["claude-sonnet-5-5", "claude-opus-5-5", "sonnet", "opus"])
        #expect(catalog.currentEntry?.ref == current && catalog.outsideCurrent == nil)
        #expect(catalog.currentEntry?.provider == .claude)
        #expect(catalog.currentTitle == "Sonnet")
        #expect(catalog.entry(for: ref("claude-sonnet-5-5")) == nil)
        #expect(catalog.entry(for: ref("claude-sonnet-5-5", Self.subscription)) != nil)
        var seen: Set<String> = []
        var cursor: ModelRef? = current
        for _ in 0..<10 {
            cursor = ModelCatalog(sources: Self.twoClaudeProviders, current: cursor).nextForCycle()
            if let cursor { seen.insert(cursor.provider) }
        }
        #expect(seen == [Self.subscription, "openai-codex"])
    }

    // 현재가 `anthropic`이면 그 직원은 `anthropic` 그대로.
    @Test func currentAnthropicStaysOnAnthropic() {
        let catalog = ModelCatalog(sources: Self.twoClaudeProviders, current: ref("claude-opus-5-5"))
        #expect(catalog.sections.map(\.slug) == ["anthropic", "openai-codex"])
        #expect(catalog.currentEntry?.ref == ref("claude-opus-5-5"))
    }

    // AC-1 개정: 현재 제공자가 없으면 모델 수, 그다음 목록 순서로 고른다.
    @Test func otherFamilyCurrentUsesDeterministicChoice() {
        for current in [ref("gpt-5.6-codex", "openai-codex"), nil, ref("claude-x-1-0", "claude-missing")] {
            let catalog = ModelCatalog(sources: Self.twoClaudeProviders, current: current)
            #expect(catalog.sections.map(\.slug) == [Self.subscription, "openai-codex"])
        }
        let a = [source("claude-opus-5-5"), source("claude-opus-5-5", Self.subscription)]
        #expect(ModelCatalog(sources: a, current: nil).sections.map(\.slug) == ["anthropic"])
        #expect(ModelCatalog(sources: a.reversed(), current: nil).sections.map(\.slug) == [Self.subscription])
        let next = ModelCatalog(sources: Self.twoClaudeProviders, current: ref("gpt-5.6-codex", "openai-codex")).nextForCycle()
        #expect(next?.provider == Self.subscription)
    }

    // AC-1 개정: 직원별 제공자도 같은 계열의 구역과 중립 이름을 쓴다.
    @Test func familyRuleUsesSlug() {
        for slug in ["anthropic", "claude", "claude-x", Self.subscription] {
            let catalog = ModelCatalog(sources: [source("sonnet", slug)], current: nil)
            #expect(catalog.sections.map(\.provider) == [.claude])
            #expect(ModelCatalog.providerLabel(for: slug) == "Claude")
        }
        for slug in ["openai-codex", "codex", "codex-x", "codex-example"] {
            let catalog = ModelCatalog(sources: [source("gpt-5", slug)], current: nil)
            #expect(catalog.sections.map(\.provider) == [.codex])
            #expect(ModelCatalog.providerLabel(for: slug) == "Codex")
        }
        for slug in ["openrouter", "openai", "example-provider", "claudex", "my-claude", "anthropic-x"] {
            #expect(ModelCatalog.Provider.family(of: slug) == nil)
            #expect(ModelCatalog.providerLabel(for: slug) == slug)
            let catalog = ModelCatalog(sources: [source("claude-opus-5-5", slug)], current: nil)
            #expect(catalog.isEmpty && catalog.sourceCount == 1)
        }
    }

    @Test func aliasWithoutGuessedVersion() {
        let sources = claude("sonnet", "claude-sonnet-5-5", "opus", "claude-opus-5-5")
            + [source("claude-sonnet-9-1", Self.subscription)]
        let catalog = ModelCatalog(sources: sources, current: ref("sonnet"))
        #expect(catalog.currentEntry?.displayName == "Sonnet")
        #expect(catalog.currentEntry?.subtitle == "")
        #expect(catalog.entry(for: ref("opus"))?.displayName == "Opus")
        #expect(catalog.search("Sonnet 5.5").flatMap(\.entries).map(\.modelID) == ["claude-sonnet-5-5"])
        let outside = ModelCatalog(sources: sources, current: ref("sonnet[1m]", "example-provider"))
        #expect(outside.outsideCurrentLine == "현재: Sonnet")
    }

    @Test func variantKeepsCurrentID() {
        let plain = "claude-sonnet-5-5"
        let variant = plain + "[1m]"
        for models in [claude(plain, variant), claude(variant, plain)] {
            let catalog = ModelCatalog(sources: models, current: ref(variant))
            #expect(catalog.entries.map(\.modelID) == [variant])
            #expect(catalog.currentEntry?.agentRef.id == variant)
            #expect(catalog.currentTitle == "Sonnet 5.5")
            for current in [nil, ref(plain), ref(variant, "example-provider")] {
                #expect(ModelCatalog(sources: models, current: current).entries.map(\.modelID) == [plain])
            }
        }
        let previous = ModelCatalog(sources: claude("claude-sonnet-5-6", variant, plain), current: ref(variant))
        #expect(previous.currentEntry?.modelID == variant && previous.expandedProviderForCurrent == .claude)
        #expect(ModelCatalog.subtitle(id: variant, contextWindow: 1_000_000).isEmpty)
        #expect(ModelCatalog.subtitle(id: plain, contextWindow: 1_000_000).isEmpty)
        #expect(ModelCatalog.subtitle(id: "sonnet[1m]", contextWindow: 200_000).isEmpty)
    }

    @Test func subscriptionOnly() {
        let hidden = ModelCatalog.Source(provider: "anthropic", id: "claude-opus-9-9", subscriptionRoute: false)
        let models = [hidden] + claude("claude-opus-5-10[1m]", "claude-opus-5-9") + codex("gpt-5.6")
        let catalog = ModelCatalog(sources: models, current: ref(hidden.id))
        #expect(catalog.latestEntries.map(\.modelID) == ["claude-opus-5-10[1m]", "gpt-5.6"])
        #expect(catalog.sections.first?.previous.map(\.modelID) == ["claude-opus-5-9"])
        #expect(catalog.search("9.9").isEmpty)
        #expect(catalog.nextForCycle() == ref("claude-opus-5-10[1m]"))
        #expect(catalog.outsideCurrent == ref(hidden.id))
    }

    @Test func mixedProvidersReordered() {
        let hidden = ModelCatalog.Source(provider: Self.subscription, id: "opus")
        let models = [hidden] + claude("opus") + codex("gpt-5.6")
        for sources in [models, Array(models.reversed())] {
            let catalog = ModelCatalog(sources: sources, current: ref("opus", Self.subscription))
            #expect(catalog.entries.map(\.ref) == [ref("opus"), ref("gpt-5.6", "openai-codex")])
            #expect(catalog.outsideCurrent == ref("opus", Self.subscription))
        }
    }

    @Test func noEligibleModels() {
        let current = ref("opus[1m]")
        let models = [ModelCatalog.Source(provider: current.provider, id: current.id)]
        let catalog = ModelCatalog(sources: models, current: current)
        #expect(catalog.sourceCount == 1 && catalog.isEmpty)
        #expect(catalog.search("opus").isEmpty && catalog.nextForCycle() == nil)
        #expect(catalog.outsideCurrent == current && catalog.currentTitle == "Opus")
        let restored = ModelCatalog(sources: claude(current.id), current: current)
        #expect(restored.currentEntry?.ref == current)
    }

    @Test func datedVersionsKeepNumericOrder() {
        let catalog = ModelCatalog(sources: codex("gpt-5.9-2026-04-01", "gpt-5.10-20260201", "gpt-5.10-2026-03-01"), current: nil)
        #expect(catalog.latestEntries.map(\.modelID) == ["gpt-5.10-2026-03-01"])
        #expect(catalog.latestEntries.first?.displayName == "GPT-5.10")
        #expect(catalog.latestEntries.first?.subtitle == "2026.03.01")
    }
}
