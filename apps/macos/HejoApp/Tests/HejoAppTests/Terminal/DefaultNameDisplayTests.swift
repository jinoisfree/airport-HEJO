import Foundation
import HejoCore
import Testing

@testable import HejoApp

private let configPath = "/agents/atlas/config"
private let topicSettingsPath = "/topics/topic_a/agents/atlas/settings"
private let inheritedSettings = #"{"topic_id":"topic_a","profile":"atlas","model":{"value":null,"applied":true},"reasoning":{"value":null,"applied":true},"permission":{"value":"Ask","applied":true},"updated_at":"2026-01-01T00:00:00Z"}"#

private func config(_ id: String, _ reasoning: String, profile: String = "atlas", provider: String = "anthropic") -> String {
    #"{"profile":"\#(profile)","model":{"provider":"\#(provider)","id":"\#(id)"},"reasoning":"\#(reasoning)","approvals":{"mode":"manual","timeout":60},"toolsets":[],"skills":[],"format_guide":true,"format_guide_set":false}"#
}

@MainActor
struct DefaultNameDisplayTests {
    private func scene(reasoning: String = "high", settings: String = inheritedSettings) async -> TerminalHarness {
        let h = await TerminalHarness.make {
            $0.plugin("GET", topicSettingsPath, .ok(settings))
            $0.plugin("GET", configPath, .ok(config("claude-sonnet-5-5", reasoning)))
            $0.plugin("GET", "/agents/atlas", .ok(#"{"profile":"atlas","display_name":"Atlas","role":"developer","toolsets":[],"skills":[]}"#))
        }
        await h.loadComposer()
        return h
    }

    private func notify(_ h: TerminalHarness, profile: String) {
        h.center.post(name: .hejoAgentConfigDidChange, object: nil, userInfo: [AgentConfigChangeNotice.profileKey: profile])
    }

    // AC-6·7: 팝오버는 열 때마다 독립적으로 읽고 닫으면 버린다.
    @Test func inheritedNamesAndPanelLifetime() async {
        let h = await scene(reasoning: "xhigh")
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        #expect(session.modelChip.title == "Sonnet 5.5 (기본)")
        #expect(session.reasoningChip.title == "Extra High (기본)")
        #expect(h.server.sent("GET", configPath).count == 1)
        await h.model.showAgentInfo(profile: "atlas")
        #expect(h.model.agentInfoSummary?.model == "Sonnet 5.5 (기본)")
        #expect(h.model.agentInfoSummary?.reasoning == "Extra High (기본)")
        h.model.dismissAgentInfo()
        #expect(h.model.agentInfoPanel == nil)
        h.server.plugin("GET", configPath, .error(404, code: "not_found"))
        await h.model.showAgentInfo(profile: "atlas")
        #expect(h.server.sent("GET", configPath).count == 3)
        #expect(h.model.agentInfoPanel?.phase == .loaded)
        #expect(h.model.agentInfoPanel?.profileConfig == nil)
        #expect(h.model.agentInfoSummary?.reasoning == "Hermes 기본")
        #expect(session.reasoningChip.title == "Extra High (기본)")
    }

    // AC-12: 직원 제공자의 기본 별칭을 입력창과 직원 정보에서 같은 목록으로 해석한다.
    @Test func inheritedAliasUsesEmployeeModels() async {
        let provider = "claude-example"
        let h = await TerminalHarness.make {
            $0.plugin("GET", topicSettingsPath, .ok(inheritedSettings))
            $0.plugin("GET", configPath, .ok(config("sonnet", "high", provider: provider)))
            $0.plugin("GET", "/agents/atlas", .ok(#"{"profile":"atlas","display_name":"Atlas","role":"developer","toolsets":[],"skills":[]}"#))
            $0.plugin("GET", "/models", .ok(modelsJSON(current: (provider, "sonnet"), [
                (provider, "sonnet", nil), (provider, "claude-sonnet-5-5", nil),
            ])))
        }
        defer { h.cleanup() }
        await h.loadComposer()
        let chip = ComposerPickerSession(model: h.model).modelChip
        #expect(chip.title == "Sonnet 5.5 (기본)")
        #expect(chip.glyph == .provider(.claude))
        await h.model.showAgentInfo(profile: "atlas")
        #expect(h.model.agentInfoSummary?.model == "Sonnet 5.5 (기본)")
    }

    @Test func missingConfigUsesModelListWithoutFailure() async {
        let h = await TerminalHarness.make {
            $0.plugin("GET", topicSettingsPath, .ok(inheritedSettings))
            $0.plugin("GET", configPath, .error(404, code: "not_found"))
            $0.plugin("GET", "/models", .ok(#"{"agent":"atlas","current":{"provider":"anthropic","id":"claude-sonnet-5-5"},"models":[]}"#))
        }
        defer { h.cleanup() }
        await h.loadComposer()
        let session = ComposerPickerSession(model: h.model)
        #expect(h.model.composer.failure == nil && h.model.composer.profileConfig == nil)
        #expect(session.modelChip.title == "Sonnet 5.5 (기본)")
        #expect(session.reasoningChip.title == "Hermes 기본")
    }

    // AC-11 ①·④: 같은 직원 알림의 완료까지 기다려 두 알림을 합한 요청 수를 확인한다.
    @Test func onlyMatchingNoticeReloadsBothOnce() async {
        let h = await scene()
        defer { h.cleanup() }
        let session = ComposerPickerSession(model: h.model)
        #expect(session.modelChip.title == "Sonnet 5.5 (기본)")
        #expect(session.reasoningChip.title == "High (기본)")
        h.server.plugin("GET", configPath, .ok(config("claude-opus-5-5", "xhigh")))
        notify(h, profile: "nova")
        await Task.yield()
        notify(h, profile: "atlas")
        #expect(await waitUntil { session.modelChip.title == "Opus 5.5 (기본)" })
        #expect(session.reasoningChip.title == "Extra High (기본)")
        #expect(h.model.composerModelCatalog?.current?.id == "claude-opus-5-5")
        #expect(h.server.sent("GET", configPath).count == 2)
        #expect(h.server.sent("GET", "/agents/nova/config").isEmpty)
        #expect(h.server.sent("GET", "/models").map { $0.query["agent"] } == ["atlas", "atlas"])
    }

    // AC-11 ②·⑥
    @Test func reloadRefreshesDefaultsAndRetainsCopiesOnFailure() async {
        let h = await scene()
        defer { h.cleanup() }
        h.server.plugin("GET", configPath, .ok(config("claude-opus-5-5", "none")))
        #expect(await h.model.reloadComposerModels())
        let session = ComposerPickerSession(model: h.model)
        #expect(session.modelChip.title == "Opus 5.5 (기본)")
        #expect(session.reasoningChip.title == "추론 끔 (기본)")
        h.server.plugin("PUT", topicSettingsPath, .error(500, code: "internal_error"))
        await h.model.updateSettings(SettingsUpdate(reasoning: .low))
        let before = h.model.composer
        #expect(before.failure != nil)
        h.server.plugin("GET", configPath, .error(500, code: "internal_error"))
        h.server.plugin("GET", "/models", .error(500, code: "internal_error"))
        #expect(await h.model.reloadComposerModels() == false)
        #expect(h.model.composer == before)
    }

    // AC-6·7, AC-11 ③
    @Test func topicOverridesSurviveNotice() async {
        let h = await scene(settings: Fixture.settings(model: "claude-haiku-4-5", reasoning: "Low"))
        defer { h.cleanup() }
        h.server.plugin("GET", configPath, .ok(config("claude-opus-5-5", "xhigh")))
        notify(h, profile: "atlas")
        #expect(await waitUntil { h.model.composer.profileConfig?.reasoning == "xhigh" })
        let session = ComposerPickerSession(model: h.model)
        #expect(session.modelChip.title == "Haiku 4.5")
        #expect(session.reasoningChip.title == "Low")
        #expect(h.model.composerModelCatalog?.current?.id == "claude-haiku-4-5")
        await h.model.showAgentInfo(profile: "atlas")
        #expect(h.model.agentInfoSummary?.model == "Haiku 4.5")
        #expect(h.model.agentInfoSummary?.reasoning == "Low")
    }

    // AC-11 ⑤
    @Test func lateReloadCannotReplaceNewProfile() async {
        let h = await scene()
        defer { h.cleanup() }
        let gate = h.server.gate("GET", configPath)
        let reload = Task { await h.model.reloadComposerModels() }
        #expect(await waitUntil { h.server.sent("GET", configPath).count == 2 })
        h.server.plugin("GET", "/agents/nova/config", .ok(config("claude-opus-5", "minimal", profile: "nova")))
        h.server.plugin("GET", "/models", .ok(#"{"agent":"nova","current":null,"models":[]}"#))
        h.model.composerTargetChanged(profile: "nova")
        #expect(h.model.composer.profileConfig == nil)
        #expect(await waitUntil { h.model.composer.profileConfig?.profile == "nova" })
        let nova = h.model.composer
        gate.open()
        #expect(await reload.value == false)
        #expect(h.model.composer == nova)
    }
}
