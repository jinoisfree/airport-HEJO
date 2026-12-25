// 다섯 칸 창 시험의 도우미: 직원마다의 선택지, 실제 창, 누르기와 글 쓰기, 메뉴 고르기, 그림 저장.
// 누르기는 접근성 트리에서 자리를 찾아 합성 마우스 이벤트로 한다(자기 프로세스에 AXPress를 보내면 실행기가 멈춘다).
import AppKit
import ApplicationServices
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
enum ScheduleEditorFixture {
    static let staff = [ScheduleFixture.head, ScheduleFixture.mira, ScheduleFixture.nova]
    static let job = ScheduleID.job(profile: "atlas", jobID: "a1b2c3d4e5f6")

    static let topics = [
        ScheduleTopicChoice(id: "head", projectID: "p0", flightCode: "HJ001", title: "오늘 할 일", projectName: "관제실", isHead: true, members: ["atlas"]),
        ScheduleTopicChoice(id: "work", projectID: "p1", flightCode: "HJ036", title: "분기 업무 보고", projectName: "업무", members: ["atlas", "nova"]),
        ScheduleTopicChoice(id: "study", projectID: "p2", flightCode: "HJ029", title: "영어 공부", projectName: "공부", members: ["mira"]),
    ]
    static let projects = [
        ScheduleProjectChoice(id: "p1", name: "업무", members: ["atlas", "nova"]),
        ScheduleProjectChoice(id: "p2", name: "공부", members: ["mira"]),
    ]

    static let atlas = ScheduleChoices(
        profile: "atlas", phase: .ready,
        targets: [
            DeliveryTarget(id: "local", name: "Local"), DeliveryTarget(id: "telegram", name: "Telegram"),
            DeliveryTarget(id: "discord", name: "Discord", ready: false), DeliveryTarget(id: "bot-chat:mira", name: "mira"),
            DeliveryTarget(id: "bot-chat:nova", name: "nova"),
        ],
        skills: ["mail-digest", "price-watch", "weekly-report"],
        models: [
            ModelOption(provider: "cloud", providerName: "큰 구름", id: "sky-large", label: "sky-large"),
            ModelOption(provider: "cloud", providerName: "큰 구름", id: "sky-small", label: "sky-small"),
            ModelOption(provider: "river", providerName: "강물", id: "flow-1", label: "flow-1"),
        ],
        tools: [
            AgentToolset(name: "web", configured: true, enabled: true), AgentToolset(name: "file", configured: true, enabled: false),
            AgentToolset(name: "moa", configured: false, enabled: false),
        ],
        jobs: [.init(id: "j1", name: "아침 브리핑"), .init(id: "j2", name: "가격 지켜보기")])

    /// 미라에게는 `weekly-report`, `river`, `file`이 없다.
    static let mira = ScheduleChoices(
        profile: "mira", phase: .ready, targets: [DeliveryTarget(id: "local", name: "Local")], skills: ["mail-digest"],
        models: [ModelOption(provider: "cloud", providerName: "큰 구름", id: "sky-large", label: "sky-large")],
        tools: [AgentToolset(name: "web", configured: true, enabled: true)], jobs: [.init(id: "m1", name: "영어 단어")])

    static func create(_ edit: (inout ScheduleEditorState) -> Void = { _ in }) -> ScheduleEditorState {
        var first = ScheduleDraft()
        first.profile = "atlas"
        first.destination = .topic("head")
        var state = ScheduleEditorState(session: UUID(), mode: .create, initial: first, topics: topics, projects: projects, choices: atlas)
        edit(&state)
        return state
    }

    /// Hermes에 저장돼 있던 예약. 이 앱이 모르는 값도 들어 있다.
    static func edit(_ change: (inout ScheduleEditorState) -> Void = { _ in }) -> ScheduleEditorState {
        var stored = ScheduleDraft()
        (stored.ask, stored.name, stored.profile) = ("매일 9시 회의록을 정리해 줘 ", "회의록", "atlas")
        stored.rule = ScheduleRuleDraft(kind: .weekdays, time: 14 * 60)
        stored.destination = .topic("work")
        stored.deliver = ["origin", "telegram:-100200", "newchat"]
        stored.failure = .to("telegram:-100200")
        (stored.skills, stored.references) = (["mail-digest", "old-skill"], ["j1", "gone"])
        (stored.provider, stored.model) = ("old-provider", .named("old-model"))
        stored.tools = .only(["web", "strange-tool"])
        stored.graceMinutes = 30
        var state = ScheduleEditorState(session: UUID(), mode: .edit(job), initial: stored, topics: topics, projects: projects, choices: atlas)
        change(&state)
        return state
    }

