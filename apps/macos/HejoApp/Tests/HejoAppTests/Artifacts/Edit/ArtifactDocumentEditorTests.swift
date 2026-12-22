// 문서 편집기를 실제 창에 올리고 마우스와 키로 고친다. 클립보드는 이름 있는 시험용만 쓴다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Observable
private final class EditorHostState {
    var text: String
    var zoom = 100
    /// 바깥의 '취소'가 받은 Esc 수.
    @ObservationIgnored var outerCancels = 0
    init(_ text: String) { self.text = text }
}

private struct EditorHost: View {
    @Bindable var state: EditorHostState
    let pasteboard: NSPasteboard

    var body: some View {
        ArtifactDocumentEditor(text: $state.text, zoom: state.zoom, pasteboard: pasteboard)
            .background { Button("취소") { state.outerCancels += 1 }.keyboardShortcut(.cancelAction).opacity(0) }
            .environment(\.palette, .make(isDark: true))
    }
}

@MainActor
private final class EditorRig {
    let window: NSWindow
    let state: EditorHostState
    let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.artifact-edit." + UUID().uuidString))
    private let previousMenu: NSMenu?

    init(_ text: String, size: NSSize = NSSize(width: 860, height: 640)) {
        state = EditorHostState(text)
        board.clearContents()
        NSApplication.shared.finishLaunching()
        previousMenu = NSApp.mainMenu
        MainMenu.install(on: NSApp)
        window = TerminalPanel(
            contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: size), styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: EditorHost(state: state, pasteboard: board))
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        keepTestLoopRunning()
        window.makeKeyAndOrderFront(nil)
        wait { !self.faces.isEmpty || text.isEmpty }
        spin()
    }

    func tearDown() {
        window.orderOut(nil)
        window.close()
        NSApp.mainMenu = previousMenu
        board.releaseGlobally()
    }

    func spin(_ seconds: TimeInterval = 0.05) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }

    @discardableResult
    func wait(_ condition: () -> Bool) -> Bool {
        let limit = Date(timeIntervalSinceNow: 5)
        while !condition() {
            guard Date() < limit else { return false }
            spin(0.02)
        }
        return true
    }

    private func all<T: NSView>(_ type: T.Type) -> [T] {
        func search(_ view: NSView) -> [T] { (view as? T).map { [$0] } ?? view.subviews.flatMap(search) }
        return search(window.contentView!)
    }

    /// 위에서부터의 순서.
    var faces: [ArtifactFaceView] {
        all(ArtifactFaceView.self).sorted { $0.convert(NSPoint.zero, to: nil).y > $1.convert(NSPoint.zero, to: nil).y }
    }

    var field: ArtifactParagraphTextView? { all(ArtifactParagraphTextView.self).first }
    var isEditing: Bool { field != nil && window.firstResponder === field }

    func click(_ face: ArtifactFaceView, at point: NSPoint = NSPoint(x: 2, y: 5)) {
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(
                with: kind, location: face.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
    }

    /// 그 글의 문단을 눌러 고치기 시작한다.
    func edit(_ source: String) throws -> ArtifactParagraphTextView {
        click(try #require(faces.first { $0.source == source }))
        #expect(wait { self.isEditing && self.field?.string == source })
        return try #require(field)
    }

    func key(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        if NSApp.keyWindow !== window { window.makeKeyAndOrderFront(nil) }
        guard NSApp.keyWindow === window else {
            Issue.record("시험 창이 키 창이 아니다")
            return
        }
        let shown = modifiers.contains(.shift) ? characters.uppercased() : characters
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: shown, charactersIgnoringModifiers: shown,
            isARepeat: false, keyCode: code)!
        expectGeneralPasteboardUnchanged { NSApp.sendEvent(event) }
        spin()
    }

    func escape() { key("\u{1B}", 53) }
    func tab(back: Bool = false) { back ? key("\u{19}", 48, .shift) : key("\t", 48) }
    func up() { key("\u{F700}", 126, [.function, .numericPad]) }
    func down() { key("\u{F701}", 125, [.function, .numericPad]) }
}

