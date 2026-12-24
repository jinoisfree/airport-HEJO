// 스킬 장터 V1 갈래(둘러보기 화면과 설치 안내판)의 T5 해당분: 규칙과 버튼.
// 기대값은 1차 핸드오프(skill-market) 4절 표와 전체 목록 핸드오프(skill-catalog) 6.1절에서 가져온다.
// 목록 스크롤·검색칸·번역·많은 줄은 `SkillBrowseListViewTests.swift`가 같은 묶음에 더한다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

// MARK: 규칙

@MainActor
@Suite("스킬 둘러보기 규칙")
struct SkillBrowseRulesTests {
    private func plain(_ text: String) -> SkillLineShown { SkillLineShown(text: text, translated: false) }
    private func korean(_ text: String) -> SkillLineShown { SkillLineShown(text: text, translated: true) }
    private func text(_ item: SkillItem) -> SkillRowText {
        SkillBrowseRules.text(item, name: plain(item.name), summary: plain(item.summary))
    }

    @Test("상태마다 목록 자리에 보일 것이 정해진다")
    func contentPerState() {
        var state = SkillBrowseState()
        #expect(SkillBrowseRules.content(state) == .loading)
        state.phase = .loading
        #expect(SkillBrowseRules.content(state) == .loading)
        state.phase = .failed("연결이 끊겼어요")
        #expect(SkillBrowseRules.content(state) == .failed("연결이 끊겼어요"))

        state = BrowseFixture.ready()
        #expect(SkillBrowseRules.content(state) == .list)
        state.searching = true
        #expect(SkillBrowseRules.content(state) == .list)

        state = BrowseFixture.ready(groups: [])
        state.query = " 엑셀 "
        #expect(SkillBrowseRules.content(state) == .empty(query: "엑셀"))
        // 빈 묶음만 있어도 결과 없음이다.
        state.groups = [SkillGroup(id: "g", title: "생산성", items: [])]
        #expect(SkillBrowseRules.content(state) == .empty(query: "엑셀"))
        for tail in [SkillListTail.end, .preparing, .failed("이유"), .unsupported] {
            state.tail = tail
            #expect(SkillBrowseRules.content(state) == .empty(query: "엑셀"))
        }
        state.tail = .loading
        #expect(SkillBrowseRules.content(state) == .searching)
        state.tail = .none
        state.searching = true
        #expect(SkillBrowseRules.content(state) == .searching)
    }

    @Test("설치 표시마다 설치 버튼 또는 상태 글이 정해지고 VoiceOver 이름에 들어간다")
    func trailingPerMark() {
        #expect(SkillBrowseRules.trailing(.none) == .install)
        let words: [(SkillInstallMark, String)] = [
            (.installing, "설치 중"), (.checking, "확인 중"), (.installed, "설치됨"), (.disabled, "꺼짐"), (.blocked, "차단됨"),
            (.conflict, "같은 이름 있음"),
        ]
        for (mark, word) in words {
            guard case let .status(shown, _, busy) = SkillBrowseRules.trailing(mark) else {
                Issue.record("\(mark)에 설치 버튼이 보인다")
                continue
            }
            #expect(shown == word)
            #expect(busy == (mark == .installing || mark == .checking))
            let item = BrowseFixture.item("stocks", title: "주가 보기", mark: mark, source: "GitHub")
            #expect(SkillBrowseRules.rowLabel(item, text: text(item)) == "주가 보기, stocks, GitHub, \(word)")
        }
        let item = BrowseFixture.item("stocks")
        #expect(SkillBrowseRules.rowLabel(item, text: text(item)) == "stocks, 설치 안 됨")
    }

