// T4: 전체 목록 이어 불러오기, 판 교체, 준비 중 다시 묻기, 줄 수(핸드오프 6.3절).
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("스킬 장터 모델: 전체 목록")
@MainActor
struct SkillCatalogPagingTests {
    nonisolated static func skills(_ count: Int, prefix: String = "skill", source: String = "clawhub") -> [HubSkill] {
        (0..<count).map {
            HubSkill(identifier: "\(prefix)-\($0)", name: "\(prefix) \($0)", description: "Does thing \($0).", source: source, trustLevel: "community")
        }
    }

    private func make(_ skills: [HubSkill]? = nil, _ setup: (inout M1Script) -> Void = { _ in }) async -> M1Rig {
        let rig = M1Rig(M1FakeHub {
            $0.catalogSkills = skills
            setup(&$0)
        })
        await rig.start()
        return rig
    }

    private func identifiers(_ rig: M1Rig) -> [String] { rig.catalogItems.compactMap(\.identifier) }

    // MARK: 이어 불러오기

    @Test func REQ01_AC02_250줄을_요청_세_번으로_빠짐과_겹침_없이_끝까지_읽는다() async {
        let all = Self.skills(250)
        let rig = await make(all)
        #expect(rig.state.browse.totalCount == 253)
        #expect(rig.state.browse.officialCount == 3)
        #expect(rig.state.browse.groups.map(\.title) == ["생산성", "금융", "창작", "전체 목록"])
        #expect(rig.state.browse.groups.last?.count == 250)
        #expect(rig.state.browse.searching == false)
        #expect(rig.state.browse.tail == SkillListTail.none)
        #expect(rig.catalogItems.count == 100)
        await rig.send(.loadMore)
        #expect(rig.catalogItems.count == 200)
        await rig.send(.loadMore)
        #expect(identifiers(rig) == all.map(\.identifier))
        #expect(rig.state.browse.tail == .end)
        await rig.send(.loadMore)
        #expect(rig.hub.count("catalog") == 3)
    }

    @Test func REQ01_AC02_여러_번_불러도_한_번에_하나만_읽는다() async {
        let rig = await make(Self.skills(250))
        rig.hub.hold("catalog")
        rig.model.send(.loadMore)
        rig.model.send(.loadMore)
        #expect(await rig.parked("catalog"))
        #expect(rig.state.browse.tail == .loading)
        rig.model.send(.loadMore)
        rig.model.send(.retryCatalog)
        rig.hub.release("catalog")
        await rig.model.settled()
        #expect(rig.hub.count("catalog") == 2)
        #expect(rig.catalogItems.count == 200)
    }

    @Test func REQ01_AC02_식별자가_겹치는_줄은_한_번만_넣는다() async {
        var all = Self.skills(150)
        all[120] = all[5]
        let rig = await make(all)
        await rig.send(.loadMore)
        #expect(rig.catalogItems.count == 149)
        #expect(Set(identifiers(rig)).count == 149)
    }

    @Test func REQ01_AC02_다음_쪽이_실패하면_불러온_줄을_두고_꼬리에서_다시_시도한다() async {
        let rig = await make(Self.skills(150))
        rig.hub.edit { $0.failures["catalog"] = M1.serverFailure }
        await rig.send(.loadMore)
        guard case .failed(let reason) = rig.state.browse.tail else { Issue.record("실패가 보여야 한다"); return }
        #expect(!reason.contains("/srv/"))
        #expect(rig.catalogItems.count == 100)
        #expect(!rig.state.browse.offersHermes)
        // 스크롤이 다시 끝에 닿아도 저절로 되풀이하지 않는다.
        await rig.send(.loadMore)
        #expect(rig.hub.count("catalog") == 2)
        rig.hub.edit { $0.failures["catalog"] = nil }
        await rig.send(.retryCatalog)
        #expect(rig.catalogItems.count == 150)
        #expect(rig.state.browse.tail == .end)
    }

    // MARK: 판 교체

