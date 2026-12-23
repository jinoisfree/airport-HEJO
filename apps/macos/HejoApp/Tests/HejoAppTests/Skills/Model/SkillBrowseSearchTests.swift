// T4: 검색 흐름(핸드오프 6.2절)과 화면 값(6.1절).
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("스킬 장터 모델: 검색 흐름")
@MainActor
struct SkillBrowseSearchTests {
    nonisolated static let tube = HubSkill(identifier: "tube-summary", name: "YouTube Summary", description: "Summarize a youtube video.", source: "clawhub", trustLevel: "community")
    nonisolated static let clip = HubSkill(identifier: "example/skills/clip-maker", name: "clip-maker", description: "Cut a video into clips.", source: "github", trustLevel: "trusted")
    nonisolated static let render = HubSkill(identifier: "skills.sh/example/blender-render", name: "blender-render", description: "Render a scene.", source: "skills.sh", trustLevel: "community")
    nonisolated static let mystery = HubSkill(identifier: "newhub/x", name: "x", description: "Something.", source: "newhub", trustLevel: "community")

    /// 가짜 시계를 멈춘 채 첫 목록까지 읽은 상태.
    private func make(_ setup: (inout M1Script) -> Void = { _ in }) async -> M1Rig {
        let rig = M1Rig(M1FakeHub {
            $0.catalogSkills = [Self.clip, Self.tube, Self.render, Self.mystery]
            $0.terms["유튜브"] = SkillTerms(groups: [["유튜브", "youtube"]])
            $0.terms["블렌더"] = SkillTerms(groups: [["블렌더"]], complete: false)
            $0.termsAI["블렌더"] = SkillTerms(groups: [["블렌더", "blender"]], origin: .ai)
            setup(&$0)
        })
        rig.clock.hold()
        rig.model.connect(rig.hub, connectionID: "c1")
        await rig.quiet()
        return rig
    }

    private func identifiers(_ rig: M1Rig) -> [String] { rig.state.browse.groups.flatMap(\.items).compactMap(\.identifier) }
    private func catalogCalls(_ rig: M1Rig) -> Int { rig.hub.count("catalog") }

    // MARK: 화면 값