    @Test("이름이 번역됐을 때만 원래 이름을 옆에 두고 자동 번역 표시는 한 번만 정해진다")
    func rowTextWithTranslation() {
        let item = BrowseFixture.item("video-summary", summary: "Summarize videos", source: "ClawHub", repo: "example/tools")
        #expect(SkillBrowseRules.text(item, name: plain("video summary"), summary: plain(item.summary))
            == SkillRowText(title: "video-summary", name: nil, summary: "Summarize videos", tag: nil))
        #expect(SkillBrowseRules.text(item, name: korean("영상 요약"), summary: plain(item.summary))
            == SkillRowText(title: "영상 요약", name: "video-summary", summary: "Summarize videos", tag: .title))
        #expect(SkillBrowseRules.text(item, name: plain(item.name), summary: korean("영상을 줄여요"))
            == SkillRowText(title: "video-summary", name: nil, summary: "영상을 줄여요", tag: .summary))
        let both = SkillBrowseRules.text(item, name: korean("영상 요약"), summary: korean("영상을 줄여요"))
        #expect(both == SkillRowText(title: "영상 요약", name: "video-summary", summary: "영상을 줄여요", tag: .summary))
        #expect(SkillBrowseRules.rowLabel(item, text: both) == "영상 요약, video-summary, ClawHub, 설치 안 됨")
        // 쉬운 설명이 있는 공식 스킬은 한글 이름과 원래 이름이 그대로다.
        let official = BrowseFixture.item("stocks", title: "주가 보기", summary: "주식 값을 찾아 줘요.")
        #expect(text(official) == SkillRowText(title: "주가 보기", name: "stocks", summary: "주식 값을 찾아 줘요.", tag: nil))
    }

    @Test("설명이 없으면 저장소로 가르고 VoiceOver 이름에도 저장소를 넣는다")
    func rowTextWithoutSummary() {
        let item = BrowseFixture.item("whisper", summary: " ", source: "ClawHub", repo: "example/whisper")
        #expect(text(item).summary == "설명이 없는 스킬이에요 · example/whisper")
        #expect(SkillBrowseRules.rowLabel(item, text: text(item)) == "whisper, ClawHub, example/whisper, 설치 안 됨")
        for repo in [nil, ""] as [String?] {
            let bare = BrowseFixture.item("whisper", summary: "", source: "ClawHub", repo: repo)
            #expect(text(bare).summary == "설명이 없는 스킬이에요")
            #expect(SkillBrowseRules.rowLabel(bare, text: text(bare)) == "whisper, ClawHub, 설치 안 됨")
        }
        // 이름만 번역되면 표시는 이름 줄에 붙는다(앱이 쓴 글 옆에 붙이지 않는다).
        #expect(SkillBrowseRules.text(item, name: korean("받아쓰기"), summary: plain("")).tag == .title)
    }

    @Test("풀이 줄은 풀린 낱말만 이어 적고 수에는 쉼표를 넣는다")
    func wordingAndCounts() {
        #expect(SkillBrowseRules.foundLine([SkillWordMeaning(word: "유튜브", english: ["youtube", "video transcript"])])
            == "유튜브 → youtube, video transcript로 찾았어요")
        #expect(SkillBrowseRules.foundLine([
            SkillWordMeaning(word: "유튜브", english: ["youtube"]), SkillWordMeaning(word: "요약", english: ["summary", "digest"]),
        ]) == "유튜브 → youtube · 요약 → summary, digest로 찾았어요")
        #expect(SkillBrowseRules.foundLine([SkillWordMeaning(word: "유튜브", english: [])]) == nil)
        #expect(SkillBrowseRules.foundLine([]) == nil)
        #expect(SkillBrowseRules.count(109_313) == "109,313")
        #expect(SkillBrowseRules.count(1_260) == "1,260")
        #expect(SkillBrowseRules.count(0) == "0")
    }

    @Test("목록 끝의 문구와 다시 시도, 빈 화면의 문구가 상태마다 정해진다")
    func tailAndEmptyWords() {
        #expect(SkillBrowseRules.tailLine(.none) == nil)
        #expect(SkillBrowseRules.tailLine(.loading) == SkillTailLine(text: "불러오는 중이에요", busy: true))
        #expect(SkillBrowseRules.tailLine(.end) == SkillTailLine(text: "다 봤어요"))
        let preparing = "전체 스킬 목록을 받는 중이에요. 공식 스킬은 지금 쓸 수 있어요"
        #expect(SkillBrowseRules.tailLine(.preparing) == SkillTailLine(text: preparing, busy: true))
        #expect(SkillBrowseRules.tailLine(.failed("시간이 넘었어요")) == SkillTailLine(text: "시간이 넘었어요", retries: true))
        #expect(SkillBrowseRules.tailLine(.failed(""))?.text.isEmpty == false)
        #expect(SkillBrowseRules.tailLine(.unsupported)?.retries == false)
        #expect(SkillBrowseRules.tailLine(.unsupported)?.text.contains("플러그인을 업데이트") == true)

        #expect(SkillBrowseRules.emptyTitle(query: "엑셀", tail: .end) == "‘엑셀’에 맞는 스킬이 없어요")
        #expect(SkillBrowseRules.emptyDetail(query: "엑셀", tail: .end) == "다른 낱말로 찾아보세요.")
        #expect(SkillBrowseRules.emptyTitle(query: "", tail: .none) == "여기에는 스킬이 없어요")
        #expect(SkillBrowseRules.emptyDetail(query: "", tail: .none) == nil)
        // 전체 목록을 아직 못 봤으면 없다고 하지 않는다.
        #expect(SkillBrowseRules.emptyTitle(query: "엑셀", tail: .preparing) == "아직 ‘엑셀’에 맞는 스킬을 찾지 못했어요")
        #expect(SkillBrowseRules.emptyDetail(query: "엑셀", tail: .preparing) == preparing)
        #expect(SkillBrowseRules.emptyDetail(query: "", tail: .failed("시간이 넘었어요")) == "시간이 넘었어요")
    }

    @Test("안내판 상태 단어는 BOARDING·DEPARTED·DELAYED뿐이고 끝난 기록만 지울 수 있다")
    func boardWordsAndDismiss() {
        let boarding = BrowseFixture.job("암기 카드", .boarding, "설치 중")
        let checking = BrowseFixture.job("암기 카드", .checking, "확인 중")
        let departed = BrowseFixture.job("암기 카드", .departed, "설치 완료")
        let delayed = BrowseFixture.job("암기 카드", .delayed, "설치 실패")
        #expect(SkillJobBoardRules.statusLine(boarding) == "BOARDING · 설치 중")
        #expect(SkillJobBoardRules.statusLine(checking) == "BOARDING · 확인 중")
        #expect(SkillJobBoardRules.statusLine(departed) == "DEPARTED · 설치 완료")
        #expect(SkillJobBoardRules.statusLine(delayed) == "DELAYED · 설치 실패")
        #expect(SkillJobBoardRules.rowLabel(departed) == "암기 카드, 헤드, DEPARTED · 설치 완료")
        #expect([boarding, checking, departed, delayed].map(SkillJobBoardRules.canDismiss) == [false, false, true, true])
        for job in [boarding, checking, departed, delayed] {
            #expect(String(BoardText.statusCells(job.phase.word)).trimmingCharacters(in: .whitespaces) == job.phase.word)
            #expect(!SkillJobBoardRules.statusLine(job).contains("ARRIVED"))
        }
        #expect(SkillJobBoardView.ink(.boarding) == BoardDisplayKind.boarding.boardInk)
        #expect(SkillJobBoardView.ink(.delayed) == BoardDisplayKind.error.boardInk)
    }

    @Test("안내판은 비면 아무것도 그리지 않고 3줄까지만 늘어난다")
    func boardHeight() {
        func height(_ count: Int) -> CGFloat {
            let jobs = (0..<count).map { BrowseFixture.job("스킬 \($0)", .boarding, "설치 중") }
            return ViewProbe.fittingHeight(of: SkillJobBoardView(jobs: jobs, send: { _ in }), width: 500)
        }
        #expect(height(0) == 0)
        #expect(abs(height(1) - CGFloat(58)) < 0.5)
        #expect(abs(height(3) - CGFloat(142)) < 0.5)
        #expect(abs(height(7) - CGFloat(142)) < 0.5)
    }
}

