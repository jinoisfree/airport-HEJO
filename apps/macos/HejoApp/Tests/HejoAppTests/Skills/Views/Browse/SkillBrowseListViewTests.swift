// 스킬 둘러보기 화면(실제 창)의 전체 목록 해당분: 검색칸, 풀이 줄, 목록 꼬리, 스크롤, 번역, 만 줄.
// 묶음은 `SkillBrowseViewTests`에 더한다(창 시험은 한 번에 하나씩 돈다).
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

extension SkillBrowseViewTests {
    private func focusSearch(_ window: NSWindow) async throws -> SkillInputNSTextView {
        window.makeKeyAndOrderFront(nil)
        _ = try await BrowseFixture.node(window, "skill.category.all")
        let field = try BrowseFixture.searchField(window)
        try #require(window.makeFirstResponder(field))
        return field
    }

    // MARK: 검색칸

    @Test("검색칸에 쓰면 검색어가 한 번 가고 다른 줄이 갱신돼도 글과 커서가 남으며 바깥에서 바뀐 글만 칸에 들어온다")
    func searchKeepsTextAcrossUpdates() async throws {
        let box = BrowseBox(BrowseFixture.ready(tail: .end))
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        let editor = try await focusSearch(window)
        #expect(editor.placeholder == "스킬 검색. 한글로 찾아도 돼요")
        editor.insertText("엑셀", replacementRange: editor.selectedRange())
        #expect(await waitUntil(timeout: .seconds(5)) { box.sent == [.setBrowseQuery("엑셀")] })
        #expect(box.state.query == "엑셀")

        // 설치가 진행돼 다른 줄이 바뀐다.
        box.state.groups[1].items[0].mark = .installing
        box.state.notice = "GitHub가 늦어 빼고 찾았어요"
        _ = try await BrowseFixture.node(window, "skill.browse.notice")
        await BrowseFixture.settle(window)
        #expect(window.firstResponder === editor)
        #expect(editor.string == "엑셀")
        #expect(editor.selectedRange() == NSRange(location: 2, length: 0))
        #expect(box.sent == [.setBrowseQuery("엑셀")])

        // 바깥이 검색어를 바꾸면 칸에 보이고 되보내지 않는다.
        box.state.query = "주가"
        #expect(await waitUntil(timeout: .seconds(5)) { editor.string == "주가" })
        await BrowseFixture.settle(window)
        #expect(box.sent == [.setBrowseQuery("엑셀")])

        // Esc는 지우고 한 번 알린다.
        await BrowseFixture.key(window, 53, "\u{1B}")
        #expect(await waitUntil(timeout: .seconds(5)) { editor.string.isEmpty })
        await BrowseFixture.key(window, 53, "\u{1B}")
        #expect(box.sent == [.setBrowseQuery("엑셀"), .setBrowseQuery("")])
        #expect(window.firstResponder === editor)
    }