    @Test func REQ06_AC03_판이_바뀌면_보이던_줄을_두고_불러온_줄_수만큼_읽어_한_번에_바꾼다() async {
        let rig = await make(Self.skills(400))
        await rig.send(.loadMore)
        await rig.open("skill-7")
        rig.hub.edit {
            $0.catalogVersion = 2
            $0.catalogSkills = Self.skills(400, prefix: "fresh")
        }
        rig.hub.hold("catalog")
        rig.model.send(.loadMore)
        #expect(await rig.parked("catalog"))
        rig.hub.release("catalog")
        rig.hub.hold("catalog")
        #expect(await waitUntil { rig.hub.count("catalog") == 4 && rig.hub.waiting("catalog") == 1 })
        // 새 판의 첫 쪽을 기다리는 동안 앞의 줄이 그대로다.
        #expect(rig.catalogItems.count == 200)
        #expect(identifiers(rig).first == "skill-0")
        #expect(rig.state.browse.tail == .loading)
        rig.hub.release("catalog")
        await rig.model.settled()
        #expect(identifiers(rig) == Self.skills(200, prefix: "fresh").map(\.identifier))
        #expect(rig.state.browse.selectedID == M1.hubID("skill-7"))
        #expect(rig.detail?.item.identifier == "skill-7")
        #expect(rig.detail?.documentPhase == .ready)
        // 이어서 새 커서로 읽는다.
        await rig.send(.loadMore)
        #expect(rig.catalogItems.count == 300)
    }

    @Test func REQ06_AC03_다시_읽는_줄은_최대_천_줄이다() async {
        let rig = await make(Self.skills(1500))
        for _ in 0..<11 { await rig.send(.loadMore) }
        #expect(rig.catalogItems.count == 1200)
        rig.hub.edit { $0.catalogVersion = 2 }
        let before = rig.hub.count("catalog")
        await rig.send(.loadMore)
        #expect(rig.catalogItems.count == 1000)
        #expect(rig.hub.count("catalog") == before + 11)
    }

    @Test func REQ06_AC03_새_판을_읽지_못하면_앞의_줄을_두고_실패를_알린다() async {
        let rig = await make(Self.skills(250))
        rig.hub.hold("catalog")
        rig.model.send(.loadMore)
        #expect(await rig.parked("catalog"))
        rig.hub.edit {
            $0.catalogVersion = 2
            $0.effects["catalog"] = { script, _ in script.failures["catalog"] = M1.serverFailure }
        }
        rig.hub.release("catalog")
        await rig.model.settled()
        guard case .failed = rig.state.browse.tail else { Issue.record("실패가 보여야 한다"); return }
        #expect(rig.catalogItems.count == 100)
        rig.hub.edit { $0.effects = [:]; $0.failures = [:] }
        await rig.send(.retryCatalog)
        #expect(rig.catalogItems.count == 100)
        #expect(rig.state.browse.tail == SkillListTail.none)
    }

    @Test func REQ06_AC03_화면을_다시_열면_판만_확인하고_바뀌었을_때만_줄을_바꾼다() async {
        let rig = await make(Self.skills(150))
        await rig.send(.loadMore)
        let made = rig.model.madeLines
        rig.model.appear()
        await rig.model.settled()
        #expect(rig.hub.calls("catalog").last == "catalog [] - - 1")
        #expect(rig.model.madeLines == made)
        rig.hub.edit {
            $0.catalogVersion = 2
            $0.catalogSkills = Self.skills(150, prefix: "fresh")
        }
        rig.model.appear()
        await rig.model.settled()
        #expect(identifiers(rig) == Self.skills(150, prefix: "fresh").map(\.identifier))
    }

    // MARK: 준비 중, 쓸 수 없음

    @Test func REQ06_AC01_준비_중이면_공식을_먼저_보이고_3초마다_물어_저절로_이어진다() async {
        let rig = M1Rig(M1FakeHub { $0.catalog = SkillCatalogPage(state: .preparing, refreshing: true) })
        rig.clock.hold()
        rig.model.connect(rig.hub, connectionID: "c1")
        await rig.quiet()
        #expect(rig.state.browse.tail == .preparing)
        #expect(rig.state.browse.totalCount == 3)
        #expect(rig.state.browse.groups.count == 3)
        #expect(!rig.state.browse.searching)
        await rig.advance(.seconds(2))
        #expect(rig.hub.count("catalog") == 1)
        await rig.advance(.seconds(1))
        #expect(rig.hub.count("catalog") == 2)
        rig.hub.edit { $0.catalogSkills = Self.skills(20) }
        await rig.advance(.seconds(3))
        #expect(rig.catalogItems.count == 20)
        #expect(rig.state.browse.totalCount == 23)
        #expect(rig.state.browse.tail == .end)
        await rig.advance(.seconds(60))
        #expect(rig.hub.count("catalog") == 3)
    }