@MainActor
@Suite("스킬 둘러보기 목록 기억")
struct SkillBrowseTrackerTests {
    typealias Reaction = SkillBrowseTracker.Reaction

    /// 화면처럼 값을 넣고, 바뀌었으면 반응을 돌려준다.
    @MainActor private final class Rig {
        let tracker = SkillBrowseTracker()
        var moment: SkillBrowseTracker.Moment
        var state: SkillBrowseState
        init(_ state: SkillBrowseState) {
            self.state = state
            moment = tracker.update(state)
        }
        @discardableResult func change(_ edit: (inout SkillBrowseState) -> Void) -> Reaction {
            edit(&state)
            let next = tracker.update(state)
            defer { moment = next }
            return next == moment ? Reaction() : tracker.changed(from: moment, to: next)
        }
    }

    private func rig(_ count: Int = 100, prefix: String = "tool") -> Rig {
        Rig(BrowseFixture.ready(groups: [BrowseFixture.catalog(0..<count, prefix: prefix)]))
    }
    private func id(_ index: Int, prefix: String = "tool") -> String { "hub:official/\(prefix)-\(index)" }

    @Test("화살표 키는 묶음을 넘어 옆 줄로 가고 Return은 설치 버튼이 있는 줄만 설치한다")
    func keyboardTargets() {
        let rig = Rig(BrowseFixture.ready())
        let tracker = rig.tracker
        let ids = BrowseFixture.sample.flatMap(\.items).map(\.id)
        #expect(tracker.neighbor(of: nil, step: 1) == ids.first)
        #expect(tracker.neighbor(of: nil, step: -1) == ids.last)
        #expect(tracker.neighbor(of: ids[0], step: 1) == ids[1])
        #expect(tracker.neighbor(of: ids[3], step: 1) == ids[4])
        #expect(tracker.neighbor(of: ids[0], step: -1) == ids[0])
        #expect(tracker.neighbor(of: ids.last, step: 1) == ids.last)
        #expect(tracker.neighbor(of: "없는 줄", step: 1) == ids.first)
        #expect(tracker.installTarget(nil) == nil)
        #expect(tracker.installTarget(ids[1]) == ids[1])
        #expect(tracker.installTarget(ids[2]) == nil)
        rig.change { $0.groups = [SkillGroup(id: "g", title: "빈 묶음", items: [])] }
        #expect(tracker.neighbor(of: nil, step: 1) == nil)
        #expect(tracker.groups.isEmpty)
    }