    @Test("조합 중인 글자가 검색어로 가도 칸에 되쓰지 않아 조합이 이어진다")
    func composingTextIsNotWrittenBack() async throws {
        let box = BrowseBox(BrowseFixture.ready(tail: .end))
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        let editor = try await focusSearch(window)
        // 입력칸이 조합 중인 글까지 알리는 자리를 대신해 칸의 지금 글을 그대로 알린다.
        func report() throws { try #require(editor.delegate as? SkillInputTextArea.Coordinator).parent.text = editor.string }

        for step in ["ㅇ", "유"] {
            editor.compose([step])
            try report()
            await BrowseFixture.settle(window, 40)
        }
        editor.commitComposition("유튜")
        for step in ["ㅂ", "브"] {
            editor.compose([step])
            try report()
            await BrowseFixture.settle(window, 40)
            #expect(editor.hasMarkedText(), "\(step)에서 조합이 끊겼다")
        }
        #expect(editor.string == "유튜브")
        #expect(box.state.query == "유튜브")
        // 다른 줄이 갱신돼 다시 그려도 조합이 이어진다.
        box.state.groups[1].items[0].mark = .installing
        box.state.wording = .looking
        _ = try await BrowseFixture.node(window, "skill.browse.wording")
        await BrowseFixture.settle(window)
        #expect(editor.hasMarkedText())
        #expect(editor.string == "유튜브")
        editor.commitComposition("브")
        await BrowseFixture.settle(window)
        #expect(editor.string == "유튜브")
        #expect(box.count(.setBrowseQuery("유튜브")) == 1, "같은 글을 두 번 보냈다: \(box.sent)")
        #expect(box.sent.allSatisfy { if case .setBrowseQuery = $0 { true } else { false } })
    }

    @Test("검색칸에서 Enter를 두 번 눌러도 찾기만 두 번 가고 고르기·설치는 없으며 초점이 검색칸에 남는다")
    func enterStaysInSearch() async throws {
        let box = BrowseBox(BrowseFixture.ready(tail: .end))
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        let editor = try await focusSearch(window)
        editor.insertText("엑셀", replacementRange: editor.selectedRange())
        #expect(await waitUntil(timeout: .seconds(5)) { box.sent == [.setBrowseQuery("엑셀")] })
        box.sent = []
        await BrowseFixture.enter(window)
        await BrowseFixture.enter(window)
        await BrowseFixture.settle(window)
        #expect(box.sent == [.submitQuery, .submitQuery])
        #expect(window.firstResponder === editor)
        #expect(editor.string == "엑셀")
        #expect(box.state.selectedID == nil)
    }

    // MARK: 풀이 줄과 꼬리

    @Test("풀이 줄과 결과가 많다는 안내가 상태대로 보이고 버튼이 맞는 일을 보낸다")
    func wordingLine() async throws {
        let box = BrowseBox(BrowseFixture.ready())
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        _ = try await BrowseFixture.node(window, "skill.category.all")
        #expect(RowInteraction.find(window, identifier: "skill.browse.wording").isEmpty)
        #expect(RowInteraction.find(window, identifier: "skill.browse.many").isEmpty)

        box.state.wording = .looking
        #expect(await BrowseFixture.shows(window, "더 알맞은 말을 찾는 중이에요"))
        box.state.wording = .found([SkillWordMeaning(word: "유튜브", english: ["youtube", "video transcript"])])
        #expect(await BrowseFixture.shows(window, "유튜브 → youtube, video transcript로 찾았어요"))
        let short = try await BrowseFixture.node(window, "skill.browse.wording").frame

        // 아주 길어도 두 줄까지만 차지하고 전체는 VoiceOver와 도움말에 있다.
        let many = (0..<6).map { word in SkillWordMeaning(word: "낱말\(word)", english: (0..<8).map { "english \(word) \($0)" }) }
        box.state.wording = .found(many)
        let full = try #require(SkillBrowseRules.foundLine(many))
        #expect(await BrowseFixture.shows(window, full))
        let long = try await BrowseFixture.node(window, "skill.browse.wording")
        #expect(long.frame.height > short.height && long.frame.height < short.height * 2.5)
        #expect(long.help == full)
        try await BrowseFixture.evidence(window, "skill-wording-long")

        box.state.wording = .failed
        #expect(await BrowseFixture.shows(window, "한글로만 찾았어요"))
        try await BrowseFixture.press(window, "skill.browse.wording.retry", box: box, expect: [.retryTerms])
        box.state.wording = .better
        #expect(await BrowseFixture.missing(window, "skill.browse.wording.retry"))
        let better = try await BrowseFixture.node(window, "skill.browse.better").label
        #expect(better == "더 알맞은 결과 보기")
        try await BrowseFixture.press(window, "skill.browse.better", box: box, expect: [.applyBetterResults])

        box.state.wording = .none
        box.state.manyResults = true
        #expect(await BrowseFixture.shows(window, "결과가 많아요. 낱말을 더 넣으면 찾기 쉬워요"))
        #expect(await BrowseFixture.missing(window, "skill.browse.wording"))
    }

    @Test("목록 끝과 빈 화면 모두에 꼬리 문구와 버튼이 상태대로 보인다", arguments: [false, true])
    func tailInListAndEmpty(empty: Bool) async throws {
        var state = BrowseFixture.ready(groups: empty ? [] : [BrowseFixture.sample[1]])
        state.query = "엑셀"
        let box = BrowseBox(state)
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        _ = try await BrowseFixture.node(window, "skill.category.all")
        #expect(RowInteraction.find(window, identifier: "skill.browse.tail").isEmpty)

        box.state.tail = .preparing
        #expect(await BrowseFixture.shows(window, "전체 스킬 목록을 받는 중이에요. 공식 스킬은 지금 쓸 수 있어요"))
        #expect(RowInteraction.find(window, identifier: "skill.browse.tail.retry").isEmpty)
        box.state.tail = .failed("서버가 답하지 않아요")
        #expect(await BrowseFixture.shows(window, "서버가 답하지 않아요"))
        try await BrowseFixture.press(window, "skill.browse.tail.retry", box: box, expect: [.retryCatalog])
        // 실패했을 때도 다른 길을 함께 보인다.
        box.state.offersHermes = true
        try await BrowseFixture.press(window, "skill.browse.hermes", box: box, expect: [.searchHermes])
        _ = try await BrowseFixture.node(window, "skill.browse.tail.retry")

        box.state.tail = .unsupported
        #expect(await BrowseFixture.shows(window, "플러그인을 업데이트하면 전체 스킬 목록을 볼 수 있어요"))
        #expect(await BrowseFixture.missing(window, "skill.browse.tail.retry"))
        box.state.offersHermes = false
        box.state.offersEverywhere = true
        try await BrowseFixture.press(window, "skill.browse.everywhere", box: box, expect: [.selectSection(.all)])
        box.state.offersEverywhere = false
        box.state.tail = .loading
        #expect(await BrowseFixture.shows(window, empty ? "찾는 중이에요" : "불러오는 중이에요"))
        box.state.tail = .end
        #expect(await BrowseFixture.shows(window, empty ? "‘엑셀’에 맞는 스킬이 없어요" : "다 봤어요"))
        #expect(await BrowseFixture.missing(window, "skill.browse.everywhere"))
    }

    // MARK: 스크롤

    @Test("손으로 스크롤해야 알리고 끝에 가까워지면 다음 쪽을 읽으며 새 검색 결과는 맨 위부터 보인다")
    func scrollingTellsAndLoads() async throws {
        let box = BrowseBox(BrowseFixture.ready(groups: [BrowseFixture.catalog(0..<100)]))
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        window.makeKeyAndOrderFront(nil)
        let first = BrowseFixture.catalog(0..<1).items[0].id
        _ = try await BrowseFixture.node(window, "skill.row.\(first)")
        await BrowseFixture.settle(window)
        #expect(box.sent.isEmpty, "처음 그릴 때는 아무것도 보내지 않는다")

        // 화살표 키가 목록을 옮긴 것은 스크롤이 아니다.
        try await BrowseFixture.press(window, "skill.row.\(first)", box: box, expect: [.select(itemID: first)])
        let scroll = try BrowseFixture.listScroll(window)
        for _ in 0..<20 { await BrowseFixture.down(window, wait: 20) }
        await BrowseFixture.settle(window)
        #expect(scroll.contentView.bounds.minY > 100, "고른 줄을 따라 목록이 움직이지 않았다")
        #expect(box.count(.listScrolled) == 0)
        #expect(box.count(.loadMore) == 0)

        try await BrowseFixture.wheel(window, 200)
        try await BrowseFixture.wheel(window, 200)
        #expect(box.count(.listScrolled) == 1)
        for _ in 0..<40 where box.count(.loadMore) == 0 { try await BrowseFixture.wheel(window, 400) }
        #expect(box.count(.loadMore) == 1)
        // 끝까지 가기 전에 부른다.
        let document = try #require(scroll.documentView)
        #expect(scroll.contentView.bounds.maxY < document.frame.height - 500)
        let seen = scroll.contentView.bounds.minY
        box.state.groups[0].items += BrowseFixture.catalog(100..<200).items
        await BrowseFixture.settle(window)
        #expect(abs(scroll.contentView.bounds.minY - seen) < 1, "이어 붙은 뒤 보던 자리가 움직였다")
        #expect(box.count(.loadMore) == 1)
        #expect(box.count(.listScrolled) == 1)

        // 새 검색 결과.
        box.state.query = "유튜브"
        box.state.searching = true
        await BrowseFixture.settle(window)
        box.state.groups = [BrowseFixture.catalog(0..<100, prefix: "video")]
        box.state.searching = false
        #expect(await waitUntil(timeout: .seconds(5)) {
            window.contentView?.layoutSubtreeIfNeeded()
            return scroll.contentView.bounds.minY <= 0.5
        })
        await BrowseFixture.settle(window)
        #expect(box.count(.listScrolled) == 1, "맨 위로 옮긴 것은 스크롤이 아니다")
        try await BrowseFixture.wheel(window, 200)
        #expect(box.count(.listScrolled) == 2)
    }

    // MARK: 번역

    @Test("이름과 설명을 번역해 원래 이름과 함께 보이고 원문이면 번역하지 않으며 설명이 없는 줄은 저장소를 보인다")
    func translatedRows() async throws {
        let video = BrowseFixture.item("video-summary", summary: "Summarize videos", source: "ClawHub",
                                       needsTranslation: true, translatesName: true)
        let bare = BrowseFixture.item("whisper", summary: "", source: "ClawHub", repo: "example/whisper")
        var state = BrowseFixture.ready(groups: [SkillGroup(id: "catalog", title: "전체 목록", items: [video, bare], count: 109_171)])
        state.language = .original
        let translator = BrowseTranslator(words: ["video summary": "영상 요약", "Summarize videos": "영상을 줄여요"])
        let box = BrowseBox(state, translator: translator)
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }

        let original = try await BrowseFixture.node(window, "skill.row.\(video.id)").label
        #expect(original == "video-summary, ClawHub, 설치 안 됨")
        await BrowseFixture.settle(window)
        #expect(await translator.sent.isEmpty)
        let bareLabel = try await BrowseFixture.node(window, "skill.row.\(bare.id)").label
        #expect(bareLabel == "whisper, ClawHub, example/whisper, 설치 안 됨")
        #expect(BrowseFixture.texts(window).contains("전체 목록, 109,171개"))

        box.state.language = .korean
        #expect(await BrowseFixture.shows(window, "영상 요약, video-summary, ClawHub, 설치 안 됨"))
        let install = try await BrowseFixture.node(window, "skill.install.\(video.id)").label
        #expect(install == "영상 요약 설치")
        #expect(Set(await translator.sent) == [SkillNameTranslation.source(video.name) ?? video.name, "Summarize videos"])

        box.state.language = .original
        #expect(await BrowseFixture.shows(window, "video-summary, ClawHub, 설치 안 됨"))
        #expect(!BrowseFixture.texts(window).contains { $0.contains("영상 요약") })
    }

    // MARK: 많은 줄

    @Test("만 줄에서도 보이는 줄만 만들고 화살표 키와 Return이 바로 듣는다")
    func tenThousandRows() async throws {
        let official = SkillGroup(id: "official", title: "공식 장터", items: (0..<142).map {
            BrowseFixture.item("official-\($0)", title: "공식 \($0)", summary: "Official helper \($0)", needsTranslation: true)
        })
        let catalog = BrowseFixture.catalog(0..<9_858, translates: true)
        let translator = BrowseTranslator()
        let box = BrowseBox(BrowseFixture.ready(groups: [official, catalog]), translator: translator)
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        window.makeKeyAndOrderFront(nil)
        let all = (official.items + catalog.items).map(\.id)
        #expect(all.count == 10_000)
        _ = try await BrowseFixture.node(window, "skill.row.\(all[0])")
        await BrowseFixture.settle(window, 400)
        // 줄은 만들어질 때 자기 설명의 번역을 부탁하므로, 번역기가 받은 글 수가 만든 줄 수다.
        let built = await translator.sent.count
        #expect(built > 0 && built < 60, "만든 줄 \(built)")
        #expect(BrowseFixture.rowIDs(window).count < 60)
        #expect(box.sent.isEmpty)

        try await BrowseFixture.press(window, "skill.row.\(all[0])", box: box, expect: [.select(itemID: all[0])])
        box.sent = []
        let clock = ContinuousClock()
        let took = await clock.measure {
            for _ in 0..<30 {
                await BrowseFixture.down(window, wait: 0)
                window.contentView?.layoutSubtreeIfNeeded()
            }
        }
        print("만 줄 화살표 30번: \(took), 처음 만든 줄 \(built)")
        #expect(box.sent == (1...30).map { .select(itemID: all[$0]) })
        #expect(took < .seconds(3), "한 번에 0.1초를 넘는다")
        await BrowseFixture.settle(window)
        #expect(await translator.sent.count < 120)

        // 위로 옮긴 줄이 위에 붙은 묶음 제목에 가리지 않는다.
        for _ in 0..<20 { await BrowseFixture.up(window, wait: 10) }
        await BrowseFixture.settle(window)
        let chosen = try await BrowseFixture.node(window, "skill.row.\(all[10])")
        #expect(chosen.isSelected)
        let header = try #require(RowInteraction.nodes(window).first { $0.text == "공식 장터, 142개" && $0.identifier != "skill.section.official" })
        #expect(chosen.frame.maxY <= header.frame.minY + 1, "고른 줄 \(chosen.frame)이 제목 \(header.frame)에 가린다")

        box.sent = []
        await BrowseFixture.enter(window)
        #expect(box.sent == [.install(itemID: all[10])])

        // 고른 줄이 없을 때 위로 가면 만 번째 줄이다. 거기까지 한 번에 가도 사이의 줄을 다 만들지 않는다.
        box.state.selectedID = nil
        await BrowseFixture.settle(window)
        box.sent = []
        await BrowseFixture.up(window)
        #expect(box.sent.first == .select(itemID: all[9_999]))
        let last = try await BrowseFixture.node(window, "skill.row.\(all[9_999])")
        #expect(last.isSelected)
        await BrowseFixture.settle(window, 300)
        #expect(box.count(.loadMore) == 1)
        #expect(box.count(.listScrolled) == 0)
        let total = await translator.sent.count
        #expect(total < 400, "만든 줄 \(total)")
    }
}
