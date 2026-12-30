// 입력창의 모델·추론·허용 칩과 선택 창, 받는 직원 안내 줄 시험. 모델 이름은 모두 가상의 시험 입력이다.
// 키 조작은 선택 창 화면이 쓰는 진입점(`ComposerPickerSession.press`)을 모의 서버 하니스에 물려 넣고, 나간 `PUT`의 수를 단정한다.
import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

private let settingsPath = "/topics/topic_a/agents/atlas/settings"

/// `GET /models?agent=atlas` 응답(제공자, ID, 문맥 한도).
func modelsJSON(current: (String, String), _ models: [(String, String, Int?)], unconfirmed: Set<String> = []) -> String {
    let items = models.map { provider, id, window in
        #"{"provider":"\#(provider)","provider_name":"\#(provider)","id":"\#(id)","label":"\#(id)","context_window":\#(window.map(String.init) ?? "null"),"subscription_route":\#(!unconfirmed.contains(id))}"#
    }
    return #"{"agent":"atlas","current":{"provider":"\#(current.0)","id":"\#(current.1)"},"models":[\#(items.joined(separator: ","))]}"#
}

private let standardModels: [(String, String, Int?)] = [
    ("anthropic", "claude-opus-5-5", 200_000), ("anthropic", "claude-sonnet-5-5", nil), ("anthropic", "claude-haiku-5-5", nil),
    ("anthropic", "claude-opus-5-1", nil),
    ("openai-codex", "gpt-5.6-codex", nil), ("openai-codex", "gpt-5.5-codex", nil),
    ("example-provider", "model-example-1", nil),
]

private func settingsJSON(provider: String, model: String, reasoning: String = "High", permission: String = "Ask", permissionApplied: Bool = true) -> String {
    #"{"topic_id":"topic_a","profile":"atlas","model":{"value":{"provider":"\#(provider)","id":"\#(model)"},"applied":true},"reasoning":{"value":"\#(reasoning)","applied":true},"permission":{"value":"\#(permission)","applied":\#(permissionApplied)},"updated_at":"2026-01-01T00:00:00Z"}"#
}

/// 받은 부분 저장을 반영한 설정을 돌려주는 `PUT` 응답(허용은 Ask만 적용된다).
private func echoSettings(_ server: MockHejoServer, provider: String, model: String) {
    server.plugin("GET", settingsPath, .ok(settingsJSON(provider: provider, model: model)))
    server.plugin("PUT", settingsPath) { request in
        var provider = provider, model = model, reasoning = "High", permission = "Ask"
        if case .object(let ref)? = request.json["model"], case .string(let p)? = ref["provider"], case .string(let id)? = ref["id"] { provider = p; model = id }
        if case .string(let value)? = request.json["reasoning"] { reasoning = value }
        if case .string(let value)? = request.json["permission"] { permission = value }
        return .ok(settingsJSON(provider: provider, model: model, reasoning: reasoning, permission: permission, permissionApplied: permission == "Ask"))
    }
}

@MainActor
private func scene(
    current: (String, String) = ("anthropic", "claude-opus-5-5"), models: [(String, String, Int?)] = standardModels,
    _ extra: (MockHejoServer) -> Void = { _ in }
) async -> TerminalHarness {
    let h = await TerminalHarness.make {
        $0.plugin("GET", "/models", .ok(modelsJSON(current: current, models)))
        echoSettings($0, provider: current.0, model: current.1)
        extra($0)
    }
    await h.loadComposer()
    return h
}

/// 선택 창을 열고 다시 읽기가 끝날 때까지 기다린다.
@MainActor
private func openModelPicker(_ h: TerminalHarness, _ session: ComposerPickerSession) async {
    let before = h.server.sent("GET", "/models").count
    session.open(.model)
    let done = await waitUntil { h.server.sent("GET", "/models").count == before + 1 && !session.isReloading }
    if !done { Issue.record("선택 창을 열 때 모델 목록을 다시 읽지 않았다") }
}

/// 줄을 읽기 쉬운 글로(`[구역]`, `값`(✓), `> 이전 모델 (N)`, `현재: …`).
private func describe(_ rows: [ComposerPickerRow]) -> [String] {
    rows.map { row in
        switch row.kind {
        case .section(let title): return "[\(title)]"
        case .outsideCurrent(let line): return line
        case .notice(let text): return "! " + text
        case .option(let option): return option.title + (option.isCurrent ? " ✓" : "")
        case .previousToggle(_, let title, let expanded): return (expanded ? "v " : "> ") + title
        }
    }
}