@Suite(.serialized, .oneWindow) @MainActor struct ArtifactDocumentEditorTests {
    @Test func 누른_문단만_그_자리에서_고친다() throws {
        let source = "# 제목\n\n첫 문단\n\n| a | b |\n| - | - |\n\n끝\n"
        let rig = EditorRig(source)
        defer { rig.tearDown() }
        #expect(rig.faces.map(\.source) == ["# 제목", "첫 문단", "| a | b |\n| - | - |", "끝"])
        let field = try rig.edit("첫 문단")
        #expect(rig.faces.count == 3)
        field.setSelectedRange(NSRange(location: 1, length: 0))
        rig.key("a", KeyCode.a)
        rig.key("\r", KeyCode.returnKey)
        rig.key("b", KeyCode.b)
        #expect(rig.state.text == "# 제목\n\n첫a\nb 문단\n\n| a | b |\n| - | - |\n\n끝\n")
        #expect(rig.isEditing)
        // 옆 문단을 누르면 바로 그 문단으로 옮긴다.
        _ = try rig.edit("끝")
        #expect(rig.faces.map(\.source) == ["# 제목", "첫a\nb 문단", "| a | b |\n| - | - |"])
    }

    @Test func 방향키와_Tab으로_문단을_옮긴다() throws {
        let rig = EditorRig("하나\n둘\n\n셋\n넷\n\n다섯")
        defer { rig.tearDown() }
        let first = try rig.edit("하나\n둘")
        first.setSelectedRange(NSRange(location: 0, length: 0))
        rig.up()
        #expect(rig.field?.string == "하나\n둘")
        rig.down()
        #expect(rig.field?.string == "하나\n둘")
        rig.down()
        #expect(rig.wait { rig.isEditing && rig.field?.string == "셋\n넷" })
        #expect(rig.field?.selectedRange().location == 0)
        rig.up()
        #expect(rig.wait { rig.isEditing && rig.field?.string == "하나\n둘" })
        // 마지막 줄 '둘'의 맨 앞으로 온다.
        #expect(rig.field?.selectedRange().location == 3)
        rig.tab()
        rig.wait { rig.isEditing }
        rig.tab()
        #expect(rig.wait { rig.isEditing && rig.field?.string == "다섯" })
        rig.tab()
        #expect(rig.field?.string == "다섯")
        rig.tab(back: true)
        #expect(rig.wait { rig.isEditing && rig.field?.string == "셋\n넷" })
        #expect(rig.state.text == "하나\n둘\n\n셋\n넷\n\n다섯")
    }

    @Test func Esc는_문단_고치기만_마치고_그다음_Esc는_바깥이_쓴다() throws {
        let rig = EditorRig("가\n\n나")
        defer { rig.tearDown() }
        _ = try rig.edit("나")
        rig.key("a", KeyCode.a)
        rig.escape()
        #expect(rig.wait { rig.field == nil })
        #expect(rig.state.outerCancels == 0)
        let kept = rig.state.text
        #expect(kept.contains("a"))
        // 고치는 문단이 없어도 되돌리기가 되고, 그 문단으로 돌아간다.
        rig.key("z", KeyCode.z, .command)
        #expect(rig.state.text == "가\n\n나")
        #expect(rig.wait { rig.isEditing && rig.field?.string == "나" })
        rig.key("z", KeyCode.z, [.command, .shift])
        #expect(rig.state.text == kept)
        rig.wait { rig.isEditing }
        rig.escape()
        #expect(rig.wait { rig.field == nil })
        rig.escape()
        #expect(rig.state.outerCancels == 1)
        rig.tab()
        #expect(rig.wait { rig.isEditing && rig.field?.string == "가" })
    }

