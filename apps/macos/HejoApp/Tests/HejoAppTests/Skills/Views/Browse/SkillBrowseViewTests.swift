// 스킬 장터 V1 갈래(둘러보기 화면과 설치 안내판)의 T5 해당분.
// 기대값은 핸드오프 4절 표(버튼과 동작)와 5절(입력칸)에서 가져온다.
// 화면은 실제 창(NSWindow + NSHostingView)에 올려 이 프로세스의 접근성 트리에서 요소를 찾고 합성 마우스 이벤트로 누른다.
// `AXUIElementPerformAction`으로 자기 프로세스를 누르면 실행기가 멈추므로 쓰지 않는다(`ChatRowInteractionTests` 머리말).
import AppKit
import ApplicationServices
import Observation
import SwiftUI
import Testing

@testable import HejoApp

/// 화면이 넘긴 일을 적고, 모델이 하듯 고른 줄과 검색어만 값에 되돌려 넣는다.
@MainActor
@Observable
private final class BrowseBox {
    var state: SkillBrowseState
    var jobs: [SkillJob]
    @ObservationIgnored var sent: [SkillMarketAction] = []

    init(_ state: SkillBrowseState, jobs: [SkillJob] = []) {
        self.state = state
        self.jobs = jobs
    }

    func send(_ action: SkillMarketAction) {
        sent.append(action)
        switch action {
        case let .setBrowseQuery(query): state.query = query
        case let .select(itemID): state.selectedID = itemID
        default: break
        }
    }
}

private struct BrowseStage: View {
    let box: BrowseBox
    let dark: Bool

    var body: some View {
        VStack(spacing: 10) {
            SkillBrowseView(state: box.state, send: box.send)
            SkillJobBoardView(jobs: box.jobs, send: box.send)
        }
        .padding(16)
        .background(GridBackground())
        .environment(\.palette, TerminalPalette.make(isDark: dark))
        .environment(\.hejoReduceMotion, true)
    }
}

@MainActor
private enum BrowseFixture {
    static let categories = [
        SkillFacet(id: "", label: "전체", count: 142),
        SkillFacet(id: "productivity", label: "생산성", count: 3),
        SkillFacet(id: "research", label: "조사", count: 2),
    ]
    static let sources = [
        SkillSourceOption(id: "official", label: "공식 장터"),
        SkillSourceOption(id: "all", label: "모든 출처"),
        SkillSourceOption(id: "github", label: "GitHub", blockedReason: "GitHub 요청 한도를 넘었어요. 잠시 뒤에 다시 해 보세요."),
    ]

    static func item(_ name: String, title: String? = nil, summary: String = "설명이에요", mark: SkillInstallMark = .none,
                     source: String? = nil, needsTranslation: Bool = false) -> SkillItem {
        SkillItem(id: SkillItem.hubID("official/" + name), identifier: "official/" + name, name: name, title: title ?? name,
                  summary: summary, needsTranslation: needsTranslation, origin: .hub, trust: source == nil ? .builtin : .community,
                  sourceLabel: source, mark: mark)
    }

    static let sample = [
        SkillGroup(id: "other", title: "다른 출처", items: [
            item("pdf-tools", summary: "Extract text and tables from PDF files.", source: "GitHub", needsTranslation: true),
        ]),
        SkillGroup(id: "productivity", title: "생산성", items: [
            item("memento-flashcards", title: "암기 카드", summary: "외울 것을 카드로 만들어 날마다 물어봐 줘요."),
            item("google-workspace", title: "구글 문서 도구", summary: "메일과 달력, 문서를 대신 다뤄요.", mark: .installed),
            item("rss-feeds", title: "새 글 모아 보기", summary: "즐겨 보는 곳의 새 글을 모아 줘요.", mark: .installing),
        ]),
        SkillGroup(id: "research", title: "조사", items: [
            item("domain-intel", title: "주소 조사", summary: "인터넷 주소의 주인과 기록을 찾아 줘요.", mark: .checking),
            item("stocks", title: "주가 보기", summary: "주식 값을 찾아 줘요.", mark: .disabled),
            item("shell-runner", title: "명령 실행", summary: "컴퓨터 명령을 대신 실행해요.", mark: .blocked),
            item("excel-author", title: "엑셀 만들기", summary: "표 파일을 만들어 줘요.", mark: .conflict),
        ]),
    ]