    @Test func REQ06_AC01_2분이_지나면_멈추고_다시_시도할_수_있다() async {
        let rig = M1Rig(M1FakeHub { $0.catalog = SkillCatalogPage(state: .preparing) })
        rig.clock.hold()
        rig.model.connect(rig.hub, connectionID: "c1")
        await rig.advance(.seconds(119))
        #expect(rig.state.browse.tail == .preparing)
        #expect(rig.hub.count("catalog") == 40)
        await rig.advance(.seconds(1))
        guard case .failed = rig.state.browse.tail else { Issue.record("다시 시도가 보여야 한다"); return }
        await rig.advance(.seconds(60))
        #expect(rig.hub.count("catalog") == 41)
        rig.hub.edit { $0.catalogSkills = Self.skills(5) }
        rig.model.send(.retryCatalog)
        await rig.quiet()
        #expect(rig.catalogItems.count == 5)
    }

    @Test(arguments: [true, false])
    func REQ06_AC01_떠나거나_설치됨_탭이면_묻지_않고_돌아오면_다시_묻는다(_ leaves: Bool) async {
        let rig = M1Rig(M1FakeHub { $0.catalog = SkillCatalogPage(state: .preparing) })
        rig.clock.hold()
        rig.model.connect(rig.hub, connectionID: "c1")
        await rig.advance(.seconds(3))
        #expect(rig.hub.count("catalog") == 2)
        if leaves { rig.model.requestLeave {} } else { rig.model.send(.selectTab(.library)) }
        await rig.advance(.seconds(30))
        #expect(rig.hub.count("catalog") == 2)
        rig.hub.edit { $0.catalogSkills = Self.skills(5) }
        if leaves { rig.model.appear() } else { rig.model.send(.selectTab(.browse)) }
        await rig.quiet()
        #expect(rig.catalogItems.count == 5)
        #expect(rig.hub.count("catalog") == 3)
    }

    @Test func REQ06_AC02_받지_못하면_공식을_보이고_다시_시도한다() async {
        let rig = await make { $0.catalog = SkillCatalogPage(state: .unavailable) }
        #expect(rig.state.browse.tail == .failed("전체 스킬 목록을 받지 못했어요"))
        #expect(rig.state.browse.groups.count == 3)
        rig.hub.edit { $0.catalogSkills = Self.skills(5) }
        await rig.send(.retryCatalog)
        #expect(rig.catalogItems.count == 5)
        #expect(rig.state.browse.tail == .end)
    }

    @Test func REQ06_AC04_예전_플러그인이면_공식만_보이고_더_묻지_않는다() async {
        let rig = await make { $0.failures["catalog"] = SkillHubError.catalogUnavailable }
        #expect(rig.state.browse.tail == .unsupported)
        #expect(rig.state.browse.groups.count == 3)
        #expect(rig.state.browse.totalCount == 3)
        await rig.send(.retryCatalog)
        await rig.send(.loadMore)
        #expect(rig.hub.count("catalog") == 1)
        // 플러그인을 올린 뒤 새로고침하면 이어진다.
        rig.hub.edit {
            $0.failures = [:]
            $0.catalogSkills = Self.skills(5)
        }
        await rig.send(.reload)
        #expect(rig.catalogItems.count == 5)
    }

    @Test func REQ06_AC01_떠나_있던_준비_중_목록은_돌아온_직후_직원을_바꿔도_이어진다() async {
        let rig = M1Rig(M1FakeHub { $0.catalog = SkillCatalogPage(state: .preparing) })
        rig.clock.hold()
        rig.model.connect(rig.hub, connectionID: "c1")
        await rig.quiet()
        rig.model.requestLeave {}
        await rig.advance(.seconds(10))
        rig.hub.edit { $0.catalogSkills = Self.skills(5) }
        rig.hub.hold("official")
        rig.model.appear()
        #expect(await rig.parked("official"))
        rig.model.send(.selectStaff(profile: "nova"))
        #expect(await rig.parked("official", 2))
        rig.hub.release("official")
        await rig.quiet()
        #expect(rig.catalogItems.count == 5)
    }