    @Test func 편집_명령과_문단을_넘는_되돌리기() throws {
        let rig = EditorRig("가나다\n\n라마바")
        defer { rig.tearDown() }
        _ = try rig.edit("가나다")
        rig.key("a", KeyCode.a, .command)
        rig.key("c", KeyCode.c, .command)
        #expect(rig.board.string(forType: .string) == "가나다")
        rig.key("x", KeyCode.x, .command)
        #expect(rig.state.text == "라마바")
        rig.board.clearContents()
        rig.board.setString("\"붙임\" -- 1\r\n2", forType: .string)
        rig.key("v", KeyCode.v, .command)
        // 따옴표와 줄표를 바꾸지 않는다.
        #expect(rig.state.text == "\"붙임\" -- 1\n2\n\n라마바")
        rig.tab()
        #expect(rig.wait { rig.isEditing && rig.field?.string == "라마바" })
        rig.key("b", KeyCode.b)
        #expect(rig.state.text == "\"붙임\" -- 1\n2\n\n라마바b")
        for expected in ["\"붙임\" -- 1\n2\n\n라마바", "라마바", "가나다\n\n라마바"] {
            rig.key("z", KeyCode.z, .command)
            #expect(rig.state.text == expected)
            rig.wait { rig.isEditing }
        }
        #expect(rig.field?.string == "가나다")
        for expected in ["라마바", "\"붙임\" -- 1\n2\n\n라마바", "\"붙임\" -- 1\n2\n\n라마바b"] {
            rig.key("z", KeyCode.z, [.command, .shift])
            #expect(rig.state.text == expected)
            rig.wait { rig.isEditing }
        }
    }

