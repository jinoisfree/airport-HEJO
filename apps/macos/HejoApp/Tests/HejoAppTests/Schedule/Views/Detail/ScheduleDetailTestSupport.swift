// 상세 화면 시험의 도우미: 시안의 예시 값, 실제 창, 누르기와 글 쓰기, 메뉴, 그림 저장.
// 누르기는 접근성 트리에서 자리를 찾아 합성 마우스 이벤트로 한다(자기 프로세스에 AXPress를 보내면 실행기가 멈춘다).
import AppKit
import ApplicationServices
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
enum ScheduleDetailFixture {
    static let id = ScheduleID.job(profile: "mira", jobID: "d1")
    static let otherID = ScheduleID.job(profile: "nova", jobID: "a1")
    static let artifactID = ScheduleID.artifact("art_b")

    static func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        ScheduleFixture.date(2026, month, day, hour, minute)
    }

    /// 시안의 `영어 단어 5개`.
    static func words(_ edit: (inout ScheduleDetailState) -> Void = { _ in }) -> ScheduleDetailState {
        var state = ScheduleDetailState(
            id: id, name: "영어 단어 5개", staff: ScheduleFixture.mira, condition: .scheduled, caption: "HJ029 공부",
            next: at(12, 24, 17), ask: "여행에서 쓸 영어 단어 5개를 예문과 함께 알려 줘. 전에 알려 준 단어는 빼 줘", when: "평일 오후 5:00")
        state.weekdays = [1, 2, 3, 4, 5]
        state.places = [SchedulePlace(id: "topic", kind: .topic("t1"), title: "HJ029 공부")]
        state.runsPhase = .ready
        state.runs = [
            ScheduleRunRow(id: "r1", at: at(12, 23, 17), mark: .ok, duration: 52,
                           answer: .text("오늘의 단어는 aisle, layover, carry-on, delay, gate예요. 예문도 하나씩 붙였어요."), opensTopic: true),
            ScheduleRunRow(id: "r2", at: at(12, 22, 17), mark: .failed, duration: 9, text: "모델이 답하지 않았어요."),
            ScheduleRunRow(id: "r3", at: at(12, 21, 17), mark: .missed),
        ]
        state.menu = [.runWith, .notes, .pause, .at, .delete]
        edit(&state)
        return state
    }

    static func notes(_ notes: [ScheduleNote] = [ScheduleNote(key: "지난 최저가", value: "89,000원")],
                      _ edit: (inout ScheduleNotesState) -> Void = { _ in }) -> ScheduleNotesState {
        var state = ScheduleNotesState(phase: .ready, notes: notes)
        edit(&state)
        return state
    }
}

/// 실제 창에 띄운 상세. `state`를 바꿔도 같은 뷰가 이어진다.
@MainActor
final class ScheduleDetailStage {
    @MainActor @Observable final class Knobs { var canChange = true; var now = ScheduleFixture.now }

    private struct Root: View {
        let box: ScheduleBox<ScheduleDetailState>
        let knobs: Knobs
        let dark: Bool

        var body: some View {
            let palette = TerminalPalette.make(isDark: dark)
            ScheduleDetailView(state: box.state, now: knobs.now, canChange: knobs.canChange, text: ScheduleFixture.text, send: box.send)
                .scheduleCard()
                .padding(12)
                .background(palette.background)
                .environment(\.palette, palette)
                .environment(\.hejoReduceMotion, true)
                .environment(\.colorScheme, dark ? .dark : .light)
        }
    }

    let window: NSWindow
    let box: ScheduleBox<ScheduleDetailState>
    let knobs = Knobs()
    private let host: NSView

    init(_ state: ScheduleDetailState, dark: Bool = true, height: CGFloat = 860) {
        NSApplication.shared.finishLaunching()
        box = ScheduleBox(state)
        let host = NSHostingView(rootView: Root(box: box, knobs: knobs, dark: dark))
        // 내용이 창 크기를 바꾸면 누름이 빗나간다.
        host.sizingOptions = []
        self.host = host
        window = NSWindow(contentRect: NSRect(x: 80, y: 60, width: 416, height: height), styleMask: [.titled], backing: .buffered, defer: false)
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

    func find(_ identifier: String) -> [AXNode] { RowInteraction.find(window, identifier: identifier) }

    func shows(_ text: String) -> Bool {
        RowInteraction.nodes(window).contains { node in
            [node.value, node.label, node.title].contains { $0?.contains(text) == true }
        }
    }

    func waitFor(_ text: String) async -> Bool { await waitUntil(timeout: .seconds(10)) { self.shows(text) } }
    func waitGone(_ identifier: String) async -> Bool { await waitUntil(timeout: .seconds(10)) { self.find(identifier).isEmpty } }

    func node(_ identifier: String) async throws -> AXNode {
        _ = await waitUntil(timeout: .seconds(10)) { self.find(identifier).first.map { $0.frame.width > 0 } == true }
        return try #require(find(identifier).first, "화면에 \(identifier)가 있어야 한다")
    }

    func enabled(_ identifier: String) async throws -> Bool {
        var value: CFTypeRef?
        let node = try await node(identifier)
        guard AXUIElementCopyAttributeValue(node.element, kAXEnabledAttribute as CFString, &value) == .success else { return true }
        return (value as? Bool) ?? true
    }

    func waitEnabled(_ identifier: String, _ expected: Bool) async -> Bool {
        for _ in 0..<100 {
            if (try? await enabled(identifier)) == expected { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    // MARK: 하기

    /// 누르고, 그 사이 넘어온 일이 `expected`뿐인지 본다(두 번 가지 않는다).
    func press(_ identifier: String, expect expected: [ScheduleAction] = []) async throws {
        let before = box.sent.count
        if !expected.isEmpty { try #require(await waitEnabled(identifier, true), "\(identifier)를 누를 수 있어야 한다") }
        let node = try await node(identifier)
        let center = CGPoint(x: node.frame.midX, y: node.frame.midY)
        try #require(window.frame.contains(center), "\(identifier)가 창 안에 보여야 누를 수 있다")
        await SkillClick.click(window, node)
        _ = await waitUntil(timeout: .seconds(3)) { self.box.sent.count >= before + expected.count }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(Array(box.sent.dropFirst(before)) == expected, "\(identifier)")
    }

    private func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { descendants($0) } }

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
    }

    func enter(in identifier: String) async throws {
        try await field(identifier).doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    func escape(in identifier: String) async throws {
        try await field(identifier).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    func datePicker() async throws -> NSDatePicker {
        _ = await waitUntil(timeout: .seconds(10)) { self.descendants(self.host).contains { $0 is NSDatePicker } }
        return try #require(descendants(host).compactMap { $0 as? NSDatePicker }.first)
    }

    func pick(_ date: Date) async throws {
        let picker = try await datePicker()
        picker.dateValue = date
        _ = picker.sendAction(picker.action, to: picker.target)
    }

    /// `⋯`를 눌러 뜬 실제 메뉴를 읽고, `choose`가 있으면 그 항목을 고른다.
    @discardableResult
    func menu(choose title: String? = nil) async throws -> [String: Bool] {
        try await ScheduleMenuHand.open(window, try await node("schedule.detail.menu"), choose: title.map { [$0] } ?? []).enabled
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