    static func ready(groups: [SkillGroup] = sample) -> SkillBrowseState {
        SkillBrowseState(phase: .ready, categories: categories, sources: sources, groups: groups)
    }

    /// 공식 장터 크기(142줄)를 넘는 목록.
    static func large() -> [SkillGroup] {
        (0..<5).map { group in
            SkillGroup(id: "g\(group)", title: "묶음 \(group)", items: (0..<30).map { item("skill-\(group)-\($0)", title: "스킬 \(group)-\($0)") })
        }
    }

    static func job(_ title: String, _ phase: SkillJob.Phase, _ detail: String) -> SkillJob {
        SkillJob(id: UUID(), kind: .install, title: title, staffName: "헤드", phase: phase, detail: detail)
    }

    static func show(_ box: BrowseBox, dark: Bool = true, size: CGSize = CGSize(width: 811, height: 686)) -> NSWindow {
        _ = NSApplication.shared
        let window = RowInteraction.show(BrowseStage(box: box, dark: dark), size: size)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        return window
    }

    static func node(_ window: NSWindow, _ identifier: String) async throws -> AXNode {
        var found: [AXNode] = []
        let ok = await waitUntil(timeout: .seconds(10)) {
            window.contentView?.layoutSubtreeIfNeeded()
            found = RowInteraction.find(window, identifier: identifier)
            return found.count == 1 && found[0].frame.width > 0
        }
        if !ok { Issue.record("요소를 찾지 못함: \(identifier) (\(found.count)개)") }
        return try #require(found.first)
    }

    static func isEnabled(_ node: AXNode) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node.element, kAXEnabledAttribute as CFString, &value) == .success else { return true }
        return (value as? Bool) ?? true
    }

    /// 누르고, 넘어온 일이 정확히 `expected`뿐인지 본다(두 번 가지 않는다).
    static func press(_ window: NSWindow, _ identifier: String, box: BrowseBox, expect expected: [SkillMarketAction]) async throws {
        box.sent = []
        let target = try await node(window, identifier)
        await SkillClick.click(window, target)
        _ = await waitUntil(timeout: .seconds(3)) { box.sent.count >= expected.count }
        try? await Task.sleep(for: .milliseconds(120))
        #expect(box.sent == expected, "\(identifier)")
    }

    static func texts(_ window: NSWindow) -> [String] {
        RowInteraction.nodes(window).compactMap(\.text).filter { !$0.isEmpty }
    }
}

// MARK: 규칙

@MainActor
@Suite("스킬 둘러보기 규칙")
struct SkillBrowseRulesTests {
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

        // 공식 장터에서 결과가 없으면 `모든 출처에서 찾기`를 권한다(4절 `검색(공식)`).
        state = BrowseFixture.ready(groups: [])
        state.query = " 엑셀 "
        #expect(SkillBrowseRules.content(state) == .empty(query: "엑셀", offersAllSources: true))
        // 빈 묶음만 있어도 결과 없음이다.
        state.groups = [SkillGroup(id: "g", title: "생산성", items: [])]
        #expect(SkillBrowseRules.content(state) == .empty(query: "엑셀", offersAllSources: true))
        #expect(SkillBrowseRules.groups(state).isEmpty)