    @Test func REQ06_AC04_설치됨_탭에서_새로고침한_뒤_둘러보기로_오면_예전_플러그인이었는지_다시_본다() async {
        let rig = await make { $0.failures["catalog"] = SkillHubError.catalogUnavailable }
        await rig.send(.selectTab(.library))
        rig.hub.edit {
            $0.failures = [:]
            $0.catalogSkills = Self.skills(5)
        }
        await rig.send(.reload)
        #expect(rig.hub.count("catalog") == 1)
        await rig.send(.selectTab(.browse))
        #expect(rig.catalogItems.count == 5)
        // 확인은 한 번이면 된다. 탭만 오가면 아무것도 보내지 않는다.
        let calls = rig.hub.count("catalog")
        await rig.send(.selectTab(.library))
        await rig.send(.selectTab(.browse))
        #expect(rig.hub.count("catalog") == calls)
    }

    // MARK: 직원과 연결

    @Test func REQ02_AC02_직원을_바꿔도_목록을_다시_읽지_않고_표시만_바뀐_줄을_다시_만든다() async {
        let rig = await make(Self.skills(250)) {
            M1.preinstall(&$0, "clawhub/skill-3", name: "skill-3")
            $0.installed["nova"] = [InstalledSkill(name: "SKILL-9", provenance: "agent")]
        }
        await rig.send(.loadMore)
        #expect(rig.browseItem("skill-3")?.mark == .installed)
        #expect(rig.browseItem("skill-9")?.mark == SkillInstallMark.none)
        let made = rig.model.madeLines
        await rig.send(.selectStaff(profile: "nova"))
        #expect(rig.browseItem("skill-3")?.mark == SkillInstallMark.none)
        #expect(rig.browseItem("skill-9")?.mark == .conflict)
        #expect(rig.catalogItems.count == 200)
        #expect(rig.hub.count("catalog") == 2)
        #expect(rig.model.madeLines == made + 2)
    }

    @Test func REQ02_AC02_읽는_중에_직원을_바꿔도_답을_버리지_않는다() async {
        let rig = await make(Self.skills(250))
        rig.hub.hold("catalog")
        rig.model.send(.loadMore)
        #expect(await rig.parked("catalog"))
        rig.model.send(.selectStaff(profile: "nova"))
        rig.hub.release("catalog")
        await rig.model.settled()
        #expect(rig.catalogItems.count == 200)
        #expect(rig.hub.count("catalog") == 2)
    }

    @Test func REQ02_AC02_다른_연결이면_목록과_고른_스킬을_모두_비운다() async {
        let rig = await make(Self.skills(250))
        await rig.open("skill-1")
        rig.hub.hold("catalog")
        rig.model.send(.loadMore)
        #expect(await rig.parked("catalog"))
        let other = M1FakeHub { $0.catalogSkills = Self.skills(3, prefix: "other") }
        rig.model.connect(other, connectionID: "c2")
        #expect(rig.state.browse.groups.isEmpty)
        #expect(rig.model.selectedSkill == nil)
        rig.hub.release("catalog")
        await rig.model.settled()
        #expect(identifiers(rig) == ["other-0", "other-1", "other-2"])
        #expect(rig.state.browse.totalCount == 6)
    }

    @Test func REQ06_AC02_끊겼다_다시_이어지면_첫_쪽을_다시_읽고_늦은_답은_버린다() async {
        let rig = M1Rig(M1FakeHub { $0.catalogSkills = Self.skills(5, prefix: "old") })
        rig.hub.hold("catalog")
        rig.model.connect(rig.hub, connectionID: "c1")
        #expect(await rig.parked("catalog"))
        rig.model.connect(nil, connectionID: nil)
        let again = M1FakeHub { $0.catalogSkills = Self.skills(5, prefix: "new") }
        rig.model.connect(again, connectionID: "c1")
        #expect(await waitUntil { rig.catalogItems.count == 5 })
        rig.hub.release("catalog")
        await rig.model.settled()
        #expect(identifiers(rig).first == "new-0")
    }

    // MARK: 줄 수(REQ-SC-02 AC-02)