    @Test("줄을 고르거나 글이 바뀌어도 줄을 다시 셈하지 않는다")
    func versionFollowsRowsOnly() {
        let rig = rig()
        let first = rig.moment.version
        rig.change { $0.selectedID = self.id(3) }
        rig.change { $0.query = "유튜브"; $0.searching = true }
        #expect(rig.moment.version == first)
        rig.change { $0.groups[0].items[3].mark = .installing }
        #expect(rig.moment.version == first + 1)
        #expect(rig.tracker.installTarget(id(3)) == nil)
    }

    @Test("끝에서 30줄 앞이 보이면 쪽마다 한 번 읽고 끝·실패·준비 중에는 읽지 않는다")
    func loadMoreNearEnd() {
        let rig = rig()
        #expect(!rig.tracker.appeared(id(0)))
        #expect(!rig.tracker.appeared(id(69)))
        #expect(rig.tracker.appeared(id(70)))
        #expect(!rig.tracker.appeared(id(71)))
        #expect(rig.change { $0.tail = .loading } == Reaction())
        // 새 쪽이 오면 다시 센다.
        #expect(rig.change { $0.tail = .none; $0.groups[0].items += BrowseFixture.catalog(100..<200).items } == Reaction())
        #expect(!rig.tracker.appeared(id(99)))
        #expect(rig.tracker.appeared(id(170)))
        // 겹치는 줄이 많아 조금만 늘면 이미 보이는 줄로 바로 다음 쪽을 읽는다.
        #expect(rig.change { $0.groups[0].items += BrowseFixture.catalog(200..<203).items } == Reaction(loadsMore: false))
        #expect(rig.tracker.appeared(id(180)))
        #expect(rig.change { $0.groups[0].items += BrowseFixture.catalog(203..<205).items } == Reaction(loadsMore: true))
        for tail in [SkillListTail.end, .failed("이유"), .preparing, .unsupported] {
            #expect(rig.change { $0.tail = tail; $0.groups[0].items.removeLast() }.loadsMore == false)
            #expect(!rig.tracker.appeared(id(195)))
        }
        // 다시 읽을 수 있게 되면 보이던 줄로 이어 읽는다.
        #expect(rig.change { $0.tail = .none }.loadsMore)
        // 찾는 중에는 앞의 결과다.
        #expect(rig.change { $0.searching = true }.loadsMore == false)
        #expect(!rig.tracker.appeared(id(196)))
    }