/// `PUT`이 정확히 `count`번 나갔는지 확인한다(도착을 기다린 뒤 잠시 더 지켜 더 나가지 않음을 본다).
@MainActor
private func expectPuts(_ h: TerminalHarness, _ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async -> [MockRequest] {
    _ = await waitUntil(timeout: .seconds(5)) { h.server.sent("PUT", settingsPath).count >= count }
    try? await Task.sleep(for: .milliseconds(150))
    let puts = h.server.sent("PUT", settingsPath)
    #expect(puts.count == count, "PUT \(puts.count)번", sourceLocation: sourceLocation)
    return puts
}

@Suite @MainActor struct ComposerPickerTests {
    @Test func repeatedChipReadsReuseCatalog() async throws {
        let h = await scene()
        defer { h.model.shutdown(); h.cleanup() }
        let first = try #require(h.model.composerModelCatalog)
        #expect(!first.sections.isEmpty)
        // 두 계산 결과를 동시에 살려 둬서 할당 주소 재사용과 배열 공유를 구분한다.
        first.sections.withUnsafeBufferPointer { original in
            let next = h.model.composerModelCatalog
            let shared = next?.sections.withUnsafeBufferPointer { $0.baseAddress == original.baseAddress }
            #expect(shared == true)
        }
    }

    // 별칭에는 버전을 추정해 붙이지 않고, 두 선택 모두 원본 ID를 보낸다.
    @Test func aliasAndVersionSendOriginalIDs() async {
        let provider = "anthropic"
        let version = "claude-sonnet-5-5"
        let h = await scene(current: (provider, "sonnet"), models: [
            (provider, "sonnet", 200_000), (provider, version, nil),
        ])
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        #expect(session.modelChip.title == "Sonnet")
        #expect(describe(session.rows) == ["[Claude]", "Sonnet ✓", "Sonnet 5.5"])
        #expect(session.rows.compactMap(\.option).map(\.subtitle) == ["200K", ""])
        session.press(.down)
        session.press(.select)
        let first = await expectPuts(h, 1)
        #expect(first.first?.json == ["model": .object(["provider": .string(provider), "id": .string(version)])])
        #expect(await waitUntil { h.model.composer.settings?.model.value?.id == version })
        await openModelPicker(h, session)
        session.press(.up)
        session.press(.select)
        let both = await expectPuts(h, 2)
        #expect(both.last?.json == ["model": .object(["provider": .string(provider), "id": .string("sonnet")])])
    }

    // MARK: 줄 구성(AC-05)

    // 구역(Claude → Codex, 흐린 이름)·현재 모델 체크·접힌 `이전 모델 (N)`. 두 제공자 밖 모델은 없다. 누르면 그 자리에서 펼쳐지고 PUT은 없다.
    @Test func p_modelPickerRowsHaveSectionsCheckAndCollapsedPrevious() async throws {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        #expect(session.openKind == .model)
        #expect(describe(session.rows) == [
            "[Claude]", "Opus 5.5 ✓", "Sonnet 5.5", "Haiku 5.5", "> 이전 모델 (1)",
            "[Codex]", "GPT-5.6 Codex", "> 이전 모델 (1)",
        ])
        let opus = try #require(session.rows.compactMap(\.option).first)
        // AC-3: 보조 글에서 ID를 빼고, 보조 글이 없으면 제목만 읽는다.
        #expect(opus.glyph == .provider(.claude) && opus.subtitle == "200K")
        #expect(opus.accessibilityLabel == "Opus 5.5, 200K")
        let sonnet = try #require(session.rows.compactMap(\.option).first { $0.title == "Sonnet 5.5" })
        #expect(sonnet.subtitle.isEmpty && sonnet.accessibilityLabel == "Sonnet 5.5")
        #expect(session.rows.compactMap(\.option).last?.glyph == .provider(.codex))
        #expect(session.rows.filter { !$0.isFocusable }.allSatisfy { if case .section = $0.kind { true } else { false } })
        #expect(session.highlightedRowID == "model:anthropic/claude-opus-5-5")   // 열면 현재 모델 줄이 강조된다

        let toggle = try #require(session.rows.first { $0.id == "previous:anthropic" })
        session.activate(toggle)
        #expect(describe(session.rows) == [
            "[Claude]", "Opus 5.5 ✓", "Sonnet 5.5", "Haiku 5.5", "v 이전 모델 (1)", "Opus 5.1",
            "[Codex]", "GPT-5.6 Codex", "> 이전 모델 (1)",
        ])
        #expect(session.openKind == .model)
        _ = await expectPuts(h, 0)
    }

    // 현재 모델이 이전 모델이면 그 구역은 펼친 채로 열리고 그 줄에 체크·강조가 있다.
    @Test func p_currentPreviousModelOpensItsSectionExpanded() async {
        let h = await scene(current: ("anthropic", "claude-opus-5-1"))
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        #expect(session.modelChip.title == "Opus 5.1")
        await openModelPicker(h, session)
        #expect(session.expanded == [.claude])
        #expect(describe(session.rows) == [
            "[Claude]", "Opus 5.5", "Sonnet 5.5", "Haiku 5.5", "v 이전 모델 (1)", "Opus 5.1 ✓",
            "[Codex]", "GPT-5.6 Codex", "> 이전 모델 (1)",
        ])
        #expect(session.highlightedRowID == "model:anthropic/claude-opus-5-1")
    }

    // 두 제공자 밖의 현재 모델: 칩은 ID 그대로, 선택 창 맨 위에 고를 수 없는 `현재: <ID>` 줄(AC-09).
    @Test func p_outsideCurrentModelShowsUnselectableLine() async throws {
        let h = await scene(current: ("example-provider", "model-example-1"))
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        #expect(session.modelChip.title == "model-example-1" && session.modelChip.glyph == .otherModel)
        await openModelPicker(h, session)
        let first = try #require(session.rows.first)
        #expect(first.kind == .outsideCurrent("현재: model-example-1") && !first.isFocusable)
        #expect(!describe(session.rows).contains { $0.contains("model-example") && !$0.hasPrefix("현재:") })
        session.press(.up)
        #expect(session.highlightedRowID == "model:anthropic/claude-opus-5-5")   // 고를 수 없는 줄로는 가지 않는다
    }

    // AC-4
    @Test func p_outsideCurrentUsesDisplayName() async {
        let h = await scene(current: ("example-provider", "claude-sonnet-5-5"))
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        #expect(session.modelChip.title == "Sonnet 5.5")
        await openModelPicker(h, session)
        #expect(session.rows.first?.kind == .outsideCurrent("현재: Sonnet 5.5"))
    }

    // MARK: 검색(AC-05)

    // 검색어는 표시 이름과 ID에 대소문자 없이 걸리고, 이전 모델도 결과에 나온다. 결과가 없으면 `맞는 모델이 없습니다`.
    @Test func p_searchMatchesNameAndIDCaseInsensitivelyIncludingPrevious() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        session.query = "SONNET"
        #expect(describe(session.rows) == ["[Claude]", "Sonnet 5.5"])
        for query in ["claude-sonnet-5-5", "5-5", "5.5"] {
            session.query = query
            #expect(describe(session.rows).contains("Sonnet 5.5"))
        }
        session.query = "Opus 5"
        #expect(describe(session.rows) == ["[Claude]", "Opus 5.5 ✓", "Opus 5.1"])        // 이전 모델이 접힌 줄 없이 나온다
        session.query = "CLAUDE-HAIKU"
        #expect(describe(session.rows) == ["[Claude]", "Haiku 5.5"])                      // ID로 걸림
        session.query = "gpt-5.5"
        #expect(describe(session.rows) == ["[Codex]", "GPT-5.5 Codex"])
        session.query = "model-example"
        #expect(describe(session.rows) == ["! 맞는 모델이 없습니다"])                     // 제외 제공자는 검색에도 없다
        session.query = "zzz"
        #expect(describe(session.rows) == ["! " + ComposerPickerRows.noMatch] && ComposerPickerRows.noMatch == "맞는 모델이 없습니다")
        session.press(.select)                                                             // 결과가 없을 때 Return은 아무것도 보내지 않는다
        #expect(session.openKind == .model)
        _ = await expectPuts(h, 0)
        #expect(ComposerPickerRows.searchPlaceholder == "모델 검색…")
    }

    // MARK: 다시 읽기(AC-07)

    // 현재 제공자가 아닌 제공자의 구독 판정이 거짓이면 숨고, 다시 열 때 참으로 바뀌면 나타난다. 현재 모델의 원본 ID(`[1m]`)는 그대로다.
    // (현재 제공자 모델은 판정과 무관하게 보이므로 숨는 쪽은 다른 제공자로 둔다.)
    @Test func subscriptionRecoversOnReopenKeepingOriginalID() async throws {
        let id = "claude-sonnet-5-5[1m]"
        let current = ("anthropic", id)
        let models: [(String, String, Int?)] = [("openai-codex", "gpt-5.6-codex", nil)]
        let h = await scene(current: current, models: models) {
            $0.plugin("GET", "/models", .ok(modelsJSON(current: current, models, unconfirmed: ["gpt-5.6-codex"])))
        }
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        #expect(describe(session.rows) == ["현재: Sonnet 5.5", "! 구독 로그인을 확인할 수 없어요.\n모델 선택 창을 다시 열면 목록을 갱신해요."])
        #expect(session.highlightedRowID == nil)
        #expect(session.modelChip.title == "Sonnet 5.5")
        #expect(session.catalog?.current?.id == id)
        session.press(.select)
        #expect(session.openKind == .model)
        session.close()
        await h.model.perform(.cycleModel)
        h.server.plugin("GET", "/models", .ok(modelsJSON(current: current, models)))
        await openModelPicker(h, session)
        #expect(describe(session.rows) == ["현재: Sonnet 5.5", "[Codex]", "GPT-5.6 Codex"])
        let option = try #require(session.rows.compactMap(\.option).first)
        #expect(option.accessibilityLabel == "GPT-5.6 Codex")
        #expect(option.choice == .model(ModelRef(provider: "openai-codex", id: "gpt-5.6-codex")))
        #expect(session.modelChip.title == "Sonnet 5.5")
        #expect(h.model.composer.settings?.model.value?.id == id)
        _ = await expectPuts(h, 0)
    }

    // 구독이 확인된 주제 지정 모델은 다른 계열로 바꾼 뒤에도 그대로 다시 고른다.
    @Test(arguments: [false, true])
    func switchBackToConfirmedTopicModel(fromCodex: Bool) async throws {
        let claude = ("anthropic", "claude-sonnet-5-5")
        let codex = ("openai-codex", "gpt-5.6-codex")
        let (start, other) = fromCodex ? (codex, claude) : (claude, codex)
        let h = await scene(current: other) {
            $0.plugin("GET", settingsPath, .ok(settingsJSON(provider: start.0, model: start.1)))
        }
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        for target in [other, start] {
            await openModelPicker(h, session)
            #expect(session.catalog?.sections.map(\.title) == ["Claude", "Codex"])
            let row = try #require(session.rows.first { $0.id == "model:\(target.0)/\(target.1)" })
            session.activate(row)
            #expect(await waitUntil { h.model.composer.settings?.model.value?.id == target.1 })
        }
        let puts = await expectPuts(h, 2)
        #expect(puts.last?.json == ["model": .object(["provider": .string(start.0), "id": .string(start.1)])])
    }

    // 직원 기본 제공자가 전환 뒤 추천에서 빠져도 주제 지정만 해제해 돌아갈 수 있다.
    @Test(arguments: [false, true], [false, true])
    func returnToUnconfirmedDefaultAfterProviderSwitch(fromCodex: Bool, hasConfig: Bool) async throws {
        let claude = ("anthropic", "claude-sonnet-5-5")
        let codex = ("openai-codex", "gpt-5.6-codex")
        let (base, other) = fromCodex ? (codex, claude) : (claude, codex)
        let models: [(String, String, Int?)] = [(claude.0, claude.1, nil), (codex.0, codex.1, nil)]
        let inherited = #"{"topic_id":"topic_a","profile":"atlas","model":{"value":null,"applied":true},"reasoning":{"value":"High","applied":true},"permission":{"value":"Ask","applied":true},"updated_at":"2026-01-01T00:00:00Z"}"#
        let h = await scene(current: base, models: models) {
            $0.plugin("GET", settingsPath, .ok(inherited))
            if hasConfig {
                $0.plugin("GET", "/agents/atlas/config", .ok(#"{"profile":"atlas","model":{"provider":"\#(base.0)","id":"\#(base.1)"},"reasoning":"high","approvals":{"mode":"manual","timeout":60},"toolsets":[],"skills":[],"format_guide":true,"format_guide_set":false}"#))
            }
            $0.plugin("GET", "/models", .ok(modelsJSON(current: hasConfig ? other : base, models, unconfirmed: [base.1])))
        }
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        #expect(h.model.composer.profileConfig?.model?.id == (hasConfig ? base.1 : nil))
        #expect(session.catalog?.sections.map(\.title) == ["Claude", "Codex"])
        let pick = try #require(session.rows.first { $0.id == "model:\(other.0)/\(other.1)" })
        session.activate(pick)
        #expect(await waitUntil { h.model.composer.settings?.model.value?.id == other.1 })

        await openModelPicker(h, session)
        #expect(session.catalog?.sections.map(\.slug) == [other.0])
        session.query = base.1
        #expect(describe(session.rows) == ["! 맞는 모델이 없습니다"])
        session.query = ""
        let reset = try #require(session.rows.first { $0.option?.title == "직원 기본값으로" })
        #expect(reset.option?.subtitle == "")
        h.server.plugin("PUT", settingsPath, .ok(inherited))
        session.activate(reset)
        let puts = await expectPuts(h, 2)
        #expect(puts.last?.json == ["model": .null])
        #expect(await waitUntil { h.model.composer.settings?.model.value == nil })
        await openModelPicker(h, session)
        #expect(session.catalog?.current?.id == base.1)
        #expect(session.catalog?.sections.map(\.title) == ["Claude", "Codex"])
        #expect(!session.rows.contains { $0.id == reset.id })
    }

    @Test func resetWhenNoModelSectionIsVisible() async throws {
        let h = await scene(current: ("openai-codex", "gpt-5.6-codex"), models: []) {
            $0.plugin("GET", "/models", .ok(modelsJSON(current: ("anthropic", "sonnet"), [])))
        }
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        #expect(session.catalog?.sections.isEmpty == true)
        #expect(describe(session.rows).contains("! " + ComposerPickerRows.noSubscription))
        let reset = try #require(session.rows.first { $0.option?.title == "직원 기본값으로" })
        session.activate(reset)
        let puts = await expectPuts(h, 1)
        #expect(puts.first?.json == ["model": .null])
    }

    // 다른 제공자(Codex)의 거짓 모델은 줄·검색·⌘/ 순환에서 빠진다.
    @Test func filteredSearchAndCycle() async {
        let current = ("anthropic", "claude-haiku-5-5")
        let h = await scene(current: current) {
            $0.plugin("GET", "/models", .ok(modelsJSON(current: current, standardModels,
                unconfirmed: ["gpt-5.6-codex", "gpt-5.5-codex"])))
        }
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        #expect(!describe(session.rows).contains("[Codex]"))
        #expect(!session.rows.contains { $0.id == "previous:openai-codex" })
        for query in ["GPT", "gpt-5.5-codex"] {
            session.query = query
            #expect(describe(session.rows) == ["! 맞는 모델이 없습니다"])
        }
        session.close()
        await h.model.perform(.cycleModel)                                   // Haiku 5.5 다음은 숨은 Codex가 아니라 처음(Opus 5.5)
        let puts = await expectPuts(h, 1)
        #expect(puts.first?.json == ["model": .object(["provider": .string("anthropic"), "id": .string("claude-opus-5-5")])])
    }

    // 현재 모델의 제공자가 거짓(API 키 로그인과 근거 부족은 같은 입력)이어도 그 구역이 나오고, 그 구역의 다른 모델을 고르면 PUT 한 번.
    // 현재 제공자가 아닌 Codex의 거짓 모델은 숨는다.
    @Test func unconfirmedCurrentProviderSectionIsSelectable() async {
        let current = ("anthropic", "claude-opus-5-5")
        let h = await scene(current: current) {
            $0.plugin("GET", "/models", .ok(modelsJSON(current: current, standardModels,
                unconfirmed: Set(standardModels.map(\.1)))))
        }
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        #expect(describe(session.rows) == ["[Claude]", "Opus 5.5 ✓", "Sonnet 5.5", "Haiku 5.5", "> 이전 모델 (1)"])
        #expect(session.highlightedRowID == "model:anthropic/claude-opus-5-5")
        session.press(.down)
        #expect(session.press(.select))
        #expect(session.openKind == nil)
        let puts = await expectPuts(h, 1)
        #expect(puts.first?.json == ["model": .object(["provider": .string("anthropic"), "id": .string("claude-sonnet-5-5")])])
    }

    // 열 때마다 다시 읽는다. 읽는 동안은 앞 목록, 새 목록이 오면 최신·이전을 다시 계산하고, 실패하면 앞 목록을 둔 채 한 줄로 알린다.
    @Test func p_openReloadsModelsKeepsPreviousListWhileLoadingAndOnFailure() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        let initial = h.server.sent("GET", "/models").count
        await openModelPicker(h, session)                                    // 열 때 요청 한 번(openModelPicker가 +1을 단정)
        session.press(.escape)
        await openModelPicker(h, session)
        #expect(h.server.sent("GET", "/models").count == initial + 2)
        session.close()
        session.open(.reasoning)                                             // 추론·허용 창은 다시 읽지 않는다
        session.close()
        #expect(h.server.sent("GET", "/models").count == initial + 2)

        // Hermes 목록이 바뀜: 새 모델이 최신으로 올라가고 앞 최신은 이전으로 내려간다. 응답 전에는 앞 목록이 보인다.
        let gate = h.server.gate("GET", "/models")
        h.server.plugin("GET", "/models", .ok(modelsJSON(current: ("anthropic", "claude-opus-5-5"), [
            ("anthropic", "claude-opus-5-6", nil), ("anthropic", "claude-opus-5-5", nil), ("openai-codex", "gpt-5.6-codex", nil),
        ])))
        session.open(.model)
        #expect(await waitUntil { h.server.sent("GET", "/models").count == initial + 3 })
        #expect(session.isReloading)
        #expect(describe(session.rows).first == "[Claude]" && describe(session.rows).contains("Sonnet 5.5"))
        #expect(session.modelChip.title == "Opus 5.5")
        gate.open()
        #expect(await waitUntil { !session.isReloading })
        #expect(h.server.sent("GET", "/models").count == initial + 3)
        #expect(describe(session.rows) == ["[Claude]", "Opus 5.6", "v 이전 모델 (1)", "Opus 5.5 ✓", "[Codex]", "GPT-5.6 Codex"])   // 현재가 이전으로 내려가 펼쳐진다
        #expect(session.reloadFailure == nil)
        // 목록 출처가 하나다: 입력창 모델의 목록과 ⌘/ 대상도 새 목록을 따른다.
        #expect(h.model.composerModelCatalog?.latestEntries.map(\.modelID) == ["claude-opus-5-6", "gpt-5.6-codex"])
        session.close()
        await h.model.perform(.cycleModel)                                   // 현재(이전 모델) → 첫 최신 모델
        let puts = await expectPuts(h, 1)
        #expect(puts.first?.json == ["model": .object(["provider": .string("anthropic"), "id": .string("claude-opus-5-6")])])

        // 실패: 앞 목록(방금 읽은 것)을 그대로 두고 한 줄 안내. 입력창의 실패 글은 건드리지 않는다.
        let failureBefore = h.model.composer.failure
        h.server.plugin("GET", "/models", .error(500, code: "hermes_unavailable"))
        await openModelPicker(h, session)
        #expect(describe(session.rows) == ["[Claude]", "Opus 5.6 ✓", "> 이전 모델 (1)", "[Codex]", "GPT-5.6 Codex"])
        #expect(session.reloadFailure == ComposerPickerSession.reloadFailureText)
        #expect(h.model.composerModelCatalog?.latestEntries.map(\.modelID) == ["claude-opus-5-6", "gpt-5.6-codex"])
        #expect(h.model.composer.failure == failureBefore)
        _ = await expectPuts(h, 1)
    }

    // MARK: 키 조작(AC-05·06)

    // ↓ 두 번 뒤 Return → 강조된 줄의 모델로 PUT 정확히 한 번, 창이 닫힌다.
    @Test func p_arrowDownTwiceThenReturnPutsHighlightedModelOnce() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        #expect(session.press(.down) && session.press(.down))
        #expect(session.highlightedRowID == "model:anthropic/claude-haiku-5-5")
        #expect(session.press(.select))
        #expect(session.openKind == nil)
        let puts = await expectPuts(h, 1)
        #expect(puts.first?.json == ["model": .object(["provider": .string("anthropic"), "id": .string("claude-haiku-5-5")])])
        #expect(await waitUntil { h.model.composer.settings?.model.value?.id == "claude-haiku-5-5" })
        #expect(session.modelChip.title == "Haiku 5.5")
        #expect(!session.press(.select))                                     // 닫힌 뒤의 키는 아무것도 하지 않는다
        _ = await expectPuts(h, 1)
    }

    // ↑는 첫 줄에서 멈춘다(돌지 않는다). ↓는 끝 줄에서 멈춘다.
    @Test func p_arrowUpStopsAtFirstRow() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        session.press(.down)
        for _ in 0..<4 { session.press(.up) }
        #expect(session.highlightedRowID == "model:anthropic/claude-opus-5-5")
        for _ in 0..<20 { session.press(.down) }
        #expect(session.highlightedRowID == "previous:openai-codex")
        _ = await expectPuts(h, 0)
    }

    // Esc → PUT 0번, 창이 닫힌다.
    @Test func p_escapeClosesWithoutSending() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        session.press(.down)
        #expect(session.press(.escape))
        #expect(session.openKind == nil)
        _ = await expectPuts(h, 0)
    }

    // `이전 모델 (N)` 줄에서 Return → 펼쳐지기만 하고 PUT 0번, 창은 열린 채.
    @Test func p_returnOnPreviousToggleOnlyExpands() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        for _ in 0..<3 { session.press(.down) }
        #expect(session.highlightedRowID == "previous:anthropic")
        session.press(.select)
        #expect(session.openKind == .model && session.expanded == [.claude])
        #expect(describe(session.rows).contains("Opus 5.1"))
        _ = await expectPuts(h, 0)
        session.press(.down)                                                 // 펼친 이전 모델로 내려가 고르면 그 값이 한 번 나간다
        session.press(.select)
        let puts = await expectPuts(h, 1)
        #expect(puts.first?.json == ["model": .object(["provider": .string("anthropic"), "id": .string("claude-opus-5-1")])])
    }

    // 추론·허용 선택 창: 검색 칸 없이 같은 모양. Return 한 번에 그 값의 PUT 한 번.
    @Test func p_reasoningAndPermissionPickersPutOnceOnReturn() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        session.open(.reasoning)
        #expect(describe(session.rows) == ["[추론 능력 · ⌘⇧/]", "Low", "Medium", "High ✓", "Max"])
        #expect(session.rows.compactMap(\.option).allSatisfy { $0.glyph == .reasoning })
        #expect(session.highlightedRowID == "reasoning:High")
        session.press(.down)
        session.press(.select)
        #expect(session.openKind == nil)
        var puts = await expectPuts(h, 1)
        #expect(puts.last?.json == ["reasoning": .string("Max")])
        #expect(h.server.sent("GET", "/models").count == 1)                  // 추론 창은 모델 목록을 다시 읽지 않는다

        session.open(.permission)
        #expect(describe(session.rows) == ["[허용 정도 · ⇧Tab]", "Ask ✓", "Accept edits", "Plan", "Bypass"])
        #expect(session.rows.compactMap(\.option).map(\.glyph) == PermissionMode.allCases.map { .permission($0) })
        session.press(.down)
        session.press(.select)
        puts = await expectPuts(h, 2)
        #expect(puts.last?.json == ["permission": .string("Accept edits")])

        session.open(.permission)
        session.press(.escape)
        _ = await expectPuts(h, 2)
    }

    // MARK: 칩(AC-04·06)

    // 칩 글자·기호 종류·도움말·손쉬운 사용 이름.
    @Test func p_chipsShowGlyphValueAndKeepHelpAndAccessibilityNames() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        #expect(session.modelChip == ComposerChip(glyph: .provider(.claude), title: "Opus 5.5", help: "AI 모델 (⌘/ 로 순환)"))
        #expect(session.modelChip.accessibilityLabel == "Opus 5.5")
        #expect(session.reasoningChip == ComposerChip(glyph: .reasoning, title: "High", help: "추론 능력 (⌘⇧/ 로 순환)"))
        #expect(session.permissionChip == ComposerChip(glyph: .permission(.ask), title: "Ask", help: "허용 정도 (⇧Tab 으로 순환)"))
        #expect(ComposerGlyph.reasoning.systemImage == "brain")
        #expect(ComposerGlyph.permission(.ask).systemImage == "checkmark.shield")
        #expect(ComposerGlyph.permission(.acceptEdits).systemImage == "shield" && ComposerGlyph.permission(.plan).systemImage == "shield")
        #expect(ComposerGlyph.permission(.bypass).systemImage == "shield.slash")
        // 제공자 기호는 코드로 그린다(시스템 기호·그림 파일 없음).
        #expect(ComposerGlyph.provider(.claude).systemImage == nil && ComposerGlyph.provider(.codex).systemImage == nil)
        let rect = CGRect(x: 0, y: 0, width: 13, height: 13)
        #expect(!ClaudeAsteriskShape().path(in: rect).isEmpty && !CodexPromptShape().path(in: rect).isEmpty)

        let codex = await scene(current: ("openai-codex", "gpt-5.6-codex"))
        defer { codex.cleanup() }
        let codexChip = ComposerPickerSession(model: codex.model).modelChip
        #expect(codexChip.glyph == .provider(.codex) && codexChip.title == "GPT-5.6 Codex")
    }

    // 옛 시스템 메뉴와 입력창 `.onDrop`이 남아 있지 않고, 제공자 기호는 그림 파일이 아니다.
    @Test func p_oldMenusAndComposerDropAreGone() throws {
        let composer = try SourceFiles.terminalView("ComposerView.swift")
        for gone in ["Menu {", "modelMenu", "effortMenu", "permissionMenu", ".onDrop", "sparkles", "dropFiles"] {
            #expect(!composer.contains(gone), "ComposerView에 \(gone)이 남아 있다")
        }
        #expect(composer.contains(".buttonStyle(.hejo)"))
        #expect(try SourceFiles.terminalView("ComposerPickers.swift").contains(".buttonStyle(.hejo(.row))"))
        let glyphs = try SourceFiles.terminalView("ProviderGlyph.swift")
        #expect(!glyphs.contains("Image(\"") && !glyphs.contains("NSImage(named"))
    }

    // MARK: 유지(AC-11)

    // 선택 창으로 고른 값이 `applied == false`로 돌아오면 칩에 미적용 표시, 진행 중에 고르면 다음 턴 안내.
    @Test func p_unappliedMarkAndNextTurnNoticeAfterPicking() async {
        let h = await scene { runningScene($0) }
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        #expect(h.model.isRunning && ComposerView.nextTurnNotice(h.model) == nil)
        session.open(.permission)
        session.press(.down)                       // Accept edits
        session.press(.select)
        _ = await expectPuts(h, 1)
        #expect(await waitUntil { h.model.composer.settings?.permission.applied == false })
        #expect(session.permissionChip.title == "Accept edits (미적용)" && session.permissionChip.glyph == .permission(.acceptEdits))
        #expect(ComposerView.nextTurnNotice(h.model) == "다음 답부터 적용돼요")
    }

    // MARK: 받는 직원 줄(REQ-17 AC-01)

    // 보낼 수 있으면(마지막으로 답함·멘션·담당) 줄이 없고, 멤버가 아님·받는 직원 없음일 때만 붉은 안내를 지금 문구로.
    @Test func r_recipientLineOnlyWhenSendingIsImpossible() {
        let atlas = Member(profile: "atlas", displayName: "Atlas", role: "developer", status: .standby, joinedAt: "2026-01-01T00:00:00Z")
        for sendable in [RecipientDisplay.lastResponder(atlas), .mentioned([atlas]), .lead(atlas)] {
            #expect(ComposerView.recipientNoticeText(sendable) == nil)
        }
        #expect(ComposerView.recipientNoticeText(.unknownMention(["ghost"])) == "멤버가 아님")
        #expect(ComposerView.recipientNoticeText(.none) == "받는 직원 없음")
        // 손쉬운 사용 이름과 자리표시 문구는 그대로다.
        #expect(ComposerView.recipientAccessibilityLabel(.lastResponder(atlas)) == "받는 직원 Atlas, 마지막으로 답함")
        #expect(ComposerView.recipientAccessibilityLabel(.none) == "받는 직원 , 받는 직원 없음")
        #expect(RecipientDisplay.lastResponder(atlas).placeholder == "Atlas에게 메시지 · @직원, /commands, /skills")
    }

    // 실제 입력창을 그려 보면 보낼 수 있을 때가 안내 줄 한 줄만큼 낮다. 소스는 자리표시 문구와 손쉬운 사용 이름을 그대로 쓴다.
    @Test func r_composerIsShorterWithoutRecipientLine() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        await h.loadComposer()
        let topic = try #require(h.model.selectedTopic)
        h.model.setDraftText("안녕")
        #expect(h.model.composerRecipient.canSend)
        let sendable = ViewProbe.fittingHeight(of: ComposerView(model: h.model, topic: topic), width: 448)
        h.model.setDraftText("@ghost 안녕")
        #expect(!h.model.composerRecipient.canSend)
        let blocked = ViewProbe.fittingHeight(of: ComposerView(model: h.model, topic: topic), width: 448)
        #expect(blocked - sendable >= 12, "안내 줄 높이만큼 차이가 나야 한다: \(sendable) → \(blocked)")

        let source = try SourceFiles.terminalView("ComposerView.swift")
        #expect(source.contains("recipient.placeholder"))
        #expect(source.contains(".accessibilityLabel(Self.recipientAccessibilityLabel(recipient))"))
        #expect(source.contains("DeliveryStatusText.lines"))   // 전달 상태 줄은 그대로
    }
}