        state.source = "all"
        #expect(SkillBrowseRules.content(state) == .empty(query: "엑셀", offersAllSources: false))
        state.searching = true
        #expect(SkillBrowseRules.content(state) == .searching)
        state.searching = false
        state.query = "  "
        #expect(SkillBrowseRules.content(state) == .needsQuery)
        state.source = "official"
        #expect(SkillBrowseRules.content(state) == .empty(query: "", offersAllSources: true))
    }

    @Test("설치 표시마다 설치 버튼 또는 상태 글이 정해지고 VoiceOver 이름에 들어간다")
    func trailingPerMark() {
        #expect(SkillBrowseRules.trailing(.none) == .install)
        let words: [(SkillInstallMark, String)] = [
            (.installing, "설치 중"), (.checking, "확인 중"), (.installed, "설치됨"), (.disabled, "꺼짐"), (.blocked, "차단됨"),
            (.conflict, "같은 이름 있음"),
        ]
        for (mark, word) in words {
            guard case let .status(text, _, busy) = SkillBrowseRules.trailing(mark) else {
                Issue.record("\(mark)에 설치 버튼이 보인다")
                continue
            }
            #expect(text == word)
            #expect(busy == (mark == .installing || mark == .checking))
            let label = SkillBrowseRules.rowLabel(BrowseFixture.item("stocks", title: "주가 보기", mark: mark, source: "GitHub"))
            #expect(label == "주가 보기, stocks, GitHub, \(word)")
        }
        #expect(SkillBrowseRules.rowLabel(BrowseFixture.item("stocks")) == "stocks, 설치 안 됨")
        #expect(SkillBrowseRules.installLabel(BrowseFixture.item("stocks", title: "주가 보기")) == "주가 보기 설치")
    }

    @Test("화살표 키는 묶음을 넘어 옆 줄로 가고 Return은 설치 버튼이 있는 줄만 설치한다")
    func keyboardTargets() {
        var state = BrowseFixture.ready()
        let ids = BrowseFixture.sample.flatMap(\.items).map(\.id)
        #expect(SkillBrowseRules.neighbor(of: nil, step: 1, in: state) == ids.first)
        #expect(SkillBrowseRules.neighbor(of: nil, step: -1, in: state) == ids.last)
        #expect(SkillBrowseRules.neighbor(of: ids[0], step: 1, in: state) == ids[1])
        #expect(SkillBrowseRules.neighbor(of: ids[3], step: 1, in: state) == ids[4])
        #expect(SkillBrowseRules.neighbor(of: ids[0], step: -1, in: state) == ids[0])
        #expect(SkillBrowseRules.neighbor(of: ids.last, step: 1, in: state) == ids.last)
        #expect(SkillBrowseRules.installTarget(state) == nil)
        state.selectedID = ids[1]
        #expect(SkillBrowseRules.installTarget(state) == ids[1])
        state.selectedID = ids[2]
        #expect(SkillBrowseRules.installTarget(state) == nil)
        state.groups = []
        #expect(SkillBrowseRules.neighbor(of: nil, step: 1, in: state) == nil)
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

// MARK: 실제 창

@MainActor
@Suite("스킬 둘러보기 화면", .serialized, .skillWindow)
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
        for item in BrowseFixture.sample.flatMap(\.items) where item.mark != .none {
            #expect(RowInteraction.find(window, identifier: "skill.install.\(item.id)").isEmpty)
            let label = try await BrowseFixture.node(window, "skill.row.\(item.id)").label ?? ""
            guard case let .status(word, _, _) = SkillBrowseRules.trailing(item.mark) else { continue }
            #expect(label.hasSuffix(word))
        }
        try await BrowseFixture.press(window, "skill.row.\(installed.id)", box: box, expect: [.select(itemID: installed.id)])

        // 출처 표시와 묶음 제목이 그려진다.
        let texts = BrowseFixture.texts(window)
        #expect(texts.contains("생산성, 3개"))
        #expect(texts.contains { $0.contains("GitHub") })
    }

    @Test("분류와 출처를 누르면 맞는 일이 한 번 가고 고를 수 없는 출처는 이유와 함께 잠긴다")
    func categoryAndSource() async throws {
        let box = BrowseBox(BrowseFixture.ready())
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }

        let all = try await BrowseFixture.node(window, "skill.category.all")
        #expect(all.label == "전체, 142개")
        #expect(all.frame.width <= SkillBrowseRules.navWidth)
        try await BrowseFixture.press(window, "skill.category.research", box: box, expect: [.selectCategory("research")])
        // 이미 고른 분류는 다시 보내지 않는다.
        try await BrowseFixture.press(window, "skill.category.all", box: box, expect: [])

        let source = try await BrowseFixture.node(window, "skill.browse.source")
        #expect(source.label == "출처: 공식 장터")
        #expect(RowInteraction.find(window, identifier: "skill.source.all").isEmpty)
        try await BrowseFixture.press(window, "skill.browse.source", box: box, expect: [])

        let blocked = try await BrowseFixture.node(window, "skill.source.github")
        #expect(!BrowseFixture.isEnabled(blocked))
        #expect(blocked.label?.contains("GitHub 요청 한도를 넘었어요") == true)
        #expect(BrowseFixture.texts(window).contains { $0.contains("GitHub 요청 한도를 넘었어요") })
        try await BrowseFixture.press(window, "skill.source.github", box: box, expect: [])

        try await BrowseFixture.press(window, "skill.source.all", box: box, expect: [.selectSource("all")])
        #expect(await waitUntil(timeout: .seconds(5)) { RowInteraction.find(window, identifier: "skill.source.all").isEmpty })
    }

    @Test("불러오는 중·실패·검색 중·결과 없음·검색어 없음·안내가 그려지고 버튼이 맞는 일을 보낸다")
    func statesAndTheirButtons() async throws {
        let box = BrowseBox(SkillBrowseState(phase: .loading))
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        func shows(_ text: String) async -> Bool {
            await waitUntil(timeout: .seconds(5)) {
                window.contentView?.layoutSubtreeIfNeeded()
                return BrowseFixture.texts(window).contains { $0.contains(text) }
            }
        }
        #expect(await shows("스킬을 불러오는 중이에요"))

        box.state = SkillBrowseState(phase: .failed("Hermes에 연결하지 못했어요"))
        #expect(await shows("스킬 목록을 불러오지 못했어요"))
        #expect(await shows("Hermes에 연결하지 못했어요"))
        try await BrowseFixture.press(window, "skill.browse.reload", box: box, expect: [.reload])

        var empty = BrowseFixture.ready(groups: [])
        empty.query = "엑셀"
        box.state = empty
        #expect(await shows("‘엑셀’에 맞는 스킬이 없어요"))
        try await BrowseFixture.press(window, "skill.browse.allSources", box: box, expect: [.selectSource("all")])

        empty.source = "all"
        empty.searching = true
        empty.notice = "skills.sh가 늦어 빼고 찾았어요"
        box.state = empty
        #expect(await shows("찾는 중이에요"))
        #expect(await shows("skills.sh가 늦어 빼고 찾았어요"))
        #expect(RowInteraction.find(window, identifier: "skill.browse.allSources").isEmpty)

        empty.searching = false
        box.state = empty
        #expect(await shows("‘엑셀’에 맞는 스킬이 없어요"))
        #expect(RowInteraction.find(window, identifier: "skill.browse.allSources").isEmpty)

        empty.query = ""
        empty.notice = nil
        box.state = empty
        #expect(await shows("검색어를 넣어 찾아보세요"))
        #expect(RowInteraction.find(window, identifier: "skill.browse.notice").isEmpty)
    }

    @Test("검색칸에 쓰면 검색어가 가고 다른 줄이 갱신돼도 글과 커서가 남는다")
    func searchKeepsTextAcrossUpdates() async throws {
        let box = BrowseBox(BrowseFixture.ready())
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        window.makeKeyAndOrderFront(nil)
        _ = try await BrowseFixture.node(window, "skill.category.all")

        func inputs(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + inputs($0) }.filter { $0 is NSTextField || $0 is NSTextView }
        }
        let content = try #require(window.contentView)
        let field = try #require(inputs(content).first { ($0 as? NSTextField)?.isEditable ?? true })
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("엑셀", replacementRange: editor.selectedRange())
        #expect(await waitUntil(timeout: .seconds(5)) { box.sent == [.setBrowseQuery("엑셀")] })
        #expect(box.state.query == "엑셀")

        // 설치가 진행돼 다른 줄이 바뀐다.
        box.state.groups[1].items[0].mark = .installing
        box.state.notice = "GitHub가 늦어 빼고 찾았어요"
        _ = try await BrowseFixture.node(window, "skill.browse.notice")
        try? await Task.sleep(for: .milliseconds(150))
        #expect(window.firstResponder === editor)
        #expect(editor.string == "엑셀")
        #expect(editor.selectedRange() == NSRange(location: 2, length: 0))
        #expect(box.sent == [.setBrowseQuery("엑셀")])
    }

    @Test("142줄이 넘어도 보이는 줄만 만들고 화살표 키로 줄을 옮긴다")
    func largeListIsLazyAndKeyboardMoves() async throws {
        let groups = BrowseFixture.large()
        let all = groups.flatMap(\.items)
        #expect(all.count >= 142)
        let box = BrowseBox(BrowseFixture.ready(groups: groups))
        let window = BrowseFixture.show(box)
        defer { RowInteraction.close(window) }
        _ = try await BrowseFixture.node(window, "skill.row.\(all[0].id)")
        let rows = RowInteraction.nodes(window).filter { $0.identifier?.hasPrefix("skill.row.") == true }
        #expect(rows.count < all.count)

        window.makeKeyAndOrderFront(nil)
        try await BrowseFixture.press(window, "skill.row.\(all[0].id)", box: box, expect: [.select(itemID: all[0].id)])
        func key(_ code: UInt16, _ characters: String) async {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code) else { return }
            window.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(80))
        }
        box.sent = []
        await key(125, String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)))
        #expect(await waitUntil(timeout: .seconds(3)) { !box.sent.isEmpty })
        #expect(box.sent == [.select(itemID: all[1].id)])
        box.sent = []
        await key(36, "\r")
        #expect(await waitUntil(timeout: .seconds(3)) { !box.sent.isEmpty })
        #expect(box.sent == [.install(itemID: all[1].id)])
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

    /// `HEJO_SKILL_EVIDENCE`에 폴더를 주면 어두운·밝은 화면 그림을 남긴다(눈으로 시안과 비교하는 용도).
    @Test("어두운·밝은 화면을 그린다")
    func renderBothThemes() async throws {
        var state = BrowseFixture.ready()
        state.selectedID = BrowseFixture.sample[1].items[0].id
        let jobs = [BrowseFixture.job("새 글 모아 보기", .boarding, "설치 중"), BrowseFixture.job("구글 문서 도구", .departed, "설치 완료"),
                    BrowseFixture.job("명령 실행", .delayed, "설치 실패: 검사에서 막혔어요")]
        for dark in [true, false] {
            let box = BrowseBox(state, jobs: jobs)
            let window = BrowseFixture.show(box, dark: dark)
            defer { RowInteraction.close(window) }
            _ = try await BrowseFixture.node(window, "skill.row.\(BrowseFixture.sample[1].items[0].id)")
            let root = try #require(window.contentView)
            #expect(root.bounds.size == CGSize(width: 811, height: 686))
            guard let folder = ProcessInfo.processInfo.environment["HEJO_SKILL_EVIDENCE"] else { continue }
            try? await Task.sleep(for: .milliseconds(300))
            let bitmap = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("skill-browse-\(dark ? "dark" : "light").png"))
        }
    }
}