    @Test("사라진 줄은 다음 쪽을 읽게 하지 않는다")
    func disappearedRowsDoNotLoad() {
        let rig = rig()
        #expect(rig.tracker.appeared(id(95)))
        rig.tracker.disappeared(id(95))
        #expect(rig.change { $0.groups[0].items.removeLast() } == Reaction())
    }

    @Test("스크롤은 한 결과에 한 번만 알리고 새 결과가 오면 다시 알린다")
    func scrollToldOncePerResult() {
        let rig = rig()
        #expect(rig.tracker.userScrolled())
        #expect(!rig.tracker.userScrolled())
        // 쪽이 이어 붙는 것은 같은 결과다.
        rig.change { $0.tail = .loading }
        rig.change { $0.tail = .none; $0.groups[0].items += BrowseFixture.catalog(100..<200).items }
        #expect(!rig.tracker.userScrolled())
        rig.change { $0.query = "유튜브"; $0.searching = true }
        #expect(!rig.tracker.userScrolled(), "찾는 중에 보이는 것은 앞의 결과다")
        rig.change { $0.searching = false; $0.groups = [BrowseFixture.catalog(0..<50, prefix: "video")] }
        #expect(rig.tracker.userScrolled())
        #expect(!rig.tracker.userScrolled())
        rig.change { $0.groups = [BrowseFixture.catalog(0..<50, prefix: "clip")] }
        #expect(rig.tracker.userScrolled())
    }

    @Test("새 검색 결과만 맨 위로 옮기고 이어 붙기·설치 표시·목록 판 바뀜은 보던 자리를 지킨다")
    func topOnlyForNewResults() {
        let rig = rig()
        #expect(!rig.change { $0.groups[0].items += BrowseFixture.catalog(100..<200).items }.scrollsToTop)
        #expect(!rig.change { $0.groups[0].items[0].mark = .installed }.scrollsToTop)
        #expect(!rig.change { $0.groups = [BrowseFixture.catalog(1..<150)] }.scrollsToTop)

        #expect(!rig.change { $0.query = "유튜브" }.scrollsToTop)
        _ = rig.tracker.userScrolled()
        #expect(rig.change { $0.groups = [BrowseFixture.catalog(0..<50, prefix: "video")] }.scrollsToTop)
        #expect(!rig.change { $0.groups[0].items += BrowseFixture.catalog(50..<100, prefix: "video").items }.scrollsToTop)

        // 같은 결과가 나와 줄이 그대로여도 찾기가 끝나면 맨 위부터 본다.
        rig.change { $0.query = "유튜브 "; $0.searching = true }
        #expect(rig.change { $0.searching = false }.scrollsToTop)

        // `더 알맞은 결과 보기`는 검색어가 그대로여도 새 결과다.
        _ = rig.tracker.userScrolled()
        rig.tracker.expectResult()
        #expect(rig.change { $0.groups = [BrowseFixture.catalog(0..<50, prefix: "clip")] }.scrollsToTop)

        rig.change { $0.section = .source("github"); $0.searching = true }
        #expect(rig.change { $0.searching = false; $0.groups = [BrowseFixture.catalog(0..<9, prefix: "hub")] }.scrollsToTop)
    }
}

// MARK: 실제 창

