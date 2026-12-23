// 설치됨 화면과 창 시험의 공용 도우미: 값 상자, 받은 Action 기록, 실제 창 띄우기, 글 넣기, 그림 저장.
// 누르기는 기존 화면 시험(`RowInteraction`)처럼 접근성 트리에서 자리를 찾아 합성 마우스 이벤트로 한다.
import AppKit
import ApplicationServices
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Observable
final class SkillLibraryBox<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

@MainActor
final class SkillLibraryLog {
    private(set) var actions: [SkillMarketAction] = []
    func record(_ action: SkillMarketAction) { actions.append(action) }
    func count(_ action: SkillMarketAction) -> Int { actions.filter { $0 == action }.count }
}

/// 상자의 값을 읽는 일을 `body` 안에서 해 값이 바뀌면 다시 그리게 한다.
private struct SkillLibraryStageView<Content: View>: View {
    let dark: Bool
    let content: () -> Content
    var body: some View {
        let palette = TerminalPalette.make(isDark: dark)
        content()
            .environment(\.palette, palette)
            .environment(\.hejoReduceMotion, true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
            .preferredColorScheme(dark ? .dark : .light)
    }
}

@MainActor
enum SkillLibraryStage {
    static func show<Content: View>(size: CGSize, dark: Bool = true, @ViewBuilder _ content: @escaping () -> Content) -> NSWindow {
        let window = RowInteraction.show(SkillLibraryStageView(dark: dark, content: content), size: size)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    static func node(_ window: NSWindow, _ identifier: String) async throws -> AXNode {
        _ = await waitUntil(timeout: .seconds(10)) { !RowInteraction.find(window, identifier: identifier).isEmpty }
        let found = RowInteraction.find(window, identifier: identifier)
        return try #require(found.first, "화면에 \(identifier) 가 있어야 한다")
    }

    static func exists(_ window: NSWindow, _ identifier: String) -> Bool {
        !RowInteraction.find(window, identifier: identifier).isEmpty
    }

    /// 식별자로 찾아 한 번 누른다.
    static func press(_ window: NSWindow, _ identifier: String) async throws {
        await SkillClick.click(window, try await node(window, identifier))
        try? await Task.sleep(for: .milliseconds(80))
    }

    static func isEnabled(_ node: AXNode) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node.element, kAXEnabledAttribute as CFString, &value) == .success else { return true }
        return (value as? Bool) ?? true
    }

    /// 요소와 그 아래의 글을 모두 이은 것.
    static func text(_ node: AXNode) -> String {
        node.all().compactMap { $0.text }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func allText(_ window: NSWindow) -> String {
        RowInteraction.nodes(window).compactMap { $0.text }.joined(separator: "\n")
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants($0) }
    }

    /// 창의 `index`번째 입력칸 끝에 글을 넣는다(입력기를 거친 것처럼 `insertText`).
    static func type(_ window: NSWindow, _ text: String, field index: Int = 0) throws {
        let root = try #require(window.contentView)
        let fields = descendants(root).filter {
            ($0 as? NSTextView)?.isEditable == true || ($0 as? NSTextField)?.isEditable == true
        }
        try #require(fields.count > index, "입력칸이 \(index + 1)개 이상 있어야 한다")
        try #require(window.makeFirstResponder(fields[index]))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText(text, replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
    }

    static func escape(_ window: NSWindow) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(event)
    }

    /// `HEJO_SKILL_SHOTS`에 폴더를 주면 창의 그림을 그 안에 저장한다. 없으면 그리기만 한다.
    @discardableResult
    static func snapshot(_ window: NSWindow, name: String) throws -> NSBitmapImageRep {
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        if let folder = ProcessInfo.processInfo.environment["HEJO_SKILL_SHOTS"], !folder.isEmpty {
            let url = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try #require(rep.representation(using: .png, properties: [:])).write(to: url.appendingPathComponent(name + ".png"))
        }
        return rep
    }
}

enum SkillLibrarySample {
    static let workspace = SkillItem(
        id: SkillItem.hubID("official/productivity/google-workspace"), identifier: "official/productivity/google-workspace",
        name: "google-workspace", title: "구글 워크스페이스", summary: "메일과 일정, 문서를 대신 다뤄요",
        origin: .hub, trust: .builtin, mark: .installed, enabled: true, hasUpdate: true)
    static let pdf = SkillItem(
        id: SkillItem.hubID("official/productivity/pdf-tools"), identifier: "official/productivity/pdf-tools",
        name: "pdf-tools", title: "PDF 도구", summary: "PDF를 합치고 나눠요",
        origin: .hub, trust: .builtin, mark: .disabled, enabled: false, locked: true)
    static let weekly = SkillItem(
        id: SkillItem.ownID("weekly-report"), name: "weekly-report", title: "weekly-report",
        summary: "Write the weekly report from meeting notes.", needsTranslation: true,
        origin: .agent, trust: .own, mark: .installed, enabled: true, toggling: true)
    static let plan = SkillItem(
        id: SkillItem.ownID("plan"), name: "plan", title: "계획 세우기", summary: "큰 일을 작은 단계로 나눠요",
        origin: .bundled, trust: .builtin, mark: .installed, enabled: nil)

    static func state(updates: SkillUpdateState = .checked(2)) -> SkillLibraryState {
        SkillLibraryState(
            phase: .ready,
            filters: [
                SkillFacet(id: "", label: "전체", count: 4), SkillFacet(id: "hub", label: "장터에서 받음", count: 2),
                SkillFacet(id: "agent", label: "직원이 익힘", count: 1), SkillFacet(id: "bundled", label: "기본 제공", count: 1),
            ],
            filter: "",
            groups: [
                SkillGroup(id: "hub", title: "장터에서 받음", items: [workspace, pdf]),
                SkillGroup(id: "agent", title: "직원이 익힘", items: [weekly]),
                SkillGroup(id: "bundled", title: "기본 제공", items: [plan]),
            ],
            selectedID: workspace.id, updates: updates, staffName: "보라")
    }
}
