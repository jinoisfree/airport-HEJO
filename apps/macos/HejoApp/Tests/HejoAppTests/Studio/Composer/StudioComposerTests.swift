import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct StudioComposerTests {
    @Test func historyStaysInOneRoomAndUsesChatLimits() {
        var history = StudioComposerHistory()
        for index in 0...50 { history.record("요청 \(index)") }
        history.record("요청 50")
        var text = history.move(older: true, current: "")
        #expect(text == "요청 50")
        #expect(history.browsing)
        text = history.move(older: true, current: text)
        #expect(text == "요청 49")
        for _ in 0...50 { text = history.move(older: true, current: text) }
        #expect(text == "요청 1")
        history.edit("고친 글")
        #expect(!history.browsing)
        var fresh = StudioComposerHistory()
        #expect(fresh.move(older: true, current: "") == "")
    }

    @Test func sharedEditorRoutesToStudioOnly() async throws {
        _ = NSApplication.shared
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        defaults.set("commandEnter", forKey: ChatPreferences.Keys.sendKey)
        let room = StudioDevelopment(executor: StudioHelperExecutor())
        room.options.model = "one"
        room.options.reasoning = "low"
        var sent: [String] = []
        var assigned: [String] = []
        var attached: [URL] = []
        var images: [PendingFile] = []
        let view = StudioComposerView(
            room: room, models: ["one", "two"], reasoning: ["low", "high"], available: false,
            agents: [.init(profile: "writer", displayName: "작가")], profile: "developer",
            preferences: ChatPreferences(defaults: defaults), attachmentNames: [],
            onAttach: { attached += $0 }, onImage: { images.append($0) }, onRemove: { _ in },
            onAssign: { assigned.append($0) }, onSend: { sent.append(room.prompt) })
        let host = NSHostingView(rootView: view.environment(\.palette, TerminalPalette.make(isDark: true)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 450),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func find<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
            if let hit = root as? T { return hit }
            for child in root.subviews {
                if let hit = find(type, in: child) { return hit }
            }
            return nil
        }
        host.layoutSubtreeIfNeeded()
        let editor = try #require(find(ComposerNSTextView.self, in: host))
        #expect(editor.accessibilityIdentifier() == "settings.studio.prompt")
        try #require(window.makeFirstResponder(editor))
        let preferences = try #require(editor.preferences)
        #expect(preferences.resolve(.init(key: .returnKey, hasMarkedText: true), context: editor.keyContext) == .passThrough)
        #expect(preferences.resolve(.init(key: .returnKey), context: editor.keyContext) == .insertNewline)
        editor.insertText("첫 줄\n둘째 줄 @작", replacementRange: NSRange(location: 0, length: 0))
        try #require(await waitUntil(timeout: .seconds(2)) {
            host.layoutSubtreeIfNeeded()
            return editor.keyContext.mentionOpen
        })
        editor.onKeyAction?(.acceptMention)
        #expect(assigned == ["writer"])
        #expect(room.prompt == "첫 줄\n둘째 줄 @작")
        room.prompt = "첫 줄\n둘째 줄 "
        editor.onKeyAction?(.cycleModel)
        editor.onKeyAction?(.cycleReasoning)
        editor.onKeyAction?(.cyclePermission)
        #expect(room.options.model == "two")
        #expect(room.options.reasoning == "high")
        #expect(room.options.mode == "approval")
        #expect(sent.isEmpty)
        editor.onKeyAction?(.send(.queue))
        #expect(sent == ["첫 줄\n둘째 줄 "])
        #expect(defaults.string(forKey: ChatPreferences.Keys.sendKey) == "commandEnter")

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        editor.pasteboard = board
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sample.txt")
        board.writeObjects([file as NSURL])
        editor.paste(nil)
        let drop = try #require(find(ChatDropView.self, in: host))
        drop.onDropFiles?([file])
        #expect(attached == [file, file])
        board.clearContents()
        board.setData(Data([1, 2]), forType: .png)
        editor.paste(nil)
        #expect(images.map(\.data) == [Data([1, 2])])
        room.search(available: false) { _ in [] }
        #expect(room.busy)
        editor.onKeyAction?(.stop)
        #expect(!room.busy)
        #expect(room.stage == .cancelled)
    }
}