@MainActor
@Suite("스킬 둘러보기 화면", .serialized, .oneWindow)
struct SkillBrowseViewTests {
    @Test("줄 전체는 고르기, 설치 버튼은 설치만 한 번 보내고 상태가 있는 줄에는 설치 버튼이 없다")
    func rowSelectsAndInstallButtonInstalls() async throws {
        let box = BrowseBox(BrowseFixture.ready())
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        let card = BrowseFixture.sample[1].items[0]
        let installed = BrowseFixture.sample[1].items[1]

        let row = try await BrowseFixture.node(window, "skill.row.\(card.id)")
        #expect(row.label == "암기 카드, memento-flashcards, 설치 안 됨")
        let button = try await BrowseFixture.node(window, "skill.install.\(card.id)")
        #expect(button.label == "암기 카드 설치")
        // 설치 버튼은 줄 안에 있지만 줄의 가운데(고르기 자리)와 겹치지 않는다.
        #expect(row.frame.contains(button.frame))
        #expect(!button.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY)))

        try await BrowseFixture.press(window, "skill.install.\(card.id)", box: box, expect: [.install(itemID: card.id)])
        try await BrowseFixture.press(window, "skill.row.\(card.id)", box: box, expect: [.select(itemID: card.id)])
        #expect(await waitUntil(timeout: .seconds(5)) {
            RowInteraction.find(window, identifier: "skill.row.\(card.id)").first?.isSelected == true
        })

        let installedRow = try await BrowseFixture.node(window, "skill.row.\(installed.id)")
        #expect(installedRow.label == "구글 문서 도구, google-workspace, 설치됨")
        // 설치됨 체크나 진행 표시 때문에 고른 줄·다른 요소로 읽히지 않는다.
        let rows = RowInteraction.nodes(window).filter { $0.identifier?.hasPrefix("skill.row.") == true }
        #expect(rows.filter(\.isSelected).compactMap(\.identifier) == ["skill.row.\(card.id)"])
        #expect(rows.allSatisfy { $0.role == "AXButton" })
        for item in BrowseFixture.sample.flatMap(\.items) where item.mark != .none {
            #expect(RowInteraction.find(window, identifier: "skill.install.\(item.id)").isEmpty)
            let label = try await BrowseFixture.node(window, "skill.row.\(item.id)").label ?? ""
            guard case let .status(word, _, _) = SkillBrowseRules.trailing(item.mark) else { continue }
            #expect(label.hasSuffix(word))
        }
        try await BrowseFixture.press(window, "skill.row.\(installed.id)", box: box, expect: [.select(itemID: installed.id)])
        #expect(await waitUntil(timeout: .seconds(5)) {
            RowInteraction.find(window, identifier: "skill.row.\(card.id)").first?.isSelected == false
        })

        // 출처 표시와 묶음 제목이 그려진다.
        let texts = BrowseFixture.texts(window)
        #expect(texts.contains("생산성, 3개"))
        #expect(texts.contains { $0.contains("GitHub") })
    }

    @Test("왼쪽에서 전체·분류·출처를 누르면 맞는 일이 한 번 가고 머리글은 누를 수 없다")
    func sections() async throws {
        let box = BrowseBox(BrowseFixture.ready())
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }

        let all = try await BrowseFixture.node(window, "skill.category.all")
        #expect(all.label == "전체, 109,313개")
        #expect(all.frame.width <= SkillBrowseRules.navWidth)
        let official = try await BrowseFixture.node(window, "skill.section.official")
        #expect(official.text == "공식 장터, 142개")
        #expect(official.role == "AXHeading")
        let sources = try await BrowseFixture.node(window, "skill.section.sources")
        #expect(sources.text == "출처")
        #expect(sources.role == "AXHeading")
        // 위에서부터 전체, 공식 장터와 분류, 출처 차례다(AppKit 좌표라 위가 크다).
        var tops: [CGFloat] = []
        for id in ["skill.category.all", "skill.section.official", "skill.category.productivity", "skill.category.research",
                   "skill.section.sources", "skill.source.clawhub", "skill.source.github"] {
            tops.append(try await BrowseFixture.node(window, id).frame.maxY)
        }
        #expect(tops == tops.sorted(by: >))

        try await BrowseFixture.press(window, "skill.section.official", box: box, expect: [])
        try await BrowseFixture.press(window, "skill.section.sources", box: box, expect: [])
        try await BrowseFixture.press(window, "skill.category.research", box: box, expect: [.selectSection(.category("research"))])
        try await BrowseFixture.press(window, "skill.source.github", box: box, expect: [.selectSection(.source("github"))])
        // 이미 고른 칸은 다시 보내지 않는다. 고른 칸은 하나뿐이다.
        try await BrowseFixture.press(window, "skill.category.all", box: box, expect: [])
        box.state.section = .source("github")
        #expect(await waitUntil(timeout: .seconds(5)) {
            RowInteraction.find(window, identifier: "skill.source.github").first?.isSelected == true
        })
        let chosen = RowInteraction.nodes(window).filter { node in
            node.isSelected && (node.identifier?.hasPrefix("skill.category.") == true || node.identifier?.hasPrefix("skill.source.") == true)
        }
        #expect(chosen.compactMap(\.identifier) == ["skill.source.github"])
        try await BrowseFixture.press(window, "skill.source.github", box: box, expect: [])

        // 출처를 모르면(예전 플러그인) 머리글도 없다.
        box.state.sources = []
        #expect(await BrowseFixture.missing(window, "skill.section.sources"))
    }

    @Test("불러오는 중·실패·검색 중·결과 없음·안내가 그려지고 버튼이 맞는 일을 보낸다")
    func statesAndTheirButtons() async throws {
        let box = BrowseBox(SkillBrowseState(phase: .loading))
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        #expect(await BrowseFixture.shows(window, "스킬을 불러오는 중이에요"))

        box.state = SkillBrowseState(phase: .failed("Hermes에 연결하지 못했어요"))
        #expect(await BrowseFixture.shows(window, "스킬 목록을 불러오지 못했어요"))
        #expect(await BrowseFixture.shows(window, "Hermes에 연결하지 못했어요"))
        try await BrowseFixture.press(window, "skill.browse.reload", box: box, expect: [.reload])

        var empty = BrowseFixture.ready(groups: [])
        empty.query = "엑셀"
        box.state = empty
        #expect(await BrowseFixture.shows(window, "‘엑셀’에 맞는 스킬이 없어요"))
        empty.offersEverywhere = true
        box.state = empty
        try await BrowseFixture.press(window, "skill.browse.everywhere", box: box, expect: [.selectSection(.all)])
        empty.offersEverywhere = false
        empty.offersHermes = true
        box.state = empty
        try await BrowseFixture.press(window, "skill.browse.hermes", box: box, expect: [.searchHermes])

        empty.searching = true
        empty.notice = "skills.sh가 늦어 빼고 찾았어요"
        box.state = empty
        #expect(await BrowseFixture.shows(window, "찾는 중이에요"))
        #expect(await BrowseFixture.shows(window, "skills.sh가 늦어 빼고 찾았어요"))
        #expect(RowInteraction.find(window, identifier: "skill.browse.hermes").isEmpty)

        empty.searching = false
        empty.notice = nil
        box.state = empty
        #expect(await BrowseFixture.shows(window, "‘엑셀’에 맞는 스킬이 없어요"))
        #expect(RowInteraction.find(window, identifier: "skill.browse.notice").isEmpty)
    }

    @Test("안내판은 상태 단어를 읽어 주고 끝난 기록에만 지우기 버튼이 있다")
    func jobBoardDismissesFinishedOnly() async throws {
        let jobs = [
            BrowseFixture.job("암기 카드", .boarding, "설치 중"),
            BrowseFixture.job("주가 보기", .departed, "설치 완료"),
            BrowseFixture.job("명령 실행", .delayed, "설치 실패"),
        ]
        let box = BrowseBox(BrowseFixture.ready(), jobs: jobs)
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }

        let expected = ["암기 카드, 헤드, BOARDING · 설치 중", "주가 보기, 헤드, DEPARTED · 설치 완료", "명령 실행, 헤드, DELAYED · 설치 실패"]
        for (job, label) in zip(jobs, expected) {
            let shown = try await BrowseFixture.node(window, "skill.job.\(job.id.uuidString)").label
            #expect(shown == label)
        }
        #expect(RowInteraction.find(window, identifier: "skill.job.dismiss.\(jobs[0].id.uuidString)").isEmpty)
        let dismiss = try await BrowseFixture.node(window, "skill.job.dismiss.\(jobs[1].id.uuidString)").label
        #expect(dismiss == "주가 보기 기록 지우기")
        try await BrowseFixture.press(window, "skill.job.dismiss.\(jobs[2].id.uuidString)", box: box, expect: [.dismissJob(jobs[2].id)])
        try await BrowseFixture.press(window, "skill.job.dismiss.\(jobs[1].id.uuidString)", box: box, expect: [.dismissJob(jobs[1].id)])

        box.jobs = []
        #expect(await waitUntil(timeout: .seconds(5)) { RowInteraction.find(window, identifier: "skill.jobs").isEmpty })
    }

    /// `HEJO_SKILL_EVIDENCE`에 폴더를 주면 어두운·밝은 화면 그림을 남긴다.
    @Test("어두운·밝은 화면을 그린다")
    func renderBothThemes() async throws {
        var state = BrowseFixture.ready()
        state.selectedID = BrowseFixture.sample[1].items[0].id
        let jobs = [BrowseFixture.job("새 글 모아 보기", .boarding, "설치 중"), BrowseFixture.job("구글 문서 도구", .departed, "설치 완료"),
                    BrowseFixture.job("명령 실행", .delayed, "설치 실패: 검사에서 막혔어요")]

        // 전체 목록: 풀이 줄, 번역한 이름, 설명 없는 줄, 목록 꼬리가 한 화면에 든다.
        var catalog = BrowseFixture.ready()
        catalog.categories = SkillCategoryName.labels.prefix(9).enumerated().map { SkillFacet(id: $1.id, label: $1.label, count: 23 - $0) }
        catalog.sources = [("clawhub", "ClawHub", 88_976), ("skills.sh", "skills.sh", 17_951), ("github", "GitHub", 1_260),
                           ("lobehub", "LobeHub", 505), ("browse-sh", "browse.sh", 479)].map { SkillFacet(id: $0.0, label: $0.1, count: $0.2) }
        catalog.query = "유튜브 요약"
        catalog.wording = .found([
            SkillWordMeaning(word: "유튜브", english: ["youtube", "video transcript", "video captions", "subtitle", "channel", "shorts", "playlist"]),
            SkillWordMeaning(word: "요약", english: ["summary", "summarize", "digest", "recap", "key points", "highlights", "abstract"]),
        ])
        catalog.manyResults = true
        catalog.groups = [
            SkillGroup(id: "official", title: "공식 장터", items: [
                BrowseFixture.item("youtube-content", title: "유튜브 내용 정리", summary: "영상의 자막을 읽고 글로 정리해 줘요.", mark: .installed),
            ]),
            SkillGroup(id: "catalog", title: "전체 목록", items: [
                BrowseFixture.item("video-summary", summary: "Summarize long videos into short notes.", source: "ClawHub",
                                   needsTranslation: true, translatesName: true),
                BrowseFixture.item("extremely-long-video-transcript-and-caption-download-helper-for-everyone", summary: "Download captions.",
                                   source: "skills.sh", needsTranslation: true, translatesName: true),
                BrowseFixture.item("whisper", summary: "", source: "ClawHub", repo: "example-owner/whisper-transcribe"),
                BrowseFixture.item("shorts-maker", summary: "", source: "GitHub", translatesName: true, repo: "example-owner/shorts-maker"),
            ], count: 100_350),
        ]
        catalog.selectedID = catalog.groups[1].items[0].id
        catalog.tail = .failed("전체 목록을 더 불러오지 못했어요")
        catalog.offersHermes = true
        let translator = BrowseTranslator(words: [
            "video summary": "영상 요약", "Summarize long videos into short notes.": "긴 영상을 짧은 글로 줄여 줘요.",
            "extremely long video transcript and caption download helper for everyone": "모두를 위한 아주 긴 영상 대본과 자막 내려받기 도우미",
            "Download captions.": "자막을 내려받아요.", "shorts maker": "짧은 영상 만들기",
        ])

        for dark in [true, false] {
            let theme = dark ? "dark" : "light"
            for (name, box, row) in [
                ("skill-browse", BrowseBox(state, jobs: jobs), BrowseFixture.sample[1].items[0].id),
                ("skill-catalog", BrowseBox(catalog, translator: translator), catalog.groups[1].items[0].id),
            ] {
                let window = BrowseFixture.show(box, dark: dark)
                defer { RowInteraction.close(window) }
                _ = try await BrowseFixture.node(window, "skill.row.\(row)")
                let root = try #require(window.contentView)
                #expect(root.bounds.size == CGSize(width: 811, height: 686))
                if name == "skill-catalog" { #expect(await BrowseFixture.shows(window, "영상 요약, video-summary, ClawHub")) }
                try await BrowseFixture.evidence(window, "\(name)-\(theme)")
            }
        }
    }
}
