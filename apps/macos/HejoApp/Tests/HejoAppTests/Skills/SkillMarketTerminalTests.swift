// 스킬 장터와 터미널의 연결: 열기·닫기, 새 대화 카드 채우기, 쓰던 글 지키기(REQ-SM-01·07). 가짜 서버만 쓴다.
import HejoCore
import Testing

@testable import HejoApp

@MainActor
@Suite("스킬 장터 · 터미널 연결")
struct SkillMarketTerminalTests {
    private func scene() async throws -> (TerminalHarness, SkillMarketModel) {
        let harness = await TerminalHarness.make()
        harness.model.openSkillMarket()
        return (harness, try #require(harness.model.skillMarket))
    }

    @Test("장터를 다시 열어도 상태는 하나이고, 다른 화면으로 가면 닫힌다")
    func openAndClose() async throws {
        let (h, market) = try await scene()
        defer { h.cleanup() }
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        let navigation = h.model.navigation
        navigation.context = context
        #expect(navigation.showingSkillMarket)
        navigation.showChat()
        #expect(!navigation.showingSkillMarket)
        h.model.openSkillMarket()
        #expect(navigation.showingSkillMarket && h.model.skillMarket === market)
        h.model.openHeadMemory()
        #expect(!navigation.showingSkillMarket && navigation.showingSettings)
        #expect(context.navigation.selected == .headMemory)
    }

    @Test("그 직원이 있는 프로젝트의 새 대화 카드에 글을 채우고 보내지 않는다")
    func fillsTheNewTopicCard() async throws {
        let (h, market) = try await scene()
        defer { h.cleanup() }
        guard case .opened = market.host.openNewTopic("atlas", "@atlas 회의 내용 정리해 줘", false) else {
            Issue.record("새 대화 카드가 열리지 않음")
            return
        }
        #expect(!h.model.navigation.showingSkillMarket)
        #expect(h.model.overlay == .newTopic)
        #expect(h.model.topicStart?.text == "@atlas 회의 내용 정리해 줘")
        #expect(!h.server.writes.contains { $0.pluginPath.hasSuffix("/topics/start") || $0.pluginPath.hasSuffix("/messages") })
    }

    @Test("새 대화 카드에 쓰던 글이 있으면 덮지 않고, 허락한 뒤에만 바꾼다")
    func keepsTheDraft() async throws {
        let (h, market) = try await scene()
        defer { h.cleanup() }
        await h.model.perform(.showOverlay(.newTopic))
        await h.model.perform(.setTopicStartText("쓰던 글"))
        guard case .hasDraft = market.host.openNewTopic("atlas", "@atlas 새 글", false) else {
            Issue.record("쓰던 글을 알리지 않음")
            return
        }
        #expect(h.model.topicStart?.text == "쓰던 글")
        guard case .opened = market.host.openNewTopic("atlas", "@atlas 새 글", true) else {
            Issue.record("허락한 뒤에도 열리지 않음")
            return
        }
        #expect(h.model.topicStart?.text == "@atlas 새 글")
    }

    @Test("어느 프로젝트에도 없는 직원이면 알리고 화면을 옮기지 않는다")
    func noProject() async throws {
        let (h, market) = try await scene()
        defer { h.cleanup() }
        guard case .noProject = market.host.openNewTopic("nobody", "@nobody 안녕", false) else {
            Issue.record("프로젝트가 없다고 알리지 않음")
            return
        }
        #expect(h.model.navigation.showingSkillMarket)
        #expect(h.model.overlay == nil)
    }

    @Test("직원이 없을 때의 고용 버튼은 설정의 직원 화면을 연다")
    func opensHire() async throws {
        let (h, market) = try await scene()
        defer { h.cleanup() }
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        h.model.navigation.context = context
        market.host.openHire()
        #expect(!h.model.navigation.showingSkillMarket && h.model.navigation.showingSettings)
        #expect(context.navigation.selected == .agents)
    }
}