    /// 새 창에서 문장을 적은 뒤의 값. 여기에 시험이 고친 칸만 더해 `save`의 값과 통째로 견준다.
    static func written(_ edit: (inout ScheduleDraft) -> Void = { _ in }) -> ScheduleDraft {
        var draft = ScheduleDraft()
        (draft.text, draft.ask, draft.name) = ("평일 아침 9시에 오늘 일정을 정리해 줘", "오늘 일정을 정리해 줘", "오늘 일정을 정리")
        draft.rule = ScheduleRuleDraft(kind: .weekdays, time: 540)
        draft.rule.timeZone = "Asia/Seoul"
        (draft.profile, draft.destination) = ("atlas", .topic("head"))
        edit(&draft)
        return draft
    }
}

/// 실제 창에 띄운 다섯 칸 창. `state`를 바꿔도 같은 뷰가 이어진다.
@MainActor
final class ScheduleEditorStage {
    @MainActor @Observable final class Knobs { var canChange = true }

    private struct Root: View {
        let box: ScheduleBox<ScheduleEditorState>
        let knobs: Knobs
        let dark: Bool

        var body: some View {
            let palette = TerminalPalette.make(isDark: dark)
            ScheduleEditorView(state: box.state, staff: ScheduleEditorFixture.staff, now: ScheduleFixture.now, canChange: knobs.canChange,
                               text: ScheduleFixture.text, send: box.send)
                .id(box.state.session)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
                .environment(\.palette, palette)
                .environment(\.hejoReduceMotion, true)
                .environment(\.colorScheme, dark ? .dark : .light)
        }
    }

    let window: NSWindow
    let box: ScheduleBox<ScheduleEditorState>
    let knobs = Knobs()
    private let host: NSView

