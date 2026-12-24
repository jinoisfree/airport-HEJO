// T5-1(docs/changes/skill-catalog/handoff.md 9절): 전체 목록의 줄을 열었는데 Hermes가 끝 이름이 같은 공식 스킬로 바꿔 답할 때.
// 모델이 만든 상세 값을 실제 창에 그려, 고르지 않은 스킬의 원문·준비물·버튼이 보이지 않는지 본다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
@Suite("스킬 상세 화면: 이름이 같은 공식 스킬", .serialized, .oneWindow)
struct SkillDetailSameNameTests {
    private static let reason = "같은 이름의 공식 스킬이 있어 여기서는 설치할 수 없어요"
    private static let twin = HubSkill(identifier: "stocks", name: "stocks", description: "Not the official one.", source: "clawhub", trustLevel: "community")

    @Test("설치 자리에 이유가 보이고 공식 원문·준비물·검사 버튼이 없으며 검사와 설치를 요청하지 않는다")
    func replacedByOfficial() async throws {
        let rig = M1Rig(M1FakeHub {
            $0.catalogSkills = [Self.twin]
            $0.previews["clawhub/stocks"] = HubPreview(
                identifier: M1.stocks, name: "stocks", source: "official", skillMD: "# OFFICIAL_BODY", files: ["OFFICIAL_FILE.md"])
            $0.requirements = SkillRequirements(keys: [SkillKeyRequirement(name: "STOCK_KEY")], commands: ["official-command"])
        })
        await rig.start()
        await rig.open("stocks")
        let stage = SkillDetailStage(try #require(rig.detail))
        defer { stage.close() }

        #expect(await stage.waitFor(Self.reason))
        #expect(!stage.enabled(try await stage.node(SkillDetailPlan.primaryID)), "설치 자리는 누를 수 없어야 한다")
        for id in ["skill.detail.scan", "skill.detail.document.retry"] { #expect(stage.find(id).isEmpty, "\(id)") }
        for text in ["OFFICIAL_BODY", "OFFICIAL_FILE.md", "STOCK_KEY", "official-command"] {
            #expect(!stage.shows(text), "\(text)")
        }
        // 이유는 설치 자리와 설명서 자리에만 나온다.
        #expect(stage.nodes.filter { $0.spoken?.contains(Self.reason) == true }.count <= 2)
        if let folder = ProcessInfo.processInfo.environment["HEJO_SKILL_EVIDENCE"] {
            try stage.snapshot(to: URL(fileURLWithPath: folder).appendingPathComponent("skill-same-name.png"))
        }

        // 목록 줄의 설치 버튼으로 바로 눌러도 같다.
        await rig.send(.install(itemID: M1.hubID("stocks")))
        #expect(rig.hub.count("scan") == 0)
        #expect(rig.hub.count("install") == 0)
    }
}
