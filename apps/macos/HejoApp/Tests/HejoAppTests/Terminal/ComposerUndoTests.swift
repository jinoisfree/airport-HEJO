// 앱이 입력칸의 글을 바꾼 뒤(보내기 뒤 비우기, 주제 전환) ⌘Z를 눌러도 앱이 꺼지지 않고 글이 어긋나지 않는가.
// 되돌리기는 주 메뉴와 같은 길(`undo:`가 첫 응답자에서 창까지 올라간다)로 보낸다. 기대값은 화면 글과 바깥 값이 늘 같다는 규칙이다.
import AppKit
import Observation
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Observable
private final class ComposerUndoText {
    var value = ""
    var owner = "topic_a"
}

private struct ComposerUndoHost: View {
    let text: ComposerUndoText

    var body: some View {
        ComposerTextView(
            text: text.value, owner: text.owner, isEditable: true, keyContext: ComposerKeyContext(), caretRequest: CaretRequest(),
            onTextChange: { value, _ in text.value = value }, onCaretChange: { _ in }, onKeyAction: { _ in })
            .frame(width: 360, height: 80)
    }
}

@MainActor
private final class ComposerUndoRig {
    let text = ComposerUndoText()
    let window: NSWindow

    init() {
        window = TerminalPanel(
            contentRect: NSRect(x: 120, y: 120, width: 420, height: 200), styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ComposerUndoHost(text: text))
        window.makeKeyAndOrderFront(nil)
        spin()
        window.makeFirstResponder(composer)
        spin()
    }

    var composer: ComposerNSTextView {
        func search(_ view: NSView) -> ComposerNSTextView? {
            if let text = view as? ComposerNSTextView { return text }
            return view.subviews.lazy.compactMap(search).first
        }
        return search(window.contentView!)!
    }

    func spin() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }

    func type(_ value: String) {
        composer.insertText(value, replacementRange: composer.selectedRange())
        spin()
    }

    func replaceFromApp(_ value: String) {
        text.value = value
        spin()
    }

    func undo() {
        _ = composer.tryToPerform(Selector(("undo:")), with: nil)
        spin()
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }
}

@Suite(.serialized, .oneWindow) @MainActor struct ComposerUndoTests {
    @Test(arguments: ["", "새 글", "처음 쓴 글보다 훨씬 더 긴 글로 바뀐 경우"])
    func undoAfterAppReplacesTextKeepsTheNewText(_ replaced: String) {
        let rig = ComposerUndoRig()
        defer { rig.close() }
        rig.type("보낼 글입니다")
        #expect(rig.text.value == "보낼 글입니다")
        rig.replaceFromApp(replaced)
        #expect(rig.composer.string == replaced)
        rig.undo()
        #expect(rig.composer.string == replaced)
        #expect(rig.text.value == replaced)
    }

    @Test func typingAfterTheReplacementCanStillBeUndone() {
        let rig = ComposerUndoRig()
        defer { rig.close() }
        rig.type("보낸 글")
        rig.replaceFromApp("")
        rig.type("다음 글")
        rig.undo()
        #expect(rig.composer.string == "")
        #expect(rig.text.value == "")
    }

    // 두 주제의 글이 모두 비어 있으면 글이 바뀌지 않아도 앞 주제의 기록을 비워야 한다.
    @Test func undoNeverBringsBackAnotherTopicsText() {
        let rig = ComposerUndoRig()
        defer { rig.close() }
        rig.type("앞 주제의 글")
        rig.composer.selectAll(nil)
        rig.type("")
        #expect(rig.text.value == "")
        rig.text.owner = "topic_b"
        rig.spin()
        rig.undo()
        #expect(rig.composer.string == "" && rig.text.value == "")
    }
}