    init(_ state: ScheduleEditorState, dark: Bool = true, size: CGSize = CGSize(width: 800, height: 690)) {
        NSApplication.shared.finishLaunching()
        box = ScheduleBox(state)
        let host = NSHostingView(rootView: Root(box: box, knobs: knobs, dark: dark))
        // 내용이 창 크기를 바꾸면 누름이 빗나간다.
        host.sizingOptions = []
        self.host = host
        window = NSWindow(contentRect: NSRect(origin: CGPoint(x: 80, y: 60), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
    }

    // MARK: 읽기

    func nodes() -> [AXNode] { RowInteraction.nodes(window) }
    func find(_ identifier: String) -> [AXNode] { RowInteraction.find(window, identifier: identifier) }

    func shows(_ text: String) -> Bool {
        nodes().contains { node in [node.value, node.label, node.title].contains { $0?.contains(text) == true } }
    }

    func waitFor(_ text: String) async -> Bool { await waitUntil(timeout: .seconds(10)) { self.shows(text) } }
    func waitGone(_ identifier: String) async -> Bool { await waitUntil(timeout: .seconds(10)) { self.find(identifier).isEmpty } }

    func node(_ identifier: String) async throws -> AXNode {
        _ = await waitUntil(timeout: .seconds(10)) { self.find(identifier).first.map { $0.frame.width > 0 } == true }
        return try #require(find(identifier).first, "화면에 \(identifier)가 있어야 한다")
    }

    private func attribute(_ name: String, of identifier: String) async throws -> Bool? {
        var value: CFTypeRef?
        let node = try await node(identifier)
        guard AXUIElementCopyAttributeValue(node.element, name as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    func enabled(_ identifier: String) async throws -> Bool { try await attribute(kAXEnabledAttribute, of: identifier) ?? true }

    func waitEnabled(_ identifier: String, _ expected: Bool) async -> Bool {
        for _ in 0..<100 {
            if (try? await enabled(identifier)) == expected { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    // MARK: 하기

    private func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { descendants($0) } }

    /// 창 안에서 스크롤해야 보이는 것을 보이는 자리로 옮긴다.
    private func reveal(_ identifier: String) async throws -> AXNode {
        let node = try await node(identifier)
        guard identifier.hasPrefix("schedule.editor."), let scroll = descendants(host).compactMap({ $0 as? NSScrollView }).first(where: {
            !($0.documentView is NSTextView) && ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height
        }) else { return node }
        let shown = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        // 바닥과 머리의 단추는 스크롤 밖에 있다.
        guard !shown.insetBy(dx: 0, dy: 4).contains(CGPoint(x: shown.midX, y: node.frame.midY)), !Self.fixed.contains(identifier),
              !identifier.hasPrefix("schedule.editor.tab.")
        else { return node }
        let clip = scroll.contentView, up = node.frame.midY - shown.midY
        let limit = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
        let y = min(limit, max(0, clip.bounds.origin.y + (clip.isFlipped ? -up : up)))
        clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(clip)
        host.layoutSubtreeIfNeeded()
        _ = await waitUntil(timeout: .seconds(5)) { self.find(identifier).first.map { shown.contains(CGPoint(x: shown.midX, y: $0.frame.midY)) } == true }
        return try await self.node(identifier)
    }

    private static let fixed: Set<String> = [
        "schedule.editor.close", "schedule.editor.cancel", "schedule.editor.hold", "schedule.editor.save", "schedule.editor.problem",
    ]

    /// 누르고, 그 사이 넘어온 일이 `expected`뿐인지 본다(두 번 가지 않는다).
    func press(_ identifier: String, expect expected: [ScheduleAction] = []) async throws {
        let before = box.sent.count
        let node = try await reveal(identifier)
        try #require(window.frame.contains(CGPoint(x: node.frame.midX, y: node.frame.midY)), "\(identifier)가 창 안에 보여야 누를 수 있다")
        await SkillClick.click(window, node)
        _ = await waitUntil(timeout: .seconds(3)) { self.box.sent.count >= before + expected.count }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(news(since: before) == expected, "\(identifier)")
    }

    /// `setEditorDirty`는 따로 본다.
    private func news(since count: Int) -> [ScheduleAction] {
        box.sent.dropFirst(count).filter { if case .setEditorDirty = $0 { false } else { true } }
    }

    var dirties: [Bool] { box.sent.compactMap { if case .setEditorDirty(let dirty) = $0 { dirty } else { nil } } }

    func tab(_ tab: ScheduleEditorState.Tab) async throws { try await press("schedule.editor.tab.\(tab.rawValue)") }

    /// 저장을 누르고 넘어온 값을 돌려준다.
    func save(_ identifier: String = "schedule.editor.save") async throws -> (draft: ScheduleDraft, paused: Bool) {
        let before = box.sent.count
        try #require(await waitEnabled(identifier, true), "\(identifier)를 누를 수 있어야 한다")
        await SkillClick.click(window, try await node(identifier))
        _ = await waitUntil(timeout: .seconds(3)) { !self.news(since: before).isEmpty }
        let sent = news(since: before)
        guard sent.count == 1, case .save(let draft, let paused) = sent[0] else { throw Missing(text: "저장이 한 번 와야 한다") }
        return (draft, paused)
    }

    struct Missing: Error { let text: String }

    func field(_ identifier: String) async throws -> SkillInputNSTextView {
        func search() -> SkillInputNSTextView? {
            descendants(host).compactMap { $0 as? SkillInputNSTextView }.first { $0.accessibilityIdentifier() == identifier }
        }
        _ = await waitUntil(timeout: .seconds(10)) { search() != nil }
        return try #require(search(), "입력칸 \(identifier)")
    }

    /// 칸의 글을 모두 지우고 사용자가 친 것처럼 넣는다.
    func write(_ text: String, in identifier: String) async throws {
        let field = try await field(identifier)
        window.makeFirstResponder(field)
        field.insertText(text, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
        try? await Task.sleep(for: .milliseconds(30))
    }

    func command(_ selector: Selector, in identifier: String) async throws { try await field(identifier).doCommand(by: selector) }

    /// 날짜 칸이나 시각 칸을 고친다. 값은 벽시계 그대로(GMT)다.
    func pick(_ parts: NSDatePicker.ElementFlags, _ date: Date) async throws {
        func search() -> NSDatePicker? {
            descendants(host).compactMap { $0 as? NSDatePicker }.first { !$0.datePickerElements.isDisjoint(with: parts) }
        }
        _ = await waitUntil(timeout: .seconds(10)) { search() != nil }
        let picker = try #require(search())
        picker.dateValue = date
        _ = picker.sendAction(picker.action, to: picker.target)
        try? await Task.sleep(for: .milliseconds(30))
    }

    /// 메뉴를 눌러 `path`의 항목을 차례로 고른다. 맨 위 항목의 이름을 돌려준다. `path`가 비면 읽기만 한다.
    @discardableResult
    func menu(_ identifier: String, _ path: String...) async throws -> [String] {
        try await ScheduleMenuHand.open(window, try await reveal(identifier), choose: path).titles
    }

    func key(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        return window.performKeyEquivalent(with: event)
    }

    /// `HEJO_SCHEDULE_SHOTS`에 폴더를 주면 그림을 남긴다(눈으로 시안과 비교하는 용도).
    func snapshot(_ name: String) async throws {
        guard let folder = ProcessInfo.processInfo.environment["HEJO_SCHEDULE_SHOTS"] else { return }
        try? await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
