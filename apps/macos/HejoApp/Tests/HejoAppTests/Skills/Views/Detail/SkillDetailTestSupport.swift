// 상세 화면 시험의 도우미: 예시 값, 실제 창, 받은 Action 기록, 글 넣기, 그림 저장.
// 누르기는 기존 화면 시험(`RowInteraction`)처럼 접근성 트리에서 자리를 찾아 합성 마우스 이벤트로 한다
// (자기 프로세스에 AXPress를 보내면 시험 실행기가 멈춘다).
import AppKit
import ApplicationServices
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
enum SkillDetailFixture {
    static let staff = SkillStaff(profile: "mira", name: "미라")
    static let other = SkillStaff(profile: "nova", name: "노바")
    static let itemID = SkillItem.hubID("official/media/gif-search")
    /// 화면·기록 어디에도 남으면 안 되는 가짜 값.
    static let secret = "tok_example_detail_7f3a"

    static func item(_ edit: (inout SkillItem) -> Void = { _ in }) -> SkillItem {
        var item = SkillItem(id: itemID, identifier: "official/media/gif-search", name: "gif-search", title: "움짤 찾기",
                             summary: "원하는 움짤을 찾아 줘요.", origin: .hub, trust: .builtin, mark: .none)
        edit(&item)
        return item
    }

    static func state(_ edit: (inout SkillDetailState) -> Void = { _ in }) -> SkillDetailState {
        var state = SkillDetailState(item: item(), staff: staff)
        edit(&state)
        return state
    }

    /// 그 직원에게 설치돼 켜져 있는 장터 스킬.
    static func installed(_ edit: (inout SkillDetailState) -> Void = { _ in }) -> SkillDetailState {
        state {
            $0.item.mark = .installed
            $0.item.enabled = true
            $0.scan = .safe
            $0.primary = .ready
            $0.canRemove = true
            edit(&$0)
        }
    }

    static func key(_ name: String = "DEMO_API_KEY", state: SkillKeyState = .open, optional: Bool = false, help: String? = nil) -> SkillKeyRow {
        SkillKeyRow(name: name, prompt: "\(name) 설명", help: help.flatMap(URL.init(string:)), optional: optional, state: state)
    }

    static let explanation = SkillExplanation(
        title: "움짤 찾기", does: "말한 느낌에 맞는 움짤을 찾아 줘요.", uses: ["축하할 때 보낼 움짤이 필요해요", "답장에 웃긴 그림을 붙이고 싶어요"],
        say: "축하하는 고양이 움짤 찾아 줘", needs: "Tenor 키와 curl, jq 프로그램이 필요해요.")

    static let findings = [
        HubFinding(severity: "high", file: "scripts/run.sh", line: 12, description: "외부에서 받은 스크립트를 바로 실행해요."),
        HubFinding(severity: "medium", file: "SKILL.md", description: "환경 변수를 읽어요."),
    ]
}

extension AXNode {
    /// 화면 낭독이 읽는 이름. 글은 이름이 `value`로, 버튼과 묶음은 `label`로 나온다.
    var spoken: String? { [label, value, title].compactMap { $0 }.first { !$0.isEmpty } }
}

@MainActor
final class SkillDetailLog {
    private(set) var actions: [SkillMarketAction] = []
    func record(_ action: SkillMarketAction) { actions.append(action) }
    func clear() { actions = [] }
}

/// 실제 창에 띄운 상세 화면. 값을 바꿔 넣어도 같은 뷰가 이어진다(쓰던 값이 조건대로 지워지는지 보려고).
@MainActor
final class SkillDetailStage {
    static let size = CGSize(width: 392, height: 760)

    let window: NSWindow
    let log = SkillDetailLog()
    private let host: NSHostingView<AnyView>
    private let dark: Bool

    init(_ state: SkillDetailState, dark: Bool = true, size: CGSize = SkillDetailStage.size) {
        NSApplication.shared.finishLaunching()
        self.dark = dark
        host = NSHostingView(rootView: AnyView(EmptyView()))
        // 내용이 창 크기를 바꾸지 않게 한다(누르는 순간 창이 늘어나면 누름이 빗나간다).
        host.sizingOptions = []
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: size.width, height: size.height),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        show(state)
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
    }

    func show(_ state: SkillDetailState) {
        let palette = TerminalPalette.make(isDark: dark)
        let log = log
        host.rootView = AnyView(
            SkillDetailView(state: state) { log.record($0) }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
                .environment(\.palette, palette)
                .environment(\.hejoReduceMotion, true)
                .environment(\.openURL, OpenURLAction { _ in .discarded }))
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
    }

    var nodes: [AXNode] { RowInteraction.nodes(window) }

    func find(_ identifier: String) -> [AXNode] { nodes.filter { $0.identifier == identifier } }

    /// 화면에서 읽히는 글 전부(글, 버튼 이름, 도움말).
    var texts: [String] {
        nodes.flatMap { [$0.value, $0.label, $0.title, $0.help].compactMap { $0 } }.filter { !$0.isEmpty }
    }

    func shows(_ text: String) -> Bool { texts.contains { $0.contains(text) } }

    /// 그 식별자가 화면에 나올 때까지 기다려 돌려준다. 없으면 실패한다.
    func node(_ identifier: String) async throws -> AXNode {
        _ = await waitUntil(timeout: .seconds(10)) { !self.find(identifier).isEmpty }
        return try #require(find(identifier).first, "화면에 \(identifier)가 있어야 한다")
    }

    func waitFor(_ text: String) async -> Bool {
        await waitUntil(timeout: .seconds(10)) { self.shows(text) }
    }

    func enabled(_ node: AXNode) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node.element, kAXEnabledAttribute as CFString, &value) == .success else { return true }
        return (value as? Bool) ?? true
    }

    /// 한 번 누르고, 화면이 받을 시간을 준다.
    func press(_ identifier: String) async throws {
        let node = try await node(identifier)
        let frame = node.frame
        try #require(window.frame.contains(CGPoint(x: frame.midX, y: frame.midY)), "\(identifier)가 창 안에 보여야 누를 수 있다")
        await SkillClick.click(window, node)
        try? await Task.sleep(for: .milliseconds(80))
    }

    // MARK: 키 입력칸

    private func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap { descendants($0) } }

    /// 화면의 첫 입력칸(공용 입력칸은 `NSTextView`로 만든다).
    var editor: NSTextView? { descendants(host).compactMap { $0 as? NSTextView }.first { $0.isEditable } }

    /// 저장 중이라 잠긴 칸의 글도 읽는다.
    var editorText: String? { descendants(host).compactMap { $0 as? SkillInputNSTextView }.first?.string }

    /// 사용자가 친 것처럼 글을 넣는다.
    func type(_ text: String) async throws {
        _ = await waitUntil(timeout: .seconds(10)) { self.editor != nil }
        let editor = try #require(editor, "키 입력칸이 있어야 한다")
        window.makeFirstResponder(editor)
        editor.insertText(text, replacementRange: editor.selectedRange())
        try? await Task.sleep(for: .milliseconds(80))
    }

    /// 화면을 그림 파일로 남긴다(시안 비교용).
    func snapshot(to url: URL) throws {
        host.layoutSubtreeIfNeeded()
        host.display()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
}
