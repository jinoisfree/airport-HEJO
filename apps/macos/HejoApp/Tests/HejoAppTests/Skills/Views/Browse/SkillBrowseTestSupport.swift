// 둘러보기 화면 시험의 공통 자료와 도우미. 화면은 실제 창(NSWindow + NSHostingView)에 올려 이 프로세스의 접근성 트리에서 요소를 찾고
// 합성 이벤트로 누르고 스크롤한다.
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
final class BrowseBox {
    var state: SkillBrowseState
    var jobs: [SkillJob]
    @ObservationIgnored var sent: [SkillMarketAction] = []
    @ObservationIgnored let center: SkillTranslationCenter
    /// 번역 안내의 닫음 기록. 실제 설정을 읽지 않게 저장되지 않는 임시 자리를 쓴다.
    @ObservationIgnored let defaults = UserDefaults(suiteName: "hejo.test.skillbrowse." + UUID().uuidString)!

    init(_ state: SkillBrowseState, jobs: [SkillJob] = [], translator: BrowseTranslator = BrowseTranslator(ready: false)) {
        self.state = state
        self.jobs = jobs
        center = SkillTranslationCenter(translator: translator)
    }

    func send(_ action: SkillMarketAction) {
        sent.append(action)
        switch action {
        case let .setBrowseQuery(query): state.query = query
        case let .select(itemID): state.selectedID = itemID
        default: break
        }
    }

    func count(_ action: SkillMarketAction) -> Int { sent.filter { $0 == action }.count }
}

/// 정해 둔 말로 번역하는 가짜 번역기. 받은 글로 어떤 줄이 만들어졌는지도 센다.
actor BrowseTranslator: SkillTranslating {
    private let ready: Bool
    private let words: [String: String]
    private(set) var sent: [String] = []

    init(ready: Bool = true, words: [String: String] = [:]) {
        self.ready = ready
        self.words = words
    }

    func availability(of language: SkillSourceLanguage) async -> SkillTranslationAvailability { ready ? .installed : .unsupported }

    func translate(_ texts: [String], from language: SkillSourceLanguage) async throws -> [String] {
        sent += texts
        return texts.map { words[$0.replacingOccurrences(of: "-", with: " ")] ?? "번역한 글" }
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
        .environment(\.skillTranslationCenter, box.center)
        .environment(\.skillTranslationDefaults, box.defaults)
    }
}

@MainActor
enum BrowseFixture {
    static let categories = [
        SkillFacet(id: "productivity", label: "생산성", count: 3),
        SkillFacet(id: "research", label: "조사", count: 2),
    ]
    static let sources = [
        SkillFacet(id: "clawhub", label: "ClawHub", count: 88_976),
        SkillFacet(id: "github", label: "GitHub", count: 1_260),
    ]

    static func item(_ name: String, title: String? = nil, summary: String = "설명이에요", mark: SkillInstallMark = .none,
                     source: String? = nil, needsTranslation: Bool = false, translatesName: Bool = false, repo: String? = nil) -> SkillItem {
        SkillItem(id: SkillItem.hubID("official/" + name), identifier: "official/" + name, name: name, title: title ?? name,
                  summary: summary, needsTranslation: needsTranslation, translatesName: translatesName, origin: .hub,
                  trust: source == nil ? .builtin : .community, sourceLabel: source, repo: repo, mark: mark)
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

    /// `tail`이 `.none`이면 더 읽을 것이 있다는 뜻이라 짧은 목록은 바로 `loadMore`를 보낸다.
    static func ready(groups: [SkillGroup] = sample, tail: SkillListTail = .none) -> SkillBrowseState {
        SkillBrowseState(phase: .ready, totalCount: 109_313, officialCount: 142, categories: categories, sources: sources,
                         groups: groups, tail: tail)
    }

    /// 전체 목록의 줄(`전체 목록` 묶음 하나).
    static func catalog(_ range: Range<Int>, prefix: String = "tool", total: Int = 109_171, translates: Bool = false) -> SkillGroup {
        SkillGroup(id: "catalog", title: "전체 목록", items: range.map {
            item("\(prefix)-\($0)", summary: translates ? "Helper number \($0) for work" : "설명 \($0)", source: "ClawHub",
                 needsTranslation: translates)
        }, count: total)
    }

    static func job(_ title: String, _ phase: SkillJob.Phase, _ detail: String) -> SkillJob {
        SkillJob(id: UUID(), kind: .install, title: title, staffName: "헤드", phase: phase, detail: detail)
    }

    // MARK: 창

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

    static func shows(_ window: NSWindow, _ text: String) async -> Bool {
        await waitUntil(timeout: .seconds(5)) {
            window.contentView?.layoutSubtreeIfNeeded()
            return texts(window).contains { $0.contains(text) }
        }
    }

    static func missing(_ window: NSWindow, _ identifier: String) async -> Bool {
        await waitUntil(timeout: .seconds(5)) {
            window.contentView?.layoutSubtreeIfNeeded()
            return RowInteraction.find(window, identifier: identifier).isEmpty
        }
    }

    static func rowIDs(_ window: NSWindow) -> [String] {
        RowInteraction.nodes(window).compactMap(\.identifier).filter { $0.hasPrefix("skill.row.") }
    }

    /// 화면이 바뀐 것을 그리고 뒤따르는 일까지 끝나게 둔다.
    static func settle(_ window: NSWindow, _ milliseconds: Int = 150) async {
        window.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(milliseconds))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private static func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }

    static func searchField(_ window: NSWindow) throws -> SkillInputNSTextView {
        try #require(window.contentView.flatMap { descendants($0).compactMap { $0 as? SkillInputNSTextView }.first })
    }

    /// 줄 목록의 스크롤 뷰(왼쪽 칸·안내판이 아닌 것).
    static func listScroll(_ window: NSWindow) throws -> NSScrollView {
        try #require(window.contentView.flatMap {
            descendants($0).first { $0 is SkillUserScrollProbe.ProbeView }?.enclosingScrollView
        })
    }

    /// 휠·트랙패드로 `points`만큼 내린다(음수면 올린다).
    static func wheel(_ window: NSWindow, _ points: Int32) async throws {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -points, wheel2: 0, wheel3: 0))
        try listScroll(window).scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        await settle(window, 60)
    }

    static func key(_ window: NSWindow, _ code: UInt16, _ characters: String, wait: Int = 80) async {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code) else { return }
        window.sendEvent(event)
        try? await Task.sleep(for: .milliseconds(wait))
    }

    static func down(_ window: NSWindow, wait: Int = 80) async {
        await key(window, 125, String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), wait: wait)
    }

    static func up(_ window: NSWindow, wait: Int = 80) async {
        await key(window, 126, String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), wait: wait)
    }

    static func enter(_ window: NSWindow) async { await key(window, 36, "\r") }

    /// `HEJO_SKILL_EVIDENCE`에 폴더를 주면 그림을 남긴다(눈으로 시안과 비교하는 용도).
    static func evidence(_ window: NSWindow, _ name: String) async throws {
        guard let folder = ProcessInfo.processInfo.environment["HEJO_SKILL_EVIDENCE"] else { return }
        await settle(window, 300)
        let root = try #require(window.contentView)
        let bitmap = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