    @Test func 오른쪽_클릭_메뉴와_자동_고침_끄기() throws {
        let rig = EditorRig("가나다")
        defer { rig.tearDown() }
        let field = try rig.edit("가나다")
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: field.convert(NSPoint(x: 5, y: 5), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: rig.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(field.menu(for: event))
        field.setSelectedRange(NSRange(location: 0, length: 2))
        let cut = try #require(menu.items.first { $0.action == #selector(NSText.cut(_:)) })
        let paste = try #require(menu.items.first { $0.action == #selector(NSText.paste(_:)) })
        #expect(menu.items.contains { $0.action == #selector(NSText.copy(_:)) })
        expectGeneralPasteboardUnchanged { _ = NSApp.sendAction(cut.action!, to: field, from: cut) }
        #expect(rig.state.text == "다")
        #expect(rig.board.string(forType: .string) == "가나")
        field.setSelectedRange(NSRange(location: 1, length: 0))
        expectGeneralPasteboardUnchanged { _ = NSApp.sendAction(paste.action!, to: field, from: paste) }
        #expect(rig.state.text == "다가나")

        #expect(!field.isAutomaticQuoteSubstitutionEnabled && !field.isAutomaticDashSubstitutionEnabled)
        #expect(!field.isAutomaticTextReplacementEnabled && !field.isAutomaticSpellingCorrectionEnabled)
        #expect(!field.isAutomaticTextCompletionEnabled && field.inlinePredictionType == .no)
        #expect(field.accessibilityLabel() == "문단 고치기")
    }

    @Test func 한글_조합_중의_키() throws {
        let rig = EditorRig("가\n\n나")
        defer { rig.tearDown() }
        let field = try rig.edit("가")
        field.setSelectedRange(NSRange(location: 1, length: 0))
        let none = NSRange(location: NSNotFound, length: 0)
        field.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        field.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        rig.spin()
        // 조합 중인 글자도 문서에 있고, 화면이 다시 그려져도 조합이 끊기지 않는다.
        #expect(rig.state.text == "가한\n\n나")
        #expect(field.hasMarkedText())
        rig.key("\r", KeyCode.returnKey)
        #expect(rig.isEditing)
        #expect(rig.state.text == "가한\n\n나")
        #expect(!field.hasMarkedText())
        // 새 줄이 먼저, 조합한 글자는 그다음에 한 번에 되돌아간다.
        #expect(field.string == "가한\n")
        rig.key("z", KeyCode.z, .command)
        #expect(field.string == "가한")
        rig.key("z", KeyCode.z, .command)
        #expect(rig.state.text == "가\n\n나")
    }

    @Test func 십만_자를_붙여도_자르지_않는다() throws {
        let rig = EditorRig("앞\n\n뒤")
        defer { rig.tearDown() }
        let long = String(repeating: "열 글자짜리 줄이다\n", count: 10_000) + "끝"
        let field = try rig.edit("앞")
        rig.board.clearContents()
        rig.board.setString(long, forType: .string)
        rig.key("a", KeyCode.a, .command)
        rig.key("v", KeyCode.v, .command)
        #expect(field.string == long)
        #expect(rig.state.text == long + "\n\n뒤")
        // 커서가 있는 끝이 보인다.
        #expect(rig.wait { field.visibleRect.maxY > field.bounds.maxY - 40 && field.bounds.height > 100_000 })
        rig.key("z", KeyCode.z, .command)
        #expect(rig.state.text == "앞\n\n뒤")
    }

    @Test func 긴_문서는_보이는_문단만_그리고_가볍게_친다() throws {
        let source = (0..<4_000).map { "문단 \($0)의 글입니다. 조금 더 길게 씁니다." }.joined(separator: "\n\n")
        #expect(ArtifactLimits.count(source) > 100_000)
        let rig = EditorRig(source)
        defer { rig.tearDown() }
        #expect(rig.faces.count < 100)
        let field = try rig.edit("문단 3의 글입니다. 조금 더 길게 씁니다.")
        field.setSelectedRange(NSRange(location: 0, length: 0))
        let clock = ContinuousClock()
        var worst = Duration.zero
        for _ in 0..<20 {
            let spent = clock.measure {
                field.insertText("a", replacementRange: field.selectedRange())
                rig.window.contentView?.layoutSubtreeIfNeeded()
                rig.window.displayIfNeeded()
            }
            worst = max(worst, spent)
        }
        print("ARTIFACT-EDIT worst keystroke", worst)
        // 최적화하지 않은 시험 빌드와 바쁜 장비까지 감안한 넉넉한 한계다.
        #expect(worst < .milliseconds(250))
        #expect(rig.state.text.hasPrefix("문단 0의"))
        #expect(rig.state.text.contains(String(repeating: "a", count: 20) + "문단 3의"))
        #expect(rig.faces.count < 100)

        // 화면 밖의 문단으로도 되돌아간다.
        rig.tab()
        rig.wait { rig.isEditing }
        rig.escape()
        rig.tab(back: true)
        #expect(rig.wait { rig.isEditing && rig.field?.string.hasPrefix("문단 3999의") == true })
        rig.key("z", KeyCode.z, .command)
        #expect(rig.state.text == source)
        #expect(rig.wait { rig.isEditing && rig.field?.string.hasPrefix("문단 3의") == true && rig.field?.visibleRect.isEmpty == false })
    }

    @Test func 밖에서_글이_바뀌면_칸이_어긋나지_않는다() throws {
        let rig = EditorRig("가\n\n나\n\n다")
        defer { rig.tearDown() }
        _ = try rig.edit("나")
        rig.key("a", KeyCode.a)
        rig.state.text = "새 글\n\n둘째"
        #expect(rig.wait { rig.field == nil && rig.faces.map(\.source) == ["새 글", "둘째"] })
        rig.key("z", KeyCode.z, .command)
        #expect(rig.state.text == "새 글\n\n둘째")
    }

    @Test func 빈_문서에_쓰고_확대해도_이어서_고친다() throws {
        let rig = EditorRig("")
        defer { rig.tearDown() }
        rig.spin(0.1)
        rig.key("\r", KeyCode.returnKey)
        #expect(rig.wait { rig.isEditing })
        rig.key("a", KeyCode.a)
        rig.key("\r", KeyCode.returnKey)
        rig.key("\r", KeyCode.returnKey)
        rig.key("b", KeyCode.b)
        #expect(rig.state.text == "a\n\nb")
        let before = try #require(rig.field?.bounds.height)
        rig.state.zoom = 200
        #expect(rig.wait { (rig.field?.bounds.height ?? 0) > before * 1.7 })
        rig.key("b", KeyCode.b)
        #expect(rig.state.text == "a\n\nbb")
        rig.escape()
        #expect(rig.wait { rig.faces.map(\.source) == ["a", "bb"] })
    }

    @Test func 좁은_창에서_종이를_벗어나지_않는다() {
        let rig = EditorRig("# " + String(repeating: "아주긴제목", count: 40) + "\n\n글", size: NSSize(width: 620, height: 500))
        defer { rig.tearDown() }
        for face in rig.faces {
            let frame = face.convert(face.bounds, to: nil)
            // 창 여백 24와 종이 여백 48 안쪽.
            #expect(frame.minX >= 71 && frame.maxX <= 549)
        }
        #expect(rig.faces[0].bounds.height > 40)
    }
}