    @Test func REQ01_AC01_AC03_전체의_수와_순서와_출처_이름() async {
        let rig = await make()
        #expect(rig.state.browse.totalCount == 7)
        #expect(rig.state.browse.officialCount == 3)
        #expect(rig.state.browse.groups.map(\.title) == ["생산성", "금융", "창작", "전체 목록"])
        #expect(rig.catalogItems.map(\.identifier) == [Self.clip, Self.tube, Self.render, Self.mystery].map(\.identifier))
        #expect(rig.state.browse.sources.map(\.id).sorted() == ["clawhub", "github", "newhub", "skills.sh"])
        #expect(Dictionary(uniqueKeysWithValues: rig.state.browse.sources.map { ($0.id, $0.label) })
            == ["clawhub": "ClawHub", "github": "GitHub", "newhub": "newhub", "skills.sh": "skills.sh"])
        #expect(["lobehub", "browse-sh", "skills-sh"].map(rig.model.sourceLabel) == ["LobeHub", "browse.sh", "skills.sh"])
        #expect(rig.browseItem(Self.clip.identifier)?.sourceLabel == "GitHub")
        #expect(rig.browseItem(M1.stocks)?.sourceLabel == nil)
    }

    @Test func REQ01_AC04_출처를_고르면_그_출처만_나오고_합이_전체와_같다() async {
        let rig = await make()
        var seen = 0
        for facet in rig.state.browse.sources {
            rig.model.send(.selectSection(.source(facet.id)))
            await rig.quiet()
            #expect(rig.state.browse.groups.count == 1)
            #expect(rig.state.browse.groups.first?.title == facet.label)
            #expect(rig.state.browse.groups.first?.count == facet.count)
            #expect(rig.catalogItems.allSatisfy { $0.sourceLabel == facet.label })
            seen += rig.catalogItems.count
        }
        #expect(seen + rig.state.browse.officialCount == rig.state.browse.totalCount)
        // 왼쪽의 수는 고른 칸과 관계없다.
        #expect(rig.state.browse.totalCount == 7)
        rig.model.send(.selectSection(.all))
        await rig.quiet()
        #expect(identifiers(rig).count == 7)
    }

    @Test func REQ01_AC04_출처를_고르면_첫_쪽이_올_때까지_다른_출처의_줄을_보이지_않는다() async {
        let rig = await make()
        rig.hub.hold("catalog")
        rig.model.send(.selectSection(.source("clawhub")))
        await rig.quiet()
        #expect(rig.state.browse.groups.isEmpty)
        #expect(rig.state.browse.searching)
        rig.hub.release("catalog")
        await rig.quiet()
        #expect(identifiers(rig) == [Self.tube.identifier])
        #expect(!rig.state.browse.searching)
    }

    @Test func REQ01_AC04_첫_목록을_받기_전에_분류를_골라도_왼쪽의_수를_읽는다() async {
        let rig = M1Rig(M1FakeHub { $0.catalogSkills = [Self.clip] })
        rig.clock.hold()
        rig.hub.hold("catalog")
        rig.model.connect(rig.hub, connectionID: "c1")
        await rig.quiet()
        rig.model.send(.selectSection(.category("finance")))
        rig.hub.release("catalog")
        await rig.quiet()
        #expect(rig.state.browse.totalCount == 4)
        #expect(identifiers(rig) == [M1.stocks])
        #expect(rig.state.browse.tail == SkillListTail.none)
    }

    // MARK: 기다리기와 풀이

    @Test func REQ04_AC01_글이_0점4초_그대로면_공식을_먼저_거르고_풀이_뒤에_전체_목록을_읽는다() async {
        let rig = await make()
        let before = catalogCalls(rig)
        rig.hub.hold("terms")
        rig.type("주식")
        #expect(rig.state.browse.searching)
        #expect(identifiers(rig).count == 7)
        await rig.advance(.milliseconds(399))
        #expect(rig.hub.count("terms") == 0)
        await rig.advance(.milliseconds(1))
        #expect(rig.hub.calls("terms") == ["terms 주식"])
        #expect(rig.state.browse.groups.map(\.id).contains("finance"))
        #expect(!rig.state.browse.groups.map(\.id).contains("creative"))
        #expect(catalogCalls(rig) == before)
        #expect(rig.state.browse.searching)
        rig.hub.release("terms")
        await rig.quiet()
        #expect(rig.hub.calls("catalog").last == "catalog [[\"주식\"]] - - 100")
        #expect(!rig.state.browse.searching)
        #expect(identifiers(rig) == [M1.stocks])
    }

    @Test func REQ03_AC03_AC05_낱말표로_풀리면_AI_없이_영어로_찾고_풀린_낱말을_보인다() async {
        let rig = await make()
        rig.type("유튜브")
        await rig.advance(.seconds(10))
        #expect(identifiers(rig) == [Self.tube.identifier])
        #expect(rig.state.browse.wording == .found([SkillWordMeaning(word: "유튜브", english: ["youtube"])]))
        #expect(rig.hub.count("termsAI") == 0)
        #expect(rig.state.browse.groups.first?.count == 1)
        #expect(rig.state.browse.tail == .end)
    }

    @Test func REQ03_AC05_영어로_풀린_낱말만_보인다() async {
        let rig = await make {
            $0.terms["notion 블렌더 강좌"] = SkillTerms(groups: [["notion"], ["블렌더", "blender"], ["강좌", "튜토리얼"]])
        }
        rig.type("notion 블렌더 강좌")
        await rig.advance(.seconds(1))
        #expect(rig.state.browse.wording == .found([SkillWordMeaning(word: "블렌더", english: ["blender"])]))
        rig.type("notion")
        await rig.advance(.seconds(1))
        #expect(rig.state.browse.wording == SkillSearchWording.none)
    }

    @Test func REQ03_AC01_뺄_말만_있으면_전체를_보인다() async {
        let rig = await make { $0.terms["스킬 추천"] = SkillTerms(groups: []) }
        rig.type("스킬 추천")
        await rig.advance(.seconds(3))
        #expect(identifiers(rig).count == 7)
        #expect(rig.hub.count("termsAI") == 0)
    }

    @Test func REQ04_AC03_쓰는_도중에는_AI를_부르지_않고_1점5초_멈춘_뒤_한_번만_부른다() async {
        let rig = await make()
        for text in ["ㅂ", "브", "블", "블ㄹ", "블레", "블렌", "블렌ㄷ", "블렌더"] {
            rig.type(text)
            await rig.advance(.milliseconds(200))
        }
        #expect(rig.hub.count("terms") == 0)
        await rig.advance(.milliseconds(1299))
        #expect(rig.hub.count("terms") == 1)
        #expect(rig.hub.count("termsAI") == 0)
        await rig.advance(.milliseconds(1))
        #expect(rig.hub.calls("termsAI") == ["termsAI 블렌더"])
        await rig.advance(.seconds(60))
        #expect(rig.hub.count("termsAI") == 1)
        #expect(rig.state.browse.wording == .found([SkillWordMeaning(word: "블렌더", english: ["blender"])]))
        #expect(identifiers(rig) == [Self.render.identifier])
    }

    @Test func REQ04_AC03_빈칸만_더_쓰면_다시_찾지_않고_AI까지의_시간만_다시_센다() async {
        let rig = await make()
        rig.type("블렌더")
        await rig.advance(.seconds(1))
        let calls = rig.hub.calls.count
        rig.type("블렌더 ")
        await rig.advance(.milliseconds(1499))
        #expect(rig.hub.calls.count == calls)
        await rig.advance(.milliseconds(1))
        #expect(rig.hub.count("termsAI") == 1)
    }

    @Test func REQ04_AC03_Enter를_누르면_기다리지_않고_찾고_두_번_눌러도_AI는_한_번이다() async {
        let rig = await make()
        rig.type("블렌더")
        rig.hub.hold("termsAI")
        rig.model.send(.submitQuery)
        rig.model.send(.submitQuery)
        await rig.quiet()
        #expect(rig.hub.count("terms") == 1)
        #expect(rig.hub.count("termsAI") == 1)
        // AI를 기다리는 동안 한글로 찾은 결과가 이미 나와 있다.
        #expect(rig.state.browse.wording == .looking)
        #expect(!rig.state.browse.searching)
        #expect(rig.hub.calls("catalog").last == "catalog [[\"블렌더\"]] - - 100")
        rig.model.send(.submitQuery)
        rig.hub.release("termsAI")
        await rig.advance(.seconds(10))
        #expect(rig.hub.count("termsAI") == 1)
        #expect(rig.hub.count("install") == 0)
        #expect(rig.detail == nil)
        #expect(identifiers(rig) == [Self.render.identifier])
    }

    @Test func REQ04_AC02_AI가_실패하면_결과를_두고_다시_시도할_수_있다() async {
        let rig = await make {
            $0.terms["그림"] = SkillTerms(groups: [["그림"]], complete: false)
            $0.termsAI["그림"] = SkillTerms(groups: [["그림", "render"]], origin: .ai)
            $0.failures["termsAI"] = HejoError.hermesUnavailable(ServerMessage(code: "hermes_unavailable"))
        }
        rig.type("그림")
        await rig.advance(.seconds(2))
        #expect(rig.state.browse.wording == .failed)
        #expect(identifiers(rig) == [M1.sketch])
        rig.model.send(.submitQuery)
        await rig.advance(.seconds(10))
        #expect(rig.hub.count("termsAI") == 1)
        rig.hub.edit { $0.failures = [:] }
        rig.model.send(.retryTerms)
        await rig.quiet()
        #expect(rig.hub.count("termsAI") == 2)
        #expect(identifiers(rig) == [M1.sketch, Self.render.identifier])
        #expect(rig.state.browse.wording == .found([SkillWordMeaning(word: "그림", english: ["render"])]))
    }

    @Test func REQ04_AC02_풀이_요청이_실패해도_간단한_묶음으로_찾고_다시_시도하면_풀이부터_한다() async {
        let rig = await make { $0.failures["terms"] = M1.serverFailure }
        rig.type("유튜브")
        await rig.advance(.seconds(3))
        #expect(rig.hub.calls("catalog").last == "catalog [[\"유튜브\"]] - - 100")
        #expect(rig.state.browse.wording == .failed)
        #expect(rig.hub.count("termsAI") == 0)
        rig.hub.edit { $0.failures = [:] }
        rig.model.send(.retryTerms)
        await rig.quiet()
        #expect(identifiers(rig) == [Self.tube.identifier])
        // 영어 검색어는 풀 것이 없으므로 실패를 알리지 않는다.
        rig.hub.edit { $0.failures["terms"] = M1.serverFailure }
        rig.type("youtube")
        await rig.advance(.seconds(3))
        #expect(rig.state.browse.wording == SkillSearchWording.none)
        #expect(identifiers(rig) == [Self.tube.identifier])
    }

    // MARK: 더 알맞은 결과

    @Test(arguments: ["scroll", "select"])
    func REQ04_AC01_이미_보고_있으면_저절로_바꾸지_않고_더_알맞은_결과를_권한다(_ way: String) async {
        let rig = await make {
            $0.terms["그림"] = SkillTerms(groups: [["그림"]], complete: false)
            $0.termsAI["그림"] = SkillTerms(groups: [["그림", "render"]], origin: .ai)
        }
        rig.type("그림")
        await rig.advance(.seconds(1))
        if way == "scroll" { rig.model.send(.listScrolled) } else { rig.model.send(.select(itemID: M1.hubID(M1.sketch))) }
        let before = catalogCalls(rig)
        await rig.advance(.seconds(1))
        #expect(rig.state.browse.wording == .better)
        #expect(identifiers(rig) == [M1.sketch])
        #expect(catalogCalls(rig) == before)
        let opened = rig.detail
        rig.model.send(.applyBetterResults)
        await rig.quiet()
        #expect(identifiers(rig) == [M1.sketch, Self.render.identifier])
        #expect(rig.state.browse.wording == .found([SkillWordMeaning(word: "그림", english: ["render"])]))
        #expect(rig.detail == opened)
    }

    @Test func REQ04_AC01_같은_묶음이면_다시_읽지_않고_앞_검색의_스크롤은_새_검색에_남지_않는다() async {
        let rig = await make { $0.termsAI["블렌더"] = SkillTerms(groups: [["블렌더"]], origin: .ai) }
        rig.type("유튜브")
        await rig.advance(.seconds(1))
        rig.model.send(.listScrolled)
        rig.type("블렌더")
        await rig.advance(.seconds(1))
        let before = catalogCalls(rig)
        await rig.advance(.seconds(1))
        #expect(rig.hub.count("termsAI") == 1)
        #expect(catalogCalls(rig) == before)
        #expect(rig.state.browse.wording == SkillSearchWording.none)
        rig.hub.edit { $0.termsAI["블렌더"] = SkillTerms(groups: [["블렌더", "blender"]], origin: .ai) }
        rig.type("")
        await rig.quiet()
        rig.type("블렌더")
        await rig.advance(.seconds(2))
        #expect(identifiers(rig) == [Self.render.identifier])
    }

    @Test func REQ04_AC01_AI_풀이가_첫_쪽보다_먼저_와도_앞_묶음의_늦은_쪽을_쓰지_않는다() async {
        let rig = await make()
        rig.hub.hold("catalog")
        rig.type("블렌더")
        rig.model.send(.submitQuery)
        await rig.quiet()
        #expect(rig.hub.count("termsAI") == 1)
        #expect(rig.hub.waiting("catalog") == 2)
        rig.hub.releaseLast("catalog")
        await rig.quiet()
        #expect(identifiers(rig) == [Self.render.identifier])
        rig.hub.release("catalog")
        await rig.quiet()
        #expect(identifiers(rig) == [Self.render.identifier])
        #expect(!rig.state.browse.searching)
    }

    // MARK: 늦은 답, 직원

    @Test func REQ04_AC03_검색어가_바뀌면_앞_검색의_늦은_답을_버린다() async {
        let rig = await make()
        rig.hub.hold("terms")
        rig.type("유튜브")
        await rig.advance(.milliseconds(400))
        rig.type("엑셀")
        rig.hub.release("terms")
        await rig.quiet()
        #expect(rig.state.browse.wording == SkillSearchWording.none)
        #expect(rig.state.browse.searching)
        #expect(!rig.hub.calls("catalog").contains { $0.contains("youtube") })
        await rig.advance(.seconds(1))
        #expect(identifiers(rig) == [M1.sheet])
        // 지우면 기다리지 않고 처음 목록으로 돌아간다.
        rig.type("")
        await rig.quiet()
        #expect(identifiers(rig).count == 7)
        #expect(!rig.state.browse.searching)
    }

    @Test func REQ02_AC02_직원을_바꿔도_풀이와_목록의_답은_버리지_않고_Hermes_검색만_다시_보낸다() async {
        let rig = await make { $0.search["blender"] = HubSearchResult(results: [HubSkill(identifier: "skills-sh/a/b/other", name: "other", source: "skills-sh", trustLevel: "community")]) }
        rig.hub.hold("termsAI")
        rig.type("블렌더")
        rig.model.send(.submitQuery)
        await rig.quiet()
        rig.model.send(.selectStaff(profile: "nova"))
        rig.hub.release("termsAI")
        await rig.quiet()
        #expect(rig.hub.count("termsAI") == 1)
        #expect(rig.hub.count("terms") == 1)
        #expect(identifiers(rig) == [Self.render.identifier])

        rig.hub.hold("search")
        rig.model.send(.searchHermes)
        await rig.quiet()
        rig.model.send(.selectStaff(profile: "atlas"))
        await rig.quiet()
        rig.hub.release("search")
        await rig.quiet()
        #expect(rig.hub.calls("search") == ["search blender all nova", "search blender all atlas"])
        #expect(identifiers(rig) == [Self.render.identifier, "skills-sh/a/b/other"])
        #expect(!rig.state.browse.searching)
        // 답을 받은 뒤에 바꿔도 새 직원으로 다시 찾는다.
        rig.model.send(.selectStaff(profile: "nova"))
        await rig.quiet()
        #expect(rig.hub.calls("search").last == "search blender all nova")
        #expect(identifiers(rig).last == "skills-sh/a/b/other")
    }

    // MARK: 칸과 검색

    @Test func REQ01_AC04_고른_칸에_없으면_전체에서_찾기를_보이고_누르면_풀이를_다시_묻지_않는다() async {
        let rig = await make()
        rig.model.send(.selectSection(.category("finance")))
        rig.type("유튜브")
        await rig.advance(.seconds(1))
        #expect(rig.state.browse.groups.isEmpty)
        #expect(rig.state.browse.offersEverywhere)
        #expect(!rig.state.browse.offersHermes)
        #expect(catalogCalls(rig) == 1)
        rig.model.send(.selectSection(.all))
        await rig.quiet()
        #expect(identifiers(rig) == [Self.tube.identifier])
        #expect(!rig.state.browse.offersEverywhere)
        #expect(rig.hub.count("terms") == 1)
        rig.model.send(.selectSection(.source("github")))
        await rig.quiet()
        #expect(rig.hub.calls("catalog").last == "catalog [[\"유튜브\", \"youtube\"]] github - 100")
        #expect(rig.state.browse.offersEverywhere)
        #expect(rig.state.browse.totalCount == 7)
    }

    @Test func REQ04_AC01_AI를_기다리다_칸을_바꾸면_새_칸에서_이어_간다() async {
        let rig = await make()
        rig.hub.hold("termsAI")
        rig.type("블렌더")
        rig.model.send(.submitQuery)
        await rig.quiet()
        rig.model.send(.selectSection(.source("skills.sh")))
        await rig.quiet()
        rig.hub.release("termsAI")
        await rig.quiet()
        #expect(identifiers(rig) == [Self.render.identifier])
        #expect(rig.state.browse.groups.first?.title == "skills.sh")
        #expect(rig.state.browse.wording == .found([SkillWordMeaning(word: "블렌더", english: ["blender"])]))
    }

    @Test func REQ04_AC02_전체에도_없으면_Hermes에서_직접_찾기를_보인다() async {
        let rig = await make()
        rig.type("zzzz")
        #expect(!rig.state.browse.offersHermes)
        await rig.advance(.seconds(1))
        #expect(rig.state.browse.groups.isEmpty)
        #expect(rig.state.browse.offersHermes)
        rig.type("youtube")
        await rig.advance(.seconds(1))
        #expect(!rig.state.browse.offersHermes)
    }

    @Test(arguments: [(9_999, "video", false), (10_000, "video", true), (10_000, "", false)])
    func REQ02_AC01_검색_결과가_만_개_이상일_때만_낱말을_더_넣으라고_알린다(_ total: Int, _ query: String, _ many: Bool) async {
        let rig = await make {
            $0.catalogSkills = nil
            $0.catalog = SkillCatalogPage(items: [Self.clip], total: total, next: "c", sources: [SkillCatalogSource(id: "github", count: 109_170)])
        }
        rig.type(query)
        await rig.advance(.seconds(1))
        #expect(rig.state.browse.manyResults == many)
        #expect(rig.state.browse.totalCount == 109_173)
    }

    // MARK: 예전 플러그인, 준비 중

    @Test(arguments: [("엑셀", M1.sheet), ("주식", M1.stocks), ("그림", M1.sketch), ("spreadsheet", M1.sheet)])
    func REQ03_AC06_REQ06_AC04_새_경로가_없어도_공식_검색과_Hermes에서_직접_찾기가_된다(_ query: String, _ expected: String) async {
        let rig = await make {
            $0.failures["catalog"] = SkillHubError.catalogUnavailable
            $0.failures["terms"] = SkillHubError.catalogUnavailable
        }
        rig.type(query)
        await rig.advance(.seconds(3))
        #expect(identifiers(rig) == [expected])
        #expect(rig.state.browse.tail == .unsupported)
        #expect(rig.state.browse.wording == SkillSearchWording.none)
        #expect(rig.hub.count("termsAI") == 0)
        #expect(catalogCalls(rig) == 1)
        #expect(rig.state.browse.offersHermes)
        rig.model.send(.searchHermes)
        await rig.quiet()
        #expect(rig.hub.calls("search") == ["search \(query) all atlas"])
    }

    @Test func REQ06_AC01_준비_중에도_공식을_찾고_준비되면_그_검색으로_이어진다() async {
        let rig = await make {
            $0.catalogSkills = nil
            $0.catalog = SkillCatalogPage(state: .preparing)
        }
        rig.type("유튜브")
        await rig.advance(.seconds(1))
        #expect(rig.state.browse.tail == .preparing)
        #expect(rig.state.browse.offersHermes)
        rig.hub.edit { $0.catalogSkills = [Self.clip, Self.tube] }
        await rig.advance(.seconds(3))
        #expect(identifiers(rig) == [Self.tube.identifier])
        #expect(!rig.state.browse.offersHermes)
        #expect(rig.state.browse.tail == .end)
    }

    // MARK: Hermes에서 직접 찾기

    @Test(arguments: [
        ([["유튜브", "youtube", "video"]], "youtube", "youtube로 찾았지만 결과가 없어요"),
        ([["meeting"], ["회의록", "minutes"]], "meeting", "meeting로 찾았지만 결과가 없어요"),
        ([["가계부"], ["엑셀"]], "가계부 엑셀", "‘가계부 엑셀’ 그대로 찾았어요. 영어로도 찾아보세요"),
        ([], "말하듯 쓴 글", "‘말하듯 쓴 글’ 그대로 찾았어요. 영어로도 찾아보세요"),
    ] as [([[String]], String, String)])
    func REQ06_AC04_Hermes에는_첫_묶음의_첫_영어_낱말이나_뺄_말을_뗀_글을_보내고_무엇으로_찾았는지_알린다(
        _ groups: [[String]], _ sent: String, _ notice: String
    ) async {
        let rig = await make { $0.terms["말하듯 쓴 글"] = SkillTerms(groups: groups) }
        rig.type("말하듯 쓴 글")
        await rig.advance(.seconds(1))
        rig.model.send(.searchHermes)
        rig.model.send(.searchHermes)
        await rig.quiet()
        #expect(rig.hub.calls("search") == ["search \(sent) all atlas"])
        #expect(rig.state.browse.notice == notice)
        #expect(!rig.state.browse.offersHermes)
    }

    @Test func REQ01_AC02_Hermes가_찾은_스킬이_이미_보이면_되풀이하지_않고_출처_이름을_맞춘다() async {
        let extra = HubSkill(identifier: "skills-sh/a/b/yt", name: "yt", source: "skills-sh", trustLevel: "community")
        let rig = await make { $0.search["youtube"] = HubSearchResult(results: [Self.tube, extra, extra]) }
        rig.type("유튜브")
        await rig.advance(.seconds(1))
        rig.model.send(.searchHermes)
        await rig.quiet()
        #expect(identifiers(rig) == [Self.tube.identifier, extra.identifier])
        #expect(rig.state.browse.groups.last?.title == "Hermes에서 찾음")
        #expect(rig.state.browse.groups.last?.items.first?.sourceLabel == "skills.sh")
        #expect(rig.state.browse.notice == "youtube로 찾았어요")
        // 검색어를 바꾸면 앞의 결과와 안내가 사라진다.
        rig.type("엑셀")
        await rig.advance(.seconds(1))
        #expect(identifiers(rig) == [M1.sheet])
        #expect(rig.state.browse.notice == nil)
    }

    // MARK: 주소

    @Test func REQ06_AC04_스킬_글_주소는_미리보기로_한_줄을_보이고_풀지_않는다() async {
        let address = "https://example.com/skills/notes/SKILL.md"
        let rig = await make {
            $0.previews[address] = HubPreview(identifier: address, name: "notes", description: "Take notes.", source: "url", trustLevel: "community", skillMD: "# Notes")
        }
        rig.type(address)
        await rig.advance(.seconds(3))
        #expect(rig.hub.calls("preview") == ["preview \(address) atlas"])
        #expect(rig.hub.count("terms") + rig.hub.count("termsAI") + rig.hub.count("search") == 0)
        #expect(identifiers(rig) == [address])
        #expect(rig.browseItem(address)?.summary == "Take notes.")
        #expect(rig.browseItem(address)?.sourceLabel == "url")
        #expect(rig.state.browse.wording == SkillSearchWording.none)
        // 직원별 요청이라 직원을 바꾸면 다시 묻는다. 칸을 바꿔도 그 줄은 그대로다.
        rig.model.send(.selectStaff(profile: "nova"))
        await rig.quiet()
        #expect(rig.hub.calls("preview").last == "preview \(address) nova")
        rig.model.send(.selectSection(.category("finance")))
        await rig.quiet()
        #expect(identifiers(rig) == [address])
        rig.type("")
        await rig.quiet()
        #expect(identifiers(rig) == [M1.stocks])
    }

    @Test func REQ06_AC04_그_밖의_주소는_Hermes_검색으로_보내고_없으면_안내한다() async {
        let address = "https://example.com/skills"
        let rig = await make()
        rig.type(address)
        rig.model.send(.submitQuery)
        await rig.advance(.seconds(3))
        #expect(rig.hub.calls("search") == ["search \(address) all atlas"])
        #expect(rig.hub.count("terms") == 0)
        #expect(rig.state.browse.groups.isEmpty)
        #expect(rig.state.browse.notice == "SKILL.md 주소를 넣어 주세요")
        #expect(!rig.state.browse.searching)

        rig.hub.edit { $0.failures["preview"] = M1.serverFailure }
        rig.type("https://example.com/a/skill.md?raw=1")
        await rig.advance(.seconds(1))
        #expect(rig.hub.calls("preview") == ["preview https://example.com/a/skill.md?raw=1 atlas"])
        #expect(rig.state.browse.notice?.hasPrefix("찾지 못했어요") == true)
        #expect(!SkillSearch.isAddress("https:"))
        #expect(!SkillSearch.isAddress("https://example.com/a.md 설치해줘"))
        #expect(!SkillSearch.isAddress("file:///etc/skill.md"))
    }

    @Test func REQ06_AC04_주소_찾기가_실패하면_Enter로_다시_찾고_답을_받은_뒤에는_다시_보내지_않는다() async {
        let address = "https://example.com/skills/notes/SKILL.md"
        let rig = await make {
            $0.previews[address] = HubPreview(identifier: address, name: "notes", description: "Take notes.", source: "url", trustLevel: "community", skillMD: "# Notes")
            $0.failures["preview"] = M1.serverFailure
        }
        rig.type(address)
        await rig.advance(.seconds(1))
        #expect(rig.state.browse.notice?.hasPrefix("찾지 못했어요") == true)
        rig.hub.edit { $0.failures = [:] }
        rig.model.send(.submitQuery)
        await rig.quiet()
        #expect(identifiers(rig) == [address])
        #expect(rig.state.browse.notice == nil)
        rig.model.send(.submitQuery)
        await rig.quiet()
        #expect(rig.hub.count("preview") == 2)
    }

    @Test func REQ07_AC03_주소를_고치다_너무_길어져도_앞_주소의_결과와_안내를_함께_보인다() async {
        let address = "https://example.com/skills/notes/SKILL.md"
        let rig = await make {
            $0.previews[address] = HubPreview(identifier: address, name: "notes", description: "Take notes.", source: "url", trustLevel: "community", skillMD: "# Notes")
        }
        rig.type(address)
        await rig.advance(.seconds(1))
        rig.type(address + "?a=1")
        rig.type(address + "?" + String(repeating: "a", count: 200))
        await rig.advance(.seconds(1))
        #expect(identifiers(rig) == [address])
        #expect(rig.state.browse.notice == "검색어가 너무 길어요(200자까지)")
        rig.type(address)
        await rig.advance(.seconds(1))
        #expect(identifiers(rig) == [address])
        #expect(rig.state.browse.notice == nil)
    }

    @Test func REQ04_AC02_AI_풀이로_묶음이_바뀌면_앞_낱말로_찾아_없던_Hermes_기록을_지운다() async {
        let rig = await make()
        rig.type("블렌더")
        await rig.advance(.seconds(1))
        rig.model.send(.searchHermes)
        await rig.quiet()
        #expect(rig.hub.calls("search") == ["search 블렌더 all atlas"])
        #expect(rig.state.browse.notice != nil)
        await rig.advance(.seconds(1))
        #expect(identifiers(rig) == [Self.render.identifier])
        #expect(rig.state.browse.notice == nil)
        #expect(rig.state.browse.wording == .found([SkillWordMeaning(word: "블렌더", english: ["blender"])]))
    }

    @Test func REQ04_AC02_연결이_끊긴_채_한글로_찾으면_다시_시도를_보인다() async {
        let rig = await make()
        rig.model.connect(nil, connectionID: nil)
        rig.type("유튜브")
        await rig.advance(.seconds(2))
        #expect(rig.state.browse.wording == .failed)
        rig.type("youtube")
        await rig.advance(.seconds(2))
        #expect(rig.state.browse.wording == SkillSearchWording.none)
        rig.type("유튜브")
        await rig.advance(.seconds(2))
        rig.model.connect(rig.hub, connectionID: "c1")
        await rig.quiet()
        rig.model.send(.retryTerms)
        await rig.quiet()
        #expect(identifiers(rig) == [Self.tube.identifier])
    }

    // MARK: 긴 글, 개인 정보

    @Test func REQ07_AC03_200자를_넘으면_요청하지_않고_앞의_목록과_쓴_글을_둔다() async {
        let rig = await make()
        rig.type("유튜브")
        await rig.advance(.seconds(2))
        let calls = rig.hub.calls
        let long = String(repeating: "가", count: 201)
        rig.type(long)
        await rig.advance(.seconds(5))
        rig.model.send(.submitQuery)
        await rig.advance(.seconds(5))
        #expect(rig.hub.calls == calls)
        #expect(rig.state.browse.notice == "검색어가 너무 길어요(200자까지)")
        #expect(rig.state.browse.query == long)
        #expect(identifiers(rig) == [Self.tube.identifier])
        #expect(!rig.state.browse.searching)
        rig.type("유튜브")
        #expect(rig.state.browse.notice == nil)
        rig.type(String(repeating: "가", count: 200))
        await rig.advance(.seconds(1))
        #expect(rig.hub.count("terms") == 2)
    }

    @Test func REQ07_AC03_기다리던_글이_너무_길어지면_앞_검색을_마저_한다() async {
        let rig = await make()
        rig.hub.hold("terms")
        rig.type("유튜브")
        await rig.advance(.milliseconds(400))
        rig.type("유튜브 요")
        rig.type(String(repeating: "가", count: 201))
        rig.hub.release("terms")
        await rig.advance(.seconds(1))
        #expect(identifiers(rig) == [Self.tube.identifier])
        #expect(!rig.state.browse.searching)
    }

    @Test func REQ07_AC03_검색어를_UserDefaults에_남기지_않는다() async {
        let marker = "고유표식검색어"
        let rig = await make { $0.failures["termsAI"] = M1.serverFailure }
        rig.hub.edit { $0.terms[marker] = SkillTerms(groups: [[marker]], complete: false) }
        rig.type(marker)
        await rig.advance(.seconds(3))
        rig.model.send(.selectTab(.library))
        rig.model.send(.setLibraryQuery(marker))
        await rig.advance(.seconds(3))
        #expect(rig.hub.count("termsAI") == 1)
        #expect(!rig.defaults.dictionaryRepresentation().contains { "\($0.key)=\($0.value)".contains(marker) })
    }

    // MARK: 묶음 규칙

    @Test(arguments: [
        ([["ppt"]], "pptx maker", true), ([["pt"]], "pptx maker", false), ([["ai"]], "send email", false),
        ([["인공지능", "ai"]], "send email", false), ([["인공지능", "ai"]], "ai-writer", true), ([["인공지능", "ai"]], "aider", false),
        ([["표", "sheet"]], "spreadsheet", true), ([["유튜브", "video transcript"]], "video-transcript tool", true),
        ([["음악"], ["정리", "organize"]], "organize files", false), ([["PDF"]], "Merge PDF files", true), ([], "anything", true),
        ([["부동산"]], "부동산을 찾아요", true),
    ] as [([[String]], String, Bool)])
    func REQ03_AC06_공식_거르기의_묶음_규칙(_ groups: [[String]], _ text: String, _ expected: Bool) {
        #expect(SkillSearch.matches(groups, SkillHay([text])) == expected)
    }

    @Test func REQ03_AC06_간단한_묶음도_계약의_한도를_지킨다() async {
        #expect(SkillSearch.simpleGroups(" 주식  배당 주식 ") == [["주식"], ["배당"]])
        #expect(SkillSearch.simpleGroups("a b c d e f g h").count == 6)
        #expect(SkillSearch.simpleGroups(String(repeating: "가", count: 100)).first?.first?.unicodeScalars.count == 64)
        let rig = await make { $0.failures["terms"] = SkillHubError.catalogUnavailable }
        rig.type("a b c d e f g " + String(repeating: "x", count: 100))
        await rig.advance(.seconds(1))
        // 가짜 서버는 한도를 넘으면 거절한다.
        #expect(rig.state.browse.tail == .end)
    }

    // MARK: 설치됨 탭

    @Test func REQ03_AC06_설치됨_탭도_풀이로_찾고_AI는_부르지_않는다() async {
        let rig = await make {
            $0.installed["atlas"] = [InstalledSkill(name: "blender-tools", description: "Model things.", provenance: "agent"),
                                     InstalledSkill(name: "youtube-notes", description: "Notes.", provenance: "agent"),
                                     InstalledSkill(name: "유튜브 메모", description: "", provenance: "agent")]
        }
        rig.model.send(.selectTab(.library))
        func names() -> [String] { rig.state.library.groups.flatMap(\.items).map(\.name) }
        rig.model.send(.setLibraryQuery("유튜브"))
        // 답이 오기 전에는 쓴 글로 거른다.
        #expect(names() == ["유튜브 메모"])
        await rig.advance(.milliseconds(399))
        #expect(rig.hub.count("terms") == 0)
        await rig.advance(.milliseconds(1))
        #expect(names() == ["youtube-notes", "유튜브 메모"])
        rig.model.send(.setLibraryQuery("블렌더"))
        await rig.advance(.seconds(10))
        #expect(names().isEmpty)
        #expect(rig.hub.count("terms") == 2)
        #expect(rig.hub.count("termsAI") == 0)
        rig.hub.edit { $0.failures["terms"] = SkillHubError.catalogUnavailable }
        rig.model.send(.setLibraryQuery("메모"))
        await rig.advance(.seconds(1))
        #expect(names() == ["유튜브 메모"])
        rig.model.send(.setLibraryQuery(""))
        #expect(names().count == 3)
    }

    @Test func REQ03_AC06_설치됨_탭의_늦은_풀이는_새_검색어에_쓰지_않는다() async {
        let rig = await make { $0.installed["atlas"] = [InstalledSkill(name: "youtube-notes", provenance: "agent"), InstalledSkill(name: "memo", provenance: "agent")] }
        rig.model.send(.selectTab(.library))
        rig.hub.hold("terms")
        rig.model.send(.setLibraryQuery("유튜브"))
        await rig.advance(.milliseconds(400))
        rig.model.send(.setLibraryQuery("memo"))
        rig.hub.release("terms")
        await rig.quiet()
        #expect(rig.state.library.groups.flatMap(\.items).map(\.name) == ["memo"])
    }
}
