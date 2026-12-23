import AppKit
import SwiftUI
import Testing
@testable import HejoApp

/// 개발실 입력창의 키보드 흐름: 주제를 오가도 초안이 주제별로 남고, Return 연타는 한 번만 보낸다.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioKeyboardTests {
    private func press(_ window: NSWindow, _ code: UInt16, _ text: String, repeat again: Bool = false) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: again, keyCode: code))
        window.sendEvent(event)
    }

    @Test func draftsFollowTopicsAndReturnSendsOnce() async throws {
        let studio = try await StudioHost()
        defer { studio.close() }
        await studio.workspace.select("b")
        await studio.settle { studio.workspace.selectedID == "b" && studio.editor != nil }
        var editor = try #require(studio.editor)
        try #require(studio.window.makeFirstResponder(editor))
        editor.insertText("회의록 형식 바꿔 줘", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(studio.workspace.text == "회의록 형식 바꿔 줘")

        await studio.workspace.select("a")
        await studio.settle { studio.editor?.string.isEmpty == true }
        #expect(studio.editor?.string == "")
        await studio.workspace.select("b")
        await studio.settle { studio.editor?.string == "회의록 형식 바꿔 줘" }
        editor = try #require(studio.editor)
        #expect(editor.string == "회의록 형식 바꿔 줘")

        let gate = StudioGate()
        await studio.fake.hold("message", gate)
        await studio.fake.script("message", .success(StudioFixture.job("b", revision: 1)))
        try #require(studio.window.makeFirstResponder(editor))
        try press(studio.window, 36, "\r")
        try press(studio.window, 36, "\r", repeat: true)
        #expect(await waitFor { await studio.fake.count("message") == 1 })
        try press(studio.window, 36, "\r")
        await gate.open()
        #expect(await waitFor { studio.workspace.inFlight.isEmpty })
        await studio.settle()
        #expect(await studio.fake.count("message") == 1)
        #expect(studio.workspace.text.isEmpty)
    }
}