// MARK: 실제 창의 키 경로

/// 선택 창 화면(`ComposerPickerView`)을 실제 키 창에 올리고 keyDown을 그 창에 넣는다.
/// 화면의 키 처리가 `ComposerPickerSession.press`에 닿는지(검색 칸에 초점이 있을 때 포함) 확인한다.
/// 다른 시험의 창이 동시에 떠 있어도 흔들리지 않게 키마다 이 창을 키 창으로 되돌리고 이 창에 직접 보낸다.
@MainActor
private final class PickerWindowRig {
    let window: NSWindow

    init(session: ComposerPickerSession, kind: ComposerPickerKind) {
        NSApplication.shared.finishLaunching()
        window = TerminalPanel(
            contentRect: NSRect(x: 140, y: 140, width: 320, height: 420), styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // 실제 마우스 포인터가 이 창 위에 있으면 줄의 hover가 강조 줄을 바꿔 키 입력 시험이 흔들린다. 키 입력만 받게 한다.
        window.ignoresMouseEvents = true
        let hosting = NSHostingView(rootView: ComposerPickerView(session: session, kind: kind, palette: TerminalPalette.make(isDark: true)))
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 420)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        spin(0.3)
    }

    enum Key {
        case down, up, select, escape
        var code: UInt16 { switch self { case .down: 125; case .up: 126; case .select: 36; case .escape: 53 } }
        var characters: String {
            switch self {
            case .down: return String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
            case .up: return String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
            case .select: return "\r"
            case .escape: return "\u{1b}"
            }
        }
    }