    @Test func REQ02_AC02_만_줄에서_고르기는_줄을_만들지_않고_쪽_추가는_새_줄만_만든다() async {
        let rig = await make(Self.skills(10_200))
        while rig.catalogItems.count < 10_000 { await rig.send(.loadMore) }
        #expect(rig.model.madeLines == 10_003)
        var made = rig.model.madeLines
        for id in ["skill-9999", "skill-1", M1.stocks] { await rig.open(id) }
        #expect(rig.detail?.item.identifier == M1.stocks)
        #expect(rig.model.madeLines == made)
        await rig.send(.loadMore)
        #expect(rig.catalogItems.count == 10_100)
        #expect(rig.model.madeLines == made + 100)
        // 설치 하나의 상태가 여러 번 바뀌어도 그 줄만 다시 만든다.
        rig.hub.edit { $0.effects["install"] = M1.installs("clawhub/skill-5", name: "skill-5") }
        made = rig.model.madeLines
        await rig.send(.install(itemID: M1.hubID("skill-5")))
        #expect(rig.browseItem("skill-5")?.mark == .installed)
        #expect(rig.model.madeLines - made <= 3)
        // 언어가 바뀌면 모두 다시 만든다.
        made = rig.model.madeLines
        await rig.send(.setLanguage(.original))
        #expect(rig.model.madeLines == made + 10_103)
    }

    @Test func REQ02_AC02_AI_설명을_받으면_그_줄만_다시_만든다() async {
        let note = SkillExplanation(title: "일 하기", does: "일을 해요.", uses: ["해요."], say: "일해 줘", needs: "없어요.")
        let rig = await make(Self.skills(100)) { $0.explainGenerated = SkillExplainReply(explanation: note) }
        let made = rig.model.madeLines
        await rig.open("skill-5")
        #expect(rig.browseItem("skill-5")?.title == "일 하기")
        #expect(rig.model.madeLines == made + 1)
    }

    @Test(arguments: [
        ("Skill-0", "agent", SkillInstallMark.conflict), ("SKILL 0", "bundled", .conflict),
        ("skill-0", "hub", .conflict), ("skill", "agent", .none), ("skill-00", "agent", .none),
    ])
    func REQ01_AC05_이름이_겹치는지는_1차와_같이_끝_이름과_스킬_이름을_대소문자_없이_견준다(_ name: String, _ provenance: String, _ mark: SkillInstallMark) async {
        let rig = await make(Self.skills(1)) { $0.installed["atlas"] = [InstalledSkill(name: name, provenance: provenance)] }
        #expect(rig.browseItem("skill-0")?.mark == mark)
    }

    // MARK: 고른 줄

    @Test func REQ01_AC05_목록에_없는_줄도_직원이나_탭을_바꿨다_돌아오면_다시_연다() async {
        let rig = await make(Self.skills(150)) { $0.terms["gamma"] = SkillTerms(groups: [["gamma"]]) }
        await rig.send(.loadMore)
        await rig.open("skill-140")
        // 다른 검색을 해 그 줄이 목록에서 사라졌다.
        await rig.send(.setBrowseQuery("gamma"))
        #expect(rig.browseItem("skill-140") == nil)
        #expect(rig.detail?.item.identifier == "skill-140")
        await rig.send(.selectStaff(profile: "nova"))
        #expect(rig.detail?.item.identifier == "skill-140")
        #expect(rig.detail?.staff.profile == "nova")
        await rig.send(.selectTab(.library))
        #expect(rig.detail == nil)
        await rig.send(.selectTab(.browse))
        #expect(rig.detail?.item.identifier == "skill-140")
        #expect(rig.detail?.documentPhase == .ready)
        // `설치됨` 탭에서 직원을 바꿔도 남는다.
        await rig.send(.selectTab(.library))
        await rig.send(.selectStaff(profile: "atlas"))
        await rig.send(.selectTab(.browse))
        #expect(rig.detail?.item.identifier == "skill-140")
        await rig.send(.install(itemID: M1.hubID("skill-140")))
        #expect(rig.hub.calls("install") == ["install clawhub/skill-140 atlas"])
    }

    @Test func REQ01_AC05_설치_중에_그_줄이_목록에서_사라져도_그_스킬로_끝까지_판정한다() async {
        let rig = await make(Self.skills(150)) { $0.effects["install"] = M1.installs("clawhub/skill-2", name: "skill-2") }
        rig.hub.hold("scan")
        rig.model.send(.install(itemID: M1.hubID("skill-2")))
        #expect(await rig.parked("scan"))
        rig.type("gamma")
        #expect(await waitUntil { rig.browseItem("skill-2") == nil })
        rig.hub.release("scan")
        await rig.model.settled()
        #expect(rig.hub.calls("install") == ["install clawhub/skill-2 atlas"])
        #expect(rig.job(.install)?.detail == "설치 완료")
    }
}