    func key(_ key: Key) {
        if !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
            spin(0.1)
        }
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters,
            isARepeat: false, keyCode: key.code)!
        window.sendEvent(event)
        spin(0.08)
    }

    func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
    }

    func tearDown() {
        window.orderOut(nil)
        window.close()
    }
}

@Suite(.serialized, .oneWindow) @MainActor struct ComposerPickerWindowTests {
    // 모델 선택 창(검색 칸에 초점): ↓ 두 번 → Return → 그 모델의 PUT 한 번. 검색 칸에 글이 들어가면 결과가 걸러진다.
    @Test func w_modelPickerKeysInRealWindowReachSession() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        await openModelPicker(h, session)
        let rig = PickerWindowRig(session: session, kind: .model)
        defer { rig.tearDown() }
        rig.key(.down)
        rig.key(.down)
        #expect(session.highlightedRowID == "model:anthropic/claude-haiku-5-5")
        rig.key(.up)
        rig.key(.up)
        rig.key(.up)
        #expect(session.highlightedRowID == "model:anthropic/claude-opus-5-5")
        rig.key(.down)
        rig.key(.select)
        #expect(session.openKind == nil)
        let puts = await expectPuts(h, 1)
        #expect(puts.first?.json == ["model": .object(["provider": .string("anthropic"), "id": .string("claude-sonnet-5-5")])])
    }

    // 추론 선택 창(검색 칸 없음): Esc → PUT 0번, 닫힘. 다시 열고 ↓ Return → PUT 한 번.
    @Test func w_reasoningPickerKeysInRealWindowReachSession() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        session.open(.reasoning)
        let rig = PickerWindowRig(session: session, kind: .reasoning)
        defer { rig.tearDown() }
        rig.key(.escape)
        #expect(session.openKind == nil)
        _ = await expectPuts(h, 0)
        session.open(.reasoning)
        rig.spin(0.1)
        rig.key(.down)
        rig.key(.select)
        let puts = await expectPuts(h, 1)
        #expect(puts.first?.json == ["reasoning": .string("Max")])
    }
}
