// 공용 입력칸 `SkillInputField`가 핸드오프 5절 표의 줄마다 실제 창에서 동작하는가(T4, REQ-SM-09).
// 기대값은 5절 표에서 가져온다. 시험 틀은 `SkillInputRig`.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized, .skillWindow) @MainActor struct SkillInputFieldTests {
    // MARK: 편집

    // ⌘V·⌘A·⌘C·⌘X·⌘Z·⇧⌘Z (한 줄, 여러 줄)
    @Test(arguments: [SkillInputID.name, SkillInputID.body])
    func editShortcutsWork(id: String) {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(id)
        rig.setText(id, "앞뒤")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        rig.paste("[붙임]")
        #expect(view.string == "앞[붙임]뒤")
        #expect(view.selectedRange() == NSRange(location: 5, length: 0))
        rig.key("z", code: KeyCode.z, .command)
        #expect(view.string == "앞뒤")
        rig.key("z", code: KeyCode.z, [.command, .shift])
        #expect(view.string == "앞[붙임]뒤")

        rig.key("a", code: KeyCode.a, .command)
        #expect(view.selectedRange() == NSRange(location: 0, length: 6))
        rig.key("c", code: KeyCode.c, .command)
        #expect(rig.board.string(forType: .string) == "앞[붙임]뒤")
        #expect(view.string == "앞[붙임]뒤")

        rig.board.clearContents()
        rig.key("x", code: KeyCode.x, .command)
        #expect(view.string == "")
        #expect(rig.board.string(forType: .string) == "앞[붙임]뒤")
        rig.key("z", code: KeyCode.z, .command)
        #expect(view.string == "앞[붙임]뒤")
        #expect((id == SkillInputID.name ? rig.store.name : rig.store.body) == "앞[붙임]뒤")
    }

    // 비밀 칸: 복사·잘라내기는 막고(클립보드가 그대로) 붙여넣기·전체 선택·되돌리기는 된다
    @Test func secretBlocksCopyAndCutButPastes() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.secret)
        rig.paste("tok_example_abc")
        #expect(view.string == "tok_example_abc")
        #expect(rig.store.secret == "tok_example_abc")

        rig.board.clearContents()
        rig.board.setString("클립보드 원래 글", forType: .string)
        let count = rig.board.changeCount
        rig.key("a", code: KeyCode.a, .command)
        #expect(view.selectedRange() == NSRange(location: 0, length: 15))
        rig.key("c", code: KeyCode.c, .command)
        rig.key("x", code: KeyCode.x, .command)
        #expect(rig.board.changeCount == count)
        #expect(rig.board.string(forType: .string) == "클립보드 원래 글")
        #expect(view.string == "tok_example_abc")
        // 동작을 직접 불러도 같다(메뉴가 꺼진 것만으로 막는 것이 아니다).
        view.copy(nil)
        view.cut(nil)
        #expect(rig.board.changeCount == count)
        #expect(view.string == "tok_example_abc")

        rig.key("z", code: KeyCode.z, .command)
        #expect(view.string == "")
        rig.key("z", code: KeyCode.z, [.command, .shift])
        #expect(view.string == "tok_example_abc")
    }

    // 오른쪽 클릭 메뉴: 한국어 여섯 항목만 있고 그 항목이 단축키와 같은 일을 한다
    @Test func contextMenuIsKoreanAndWorks() throws {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        rig.focus(SkillInputID.body)
        let view = rig.field(SkillInputID.name)
        rig.setText(SkillInputID.name, "메뉴 글")
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: view.convert(NSPoint(x: 6, y: 6), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: rig.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(view.menu(for: event))
        // 오른쪽 클릭한 칸이 동작을 받는다.
        #expect(rig.window.firstResponder === view)
        #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["실행 취소", "다시 실행", "잘라내기", "복사", "붙여넣기", "모두 선택"])
        func item(_ title: String) throws -> NSMenuItem { try #require(menu.items.first { $0.title == title }) }
        func run(_ title: String) throws {
            let menuItem = try item(title)
            guard rig.ensureKey() else { return }
            expectGeneralPasteboardUnchanged { _ = NSApp.sendAction(menuItem.action!, to: menuItem.target, from: menuItem) }
            rig.spin()
        }

        view.setSelectedRange(NSRange(location: 0, length: 2))
        try run("복사")
        #expect(rig.board.string(forType: .string) == "메뉴")
        view.setSelectedRange(NSRange(location: 2, length: 2))
        try run("잘라내기")
        #expect(view.string == "메뉴")
        #expect(rig.board.string(forType: .string) == " 글")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        try run("붙여넣기")
        #expect(view.string == " 글메뉴")
        try run("실행 취소")
        #expect(view.string == "메뉴")
        try run("다시 실행")
        #expect(view.string == " 글메뉴")
        try run("모두 선택")
        #expect(view.selectedRange() == NSRange(location: 0, length: 4))

        // 비밀 칸의 메뉴: 복사·잘라내기는 꺼져 있고 붙여넣기는 켜져 있다.
        let secret = rig.focus(SkillInputID.secret)
        rig.paste("tok_example_menu")
        secret.selectAll(nil)
        let secretMenu = try #require(secret.menu(for: event))
        #expect(secretMenu.items.filter { !$0.isSeparatorItem }.count == 6)
        func enabled(_ title: String) throws -> Bool {
            secret.validateUserInterfaceItem(try #require(secretMenu.items.first { $0.title == title }))
        }
        #expect(try enabled("복사") == false)
        #expect(try enabled("잘라내기") == false)
        #expect(try enabled("붙여넣기") == true)
        #expect(try enabled("모두 선택") == true)
    }

    // MARK: 길이

    @Test func secretKeepsTenThousandCharacters() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.secret)
        let value = "tok_example_" + String(repeating: "aB3_", count: 2_497)
        #expect(value.count == 10_000)
        rig.paste(value)
        #expect(view.string.count == 10_000)
        #expect(rig.store.secret == value)
        #expect(SkillSecretText.normalized(rig.store.secret) == .value(value))
    }

    @Test func multiLineKeepsHundredThousandCharacters() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.body)
        let line = "스킬 본문 한 줄입니다 0123456789 abcdefghij\n"
        let value = String(String(repeating: line, count: 100_000 / line.count + 1).prefix(100_000))
        #expect(value.count == 100_000)
        rig.paste(value)
        rig.spin(0.3)
        #expect(rig.store.body.count == 100_000)
        #expect(rig.store.body == value)
        #expect(view.string == value)
        // 한도(10만 자)에 딱 맞으면 넘은 수가 없다.
        #expect(view.accessibilityHelp()?.contains("넘었어요") != true)
        // 긴 글은 칸 안에서 스크롤한다: 칸 높이는 그대로이고 글 뷰만 길다.
        let scroll = view.enclosingScrollView
        #expect(scroll?.frame.height == 60)
        #expect(view.frame.height > 60)
    }

    // Hermes 한도를 넘으면 글은 그대로 두고 넘은 수를 보인다
    @Test func limitShowsOverflowWithoutCutting() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        let value = String(repeating: "가", count: 70)
        rig.paste(value)
        #expect(rig.store.name == value)
        #expect(view.string.count == 70)
        #expect(view.accessibilityHelp()?.contains("6자 넘었어요") == true)
        // 넘은 뒤에도 더 쓸 수 있다.
        rig.key("a", code: KeyCode.a)
        #expect(rig.store.name == value + "a")
        #expect(view.accessibilityHelp()?.contains("7자 넘었어요") == true)

        #expect(SkillInputField.overflow(String(repeating: "a", count: 64), limit: 64) == 0)
        #expect(SkillInputField.overflow(String(repeating: "a", count: 1_030), limit: 1_024) == 6)
        #expect(SkillInputField.overflow(String(repeating: "a", count: 9_999), limit: nil) == 0)
    }

    // MARK: 붙여 넣은 키

    @Test func secretTextNormalization() {
        #expect(SkillSecretText.normalized("  tok_example_1\n") == .value("tok_example_1"))
        #expect(SkillSecretText.normalized("\r\n\t tok_example_1 \t\r\n") == .value("tok_example_1"))
        #expect(SkillSecretText.normalized("'tok=\"a\"#b 한글'") == .value("'tok=\"a\"#b 한글'"))
        #expect(SkillSecretText.normalized("tok example") == .value("tok example"))
        #expect(SkillSecretText.normalized("tok_a\ntok_b") == .containsNewline)
        #expect(SkillSecretText.normalized(" tok_a\r\ntok_b ") == .containsNewline)
        #expect(SkillSecretText.normalized("") == .empty)
        #expect(SkillSecretText.normalized(" \n\t ") == .empty)
    }

    @Test func pastedKeyTrimsOnlyEdges() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.secret)
        rig.paste("  \n\"tok_example=가#나\" \n")
        #expect(rig.store.secret == "\"tok_example=가#나\"")
        #expect(view.string == "\"tok_example=가#나\"")
        // 뗀 것을 알린다.
        #expect(view.accessibilityHelp()?.contains(SkillInputNotice.secretTrimmed) == true)
    }

    @Test func pastedKeyWithInnerNewlineIsKeptAndReported() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.secret)
        rig.paste("tok_example_a\ntok_example_b\n")
        // 조용히 고치지 않는다: 가운데 줄바꿈은 그대로 두고, 저장을 막고, 알린다.
        #expect(rig.store.secret == "tok_example_a\ntok_example_b")
        #expect(SkillSecretText.normalized(rig.store.secret) == .containsNewline)
        #expect(view.accessibilityHelp()?.contains(SkillInputNotice.secretHasNewline) == true)
        // 알림에 값이 들어가지 않는다.
        #expect(view.accessibilityHelp()?.contains("tok_example") == false)
    }

    @Test func singleLinePasteWithNewlinesIsReplacedAndReported() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        rig.paste("첫 줄\r\n둘째 줄\n\n셋째 줄\n")
        #expect(rig.store.name == "첫 줄 둘째 줄 셋째 줄")
        #expect(view.accessibilityHelp()?.contains(SkillInputNotice.newlinesReplaced) == true)
        // 다음 입력 때 알림을 지운다.
        rig.key("a", code: KeyCode.a)
        #expect(view.accessibilityHelp()?.contains(SkillInputNotice.newlinesReplaced) == false)
        // 줄바꿈이 없는 글은 알림 없이 그대로.
        rig.setText(SkillInputID.name, "")
        rig.paste("그냥 글")
        #expect(rig.store.name == "그냥 글")
        #expect(view.accessibilityHelp()?.contains(SkillInputNotice.newlinesReplaced) == false)
    }

    // MARK: 자동 바꾸기

    @Test(arguments: [SkillInputID.name, SkillInputID.body, SkillInputID.secret])
    func automaticSubstitutionsAreOff(id: String) {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(id)
        #expect(!view.isAutomaticQuoteSubstitutionEnabled)
        #expect(!view.isAutomaticDashSubstitutionEnabled)
        #expect(!view.isAutomaticSpellingCorrectionEnabled)
        #expect(!view.isAutomaticTextCompletionEnabled)
        #expect(!view.isAutomaticTextReplacementEnabled)
        #expect(!view.isAutomaticLinkDetectionEnabled)
        #expect(!view.isAutomaticDataDetectionEnabled)
        #expect(!view.isContinuousSpellCheckingEnabled)
        #expect(!view.isGrammarCheckingEnabled)
        #expect(!view.smartInsertDeleteEnabled)
        #expect(view.inlinePredictionType == .no)
        #expect(!view.isRichText)

        // 곧은 따옴표와 줄표 둘을 쳐도 그대로 남는다.
        rig.key("\"", code: SkillKey.quote, .shift)
        rig.key("a", code: KeyCode.a)
        rig.key("\"", code: SkillKey.quote, .shift)
        rig.key("-", code: SkillKey.minus)
        rig.key("-", code: SkillKey.minus)
        rig.key(" ", code: 49)
        #expect(view.string == "\"a\"-- ")
    }

    // MARK: 한글

    // 한 줄·비밀 칸: 조합 중 Enter는 제출하지 않고 마지막 글자가 한 번만 남는다
    @Test(arguments: [SkillInputID.name, SkillInputID.secret])
    func hangulEnterDoesNotSubmit(id: String) {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(id)
        view.insertText("가", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.compose(["ㅎ", "하", "한"])
        #expect(view.hasMarkedText())
        rig.returnKey()
        #expect(rig.store.submits.isEmpty)
        #expect(view.string == "가한")
        // 입력기가 조합을 확정한다.
        view.commitComposition("한")
        rig.spin()
        #expect(!view.hasMarkedText())
        #expect(view.string == "가한")
        #expect((id == SkillInputID.name ? rig.store.name : rig.store.secret) == "가한")
        // 조합이 끝난 뒤의 Enter는 한 번 제출한다.
        rig.returnKey()
        #expect(rig.store.submits == [id == SkillInputID.name ? "name" : "secret"])
        #expect(view.string == "가한")
    }

    // 여러 줄 칸: 조합 중 Enter는 글자를 한 번 남기고 줄을 바꾼다
    @Test func hangulEnterInMultiLineKeepsSyllable() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.body)
        view.compose(["ㅎ", "하", "한"])
        rig.returnKey()
        #expect(view.string == "한\n")
        #expect(!view.hasMarkedText())
        #expect(rig.store.body == "한\n")
        #expect(rig.store.submits.isEmpty)
    }

    // 조합 중 Tab: 글자를 한 번 남기고 다음 칸으로 간다
    @Test func hangulTabCommitsAndMoves() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        view.compose(["ㄱ", "그", "글"])
        rig.tab()
        #expect(view.string == "글")
        #expect(!view.hasMarkedText())
        #expect(rig.store.name == "글")
        #expect(rig.window.firstResponder === rig.field(SkillInputID.body))
    }

    // 조합 중 Esc: 취소하지 않고 글이 남는다
    @Test func hangulEscapeDoesNotCancel() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        view.compose(["ㅎ", "하", "한"])
        rig.escape()
        #expect(rig.store.cancels.isEmpty)
        #expect(view.string == "한")
        view.commitComposition("한")
        rig.spin()
        #expect(view.string == "한")
        rig.escape()
        #expect(rig.store.cancels == ["name"])
        #expect(rig.store.name == "한")
    }

    // MARK: 키보드

    // 누르면 바로 커서
    @Test(arguments: [SkillInputID.name, SkillInputID.body, SkillInputID.secret])
    func clickPutsCaretInField(id: String) {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        rig.window.makeFirstResponder(nil)
        let view = rig.field(id)
        rig.click(view)
        #expect(rig.window.firstResponder === view)
        rig.key("a", code: KeyCode.a)
        #expect(view.string == "a")
    }

    @Test func autofocusPutsCaretOnAppear() async {
        let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.skillinput.auto." + UUID().uuidString))
        defer { board.releaseGlobally() }
        let window = TerminalPanel(
            contentRect: NSRect(x: 160, y: 160, width: 300, height: 80), styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingView(rootView: SkillInputField(
            kind: .singleLine, label: "검색", text: .constant(""), accessibilityID: "skill.test.auto", autofocus: true, pasteboard: board))
        hosting.frame = NSRect(x: 0, y: 0, width: 300, height: 80)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        let appeared = await waitUntil(timeout: .seconds(5)) { window.firstResponder is SkillInputNSTextView }
        #expect(appeared)
        #expect((window.firstResponder as? SkillInputNSTextView)?.accessibilityIdentifier() == "skill.test.auto")
    }

    // Tab·⇧Tab 이동(여러 줄 칸도 Tab은 이동이고 탭 글자를 넣지 않는다)
    @Test func tabAndShiftTabMoveFocus() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let name = rig.focus(SkillInputID.name)
        let body = rig.field(SkillInputID.body)
        let secret = rig.field(SkillInputID.secret)
        rig.tab()
        #expect(rig.window.firstResponder === body)
        rig.tab()
        #expect(rig.window.firstResponder === secret)
        #expect(body.string == "")
        rig.backtab()
        #expect(rig.window.firstResponder === body)
        rig.backtab()
        #expect(rig.window.firstResponder === name)
        #expect(name.string == "" && body.string == "" && secret.string == "")
    }

    // 한 줄·비밀 칸의 Enter는 한 번 제출하고 줄바꿈을 넣지 않는다
    @Test(arguments: [SkillInputID.name, SkillInputID.secret])
    func enterSubmitsOnce(id: String) {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(id)
        rig.setText(id, "tok_example_x")
        rig.returnKey()
        // 누르고 있어 되풀이된 Enter는 다시 제출하지 않는다.
        rig.returnKey(isRepeat: true)
        rig.returnKey(isRepeat: true)
        #expect(rig.store.submits == [id == SkillInputID.name ? "name" : "secret"])
        #expect(view.string == "tok_example_x")
    }

    @Test func multiLineEnterInsertsNewline() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.body)
        rig.key("a", code: KeyCode.a)
        rig.returnKey()
        rig.key("b", code: KeyCode.b)
        #expect(view.string == "a\nb")
        #expect(rig.store.body == "a\nb")
        #expect(rig.store.submits.isEmpty)
    }

    @Test(arguments: [SkillInputID.name, SkillInputID.body, SkillInputID.secret])
    func escapeCancels(id: String) {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(id)
        rig.setText(id, "tok_example_y")
        rig.escape()
        #expect(rig.store.cancels.count == 1)
        // 글을 지울지는 화면이 정한다. 입력칸은 취소를 알리기만 한다.
        #expect(view.string == "tok_example_y")
    }

    // MARK: 비밀

    // 눈 버튼: 보기·가리기 때 글·커서·되돌리기·포커스가 그대로
    @Test func revealKeepsTextCaretAndUndo() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.secret)
        rig.paste("tok_example_eye")
        view.setSelectedRange(NSRange(location: 4, length: 3))
        #expect(view.isMasked)
        #expect(view.firstGlyphIsBullet)

        rig.pressReveal()
        #expect(!view.isMasked)
        #expect(!view.firstGlyphIsBullet)
        #expect(rig.field(SkillInputID.secret) === view)
        #expect(view.string == "tok_example_eye")
        #expect(view.selectedRange() == NSRange(location: 4, length: 3))
        #expect(rig.window.firstResponder === view)

        rig.pressReveal()
        #expect(view.isMasked)
        #expect(view.firstGlyphIsBullet)
        #expect(view.string == "tok_example_eye")
        #expect(view.selectedRange() == NSRange(location: 4, length: 3))
        #expect(rig.window.firstResponder === view)
        // 되돌리기 기록이 남아 있다.
        rig.key("z", code: KeyCode.z, .command)
        #expect(view.string == "")
        rig.key("z", code: KeyCode.z, [.command, .shift])
        #expect(view.string == "tok_example_eye")
        // 보이는 중에도 복사는 막혀 있다.
        rig.pressReveal()
        #expect(!view.isMasked)
        let count = rig.board.changeCount
        rig.key("a", code: KeyCode.a, .command)
        rig.key("c", code: KeyCode.c, .command)
        #expect(rig.board.changeCount == count)
    }

    // 화면을 떠나면 다시 가린다(창이 숨을 때, 칸이 화면에서 빠질 때)
    @Test func leavingScreenMasksAgain() async {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.secret)
        rig.paste("tok_example_leave")
        rig.pressReveal()
        #expect(!view.isMasked)
        rig.window.orderOut(nil)
        await rig.settle()
        rig.window.makeKeyAndOrderFront(nil)
        await rig.settle()
        #expect(rig.field(SkillInputID.secret).isMasked)
        #expect(rig.store.secret == "tok_example_leave")

        rig.pressReveal()
        #expect(!rig.field(SkillInputID.secret).isMasked)
        rig.store.showsSecret = false
        await rig.settle()
        #expect(rig.maybeField(SkillInputID.secret) == nil)
        rig.store.showsSecret = true
        await rig.settle()
        #expect(rig.field(SkillInputID.secret).isMasked)
        #expect(rig.field(SkillInputID.secret).firstGlyphIsBullet)
    }

    // 가린 값은 화면 낭독·끌어내기·서비스·찾기·글자 조회·그림으로 새지 않는다
    @Test func secretValueDoesNotLeak() throws {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.secret)
        let value = "tok_example_leak"
        rig.paste(value)
        view.selectAll(nil)
        let full = NSRange(location: 0, length: (value as NSString).length)

        for revealed in [false, true] {
            if revealed { rig.pressReveal() }
            #expect(view.isMasked == !revealed)
            // 화면 낭독: 보이는 중에도 값을 읽지 않는다.
            #expect(view.isAccessibilityProtectedContent())
            #expect(view.accessibilitySubrole() == .secureTextField)
            #expect(view.accessibilityValue() == String(repeating: "•", count: value.count))
            #expect(view.accessibilitySelectedText()?.contains("tok") == false)
            #expect(view.accessibilityString(for: full)?.contains("tok") == false)
            #expect(view.accessibilityAttributedString(for: full)?.string.contains("tok") == false)
            #expect(view.accessibilityRTF(for: full) == nil)
            for text in [view.accessibilityLabel(), view.accessibilityHelp(), view.accessibilityPlaceholderValue(), view.accessibilityTitle()] {
                #expect(text?.contains("tok_example") != true)
            }
            // 끌어내기·서비스 메뉴·글자 조회.
            #expect(view.writablePasteboardTypes.isEmpty)
            #expect(view.validRequestor(forSendType: .string, returnType: nil) == nil)
            #expect(view.writeSelection(to: rig.dragBoard, types: [.string]) == false)
            #expect(view.writeSelection(to: rig.dragBoard, type: .string) == false)
            #expect(rig.dragBoard.string(forType: .string) == nil)
            #expect(view.attributedSubstring(forProposedRange: full, actualRange: nil) == nil)
            // 찾기: 선택한 글을 찾기 칸으로 보내는 동작이 아무 일도 하지 않는다(찾기 클립보드의 바뀐 횟수만 본다).
            let find = NSPasteboard(name: .find)
            let findCount = find.changeCount
            let item = NSMenuItem(title: "", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "")
            item.tag = Int(NSFindPanelAction.setFindString.rawValue)
            view.performFindPanelAction(item)
            #expect(find.changeCount == findCount)
        }
        #expect(!view.usesFindBar)
        #expect(!view.isIncrementalSearchingEnabled)

        // 오른쪽 클릭 메뉴에 찾아보기·공유·서비스·말하기가 없다.
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: view.convert(NSPoint(x: 6, y: 6), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: rig.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        let titles = try #require(view.menu(for: event)).items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles == ["실행 취소", "다시 실행", "잘라내기", "복사", "붙여넣기", "모두 선택"])
    }

    // 가린 칸의 그림은 값에 따라 달라지지 않는다(길이가 같은 두 값의 화면이 같다)
    @Test func maskedPixelsDoNotDependOnValue() throws {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.secret)
        func snapshot(_ value: String) throws -> Data {
            rig.focus(SkillInputID.secret)
            rig.setText(SkillInputID.secret, value)
            // 커서가 그림에 섞이지 않게 다른 칸으로 옮긴다.
            rig.focus(SkillInputID.name)
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        let first = try snapshot("tok_example_AAAA iii")
        let second = try snapshot("WWWWWWWWWW 한글 mmmm..")
        if let folder = ProcessInfo.processInfo.environment["HEJO_SKILL_SHOTS"] {
            try first.write(to: URL(fileURLWithPath: folder).appendingPathComponent("masked-1.png"))
            try second.write(to: URL(fileURLWithPath: folder).appendingPathComponent("masked-2.png"))
        }
        #expect(first == second)
        let shorter = try snapshot("tok")
        #expect(first != shorter)
    }

    // 보안 입력: 비밀 칸에 커서가 있는 동안만 켜지고, 켠 수와 끈 수가 맞는다
    @Test func secureInputIsBalanced() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        rig.focus(SkillInputID.name)
        #expect(rig.secureOn == 0)
        rig.focus(SkillInputID.secret)
        #expect(rig.secureOn == 1 && rig.secureOff == 0)
        #expect(SkillSecureInput.shared.isOn)
        rig.pressReveal()
        rig.rerender()
        #expect(rig.secureOn == 1 && rig.secureOff == 0)
        rig.tab()
        #expect(rig.secureOn == 1 && rig.secureOff == 1)
        rig.focus(SkillInputID.secret)
        #expect(rig.secureOn == 2 && rig.secureOff == 1)
        // 창이 숨으면 끈다.
        rig.window.orderOut(nil)
        rig.spin()
        #expect(rig.secureOn == 2 && rig.secureOff == 2)
        #expect(!SkillSecureInput.shared.isOn)
        rig.window.makeKeyAndOrderFront(nil)
        rig.spin()
        rig.focus(SkillInputID.secret)
        #expect(rig.secureOn == 3 && rig.secureOff == 2)
        // 칸이 화면에서 빠지면 끈다.
        rig.store.showsSecret = false
        rig.spin()
        #expect(rig.secureOn == 3 && rig.secureOff == 3)
        #expect(!SkillSecureInput.shared.isOn)
    }

    // MARK: 잃지 않기

    // 저장 실패(오류 표시)·새로고침·목록 갱신으로 화면이 다시 그려져도 쓰던 글·커서·되돌리기가 남는다
    @Test(arguments: [SkillInputID.name, SkillInputID.body, SkillInputID.secret])
    func rerenderKeepsTextCaretAndUndo(id: String) {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(id)
        rig.paste("tok_example_keep")
        view.setSelectedRange(NSRange(location: 3, length: 2))
        rig.rerender()
        rig.store.error = "저장하지 못했어요"
        rig.spin()
        rig.store.dark = false
        rig.rerender()
        #expect(rig.field(id) === view)
        #expect(view.string == "tok_example_keep")
        #expect(view.selectedRange() == NSRange(location: 3, length: 2))
        #expect(rig.window.firstResponder === view)
        rig.key("z", code: KeyCode.z, .command)
        #expect(view.string == "")
    }

    // 바깥에서 text가 바뀌면 칸에 반영된다(비우기 포함). 비운 뒤에는 되돌리기로 값이 돌아오지 않는다
    @Test func externalChangeIsReflected() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let name = rig.focus(SkillInputID.name)
        rig.paste("쓰던 글")
        rig.store.name = "바깥에서 넣은 글"
        rig.spin()
        #expect(name.string == "바깥에서 넣은 글")

        let secret = rig.focus(SkillInputID.secret)
        rig.paste("tok_example_wipe")
        rig.store.secret = ""
        rig.spin()
        #expect(secret.string == "")
        rig.key("z", code: KeyCode.z, .command)
        #expect(secret.string == "")
        #expect(rig.store.secret == "")
        #expect(!secret.ownUndoManager.canUndo && !secret.ownUndoManager.canRedo)
    }

    // 조합 중에는 다시 그리기와 바깥 값 변경이 조합을 깨지 않는다. 비밀 칸의 비우기만은 조합보다 먼저다
    @Test func externalChangeDuringCompositionKeepsComposition() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let name = rig.focus(SkillInputID.name)
        name.compose(["ㅎ", "하", "한"])
        rig.rerender()
        #expect(name.hasMarkedText())
        #expect(name.string == "한")
        rig.store.name = "바깥 값"
        rig.spin()
        #expect(name.hasMarkedText())
        #expect(name.string == "한")
        name.commitComposition("한")
        rig.spin()
        #expect(name.string == "한")
        #expect(rig.store.name == "한")

        let secret = rig.focus(SkillInputID.secret)
        rig.paste("tok_example_c")
        secret.compose(["ㅎ", "하"])
        rig.store.secret = ""
        rig.spin()
        #expect(secret.string == "")
        #expect(!secret.hasMarkedText())
        #expect(rig.store.secret == "")
    }

    // 바깥 값이 한 박자 늦게 따라와도(값을 send로 보내는 화면) 쓰던 글과 커서가 밀리지 않는다
    @Test func laggingBindingDoesNotOverwriteTyping() async throws {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.lagged)
        let coordinator = try #require(view.delegate as? SkillInputTextArea.Coordinator)
        // 바깥 값이 따라오기 전에 두 번 쓴다.
        view.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.insertText("b", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(rig.store.lagged == "")
        // 먼저 알린 옛 값("a")이 늦게 돌아와도 덮지 않는다.
        coordinator.sync("a")
        #expect(view.string == "ab")
        #expect(view.selectedRange() == NSRange(location: 2, length: 0))
        await rig.settle()
        #expect(rig.store.lagged == "ab")
        #expect(view.string == "ab")
        // 이 칸이 알린 적 없는 값은 바깥에서 바꾼 것이므로 반영한다.
        rig.store.lagged = "바깥"
        await rig.settle()
        #expect(view.string == "바깥")
    }

    // MARK: 끌어 놓기

    @Test func droppedTextIsInsertedWhereDropped() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.field(SkillInputID.body)
        rig.setText(SkillInputID.body, "앞")
        rig.dragBoard.clearContents()
        rig.dragBoard.setString("끌어 온\n글", forType: .string)
        // 글 끝보다 오른쪽 아래에 놓으면 끝에 들어간다.
        let result = rig.drop(on: view, at: NSPoint(x: view.bounds.maxX - 4, y: 40))
        #expect(result.accepted)
        #expect(result.operation != [])
        #expect(view.string == "앞끌어 온\n글")
        #expect(rig.store.body == "앞끌어 온\n글")
        #expect(rig.window.firstResponder === view)
        // 되돌릴 수 있다.
        rig.key("z", code: KeyCode.z, .command)
        #expect(view.string == "앞")

        // 한 줄 칸에 줄바꿈이 든 글을 놓으면 붙여넣기와 같이 바꾸고 알린다.
        let name = rig.field(SkillInputID.name)
        #expect(rig.drop(on: name).accepted)
        #expect(rig.store.name == "끌어 온 글")
        #expect(name.accessibilityHelp()?.contains(SkillInputNotice.newlinesReplaced) == true)
    }

    @Test func droppedFolderFillsFolderField() throws {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-skillinput-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("메모.txt")
        try Data("내용".utf8).write(to: file)
        let folder = rig.field(SkillInputID.folder)
        rig.setText(SkillInputID.folder, "옛 경로")

        // 폴더: 칸 전체가 그 경로로 바뀐다.
        rig.dragBoard.clearContents()
        rig.dragBoard.writeObjects([dir as NSURL])
        let result = rig.drop(on: folder)
        #expect(result.accepted)
        #expect(result.operation != [])
        #expect(rig.store.folder == dir.path)

        // 파일은 받지 않고 알린다. 글은 그대로다.
        rig.dragBoard.clearContents()
        rig.dragBoard.writeObjects([file as NSURL])
        #expect(!rig.drop(on: folder).accepted)
        #expect(rig.store.folder == dir.path)
        #expect(folder.accessibilityHelp()?.contains(SkillInputNotice.foldersOnly) == true)

        // 폴더를 받지 않는 칸은 폴더를 놓아도 바뀌지 않는다.
        let name = rig.field(SkillInputID.name)
        rig.dragBoard.clearContents()
        rig.dragBoard.writeObjects([dir as NSURL])
        #expect(!name.acceptableDragTypes.contains(.fileURL))
        #expect(!name.acceptDrop(from: rig.dragBoard, windowPoint: .zero))
        #expect(rig.store.name == "")

        // 폴더 칸은 ⌘V로 복사한 폴더도 받는다.
        rig.focus(SkillInputID.folder)
        rig.setText(SkillInputID.folder, "")
        rig.board.clearContents()
        rig.board.writeObjects([dir as NSURL])
        rig.key("v", code: KeyCode.v, .command)
        #expect(rig.store.folder == dir.path)
    }

    // MARK: 모양

    // 한 줄 칸의 긴 글은 칸을 넓히지 않고 칸 안에서 옆으로 흐르며 커서를 따라간다
    @Test func longSingleLineScrollsInsideField() throws {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        let scroll = try #require(view.enclosingScrollView)
        let before = scroll.frame
        rig.paste(String(repeating: "긴 글 ", count: 400))
        rig.spin(0.2)
        #expect(scroll.frame == before)
        #expect(view.frame.width > scroll.frame.width)
        #expect(scroll.contentView.bounds.minX > 0)
        #expect(view.frame.height <= scroll.frame.height + 1)
    }

    // 여러 줄 칸은 글 끝으로 스크롤해 커서가 보인다
    @Test func multiLineScrollsToCaret() throws {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.body)
        let scroll = try #require(view.enclosingScrollView)
        rig.paste(String(repeating: "줄\n", count: 200))
        rig.spin(0.2)
        #expect(scroll.frame.height == 60)
        #expect(scroll.contentView.bounds.minY > 0)
        #expect(scroll.hasVerticalScroller)
    }

    // 밝은·어두운 화면에서 글자색이 바탕에 맞게 달라진다
    @Test func lightAndDarkAreDistinct() throws {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.field(SkillInputID.name)
        let dark = try #require(view.textColor?.usingColorSpace(.sRGB))
        #expect(dark == NSColor(TerminalPalette.make(isDark: true).composerInk).usingColorSpace(.sRGB))
        rig.store.dark = false
        rig.spin()
        let light = try #require(view.textColor?.usingColorSpace(.sRGB))
        #expect(light == NSColor(TerminalPalette.make(isDark: false).composerInk).usingColorSpace(.sRGB))
        #expect(light != dark)
        // 어두운 화면의 글자는 밝고, 밝은 화면의 글자는 어둡다.
        #expect(dark.brightnessComponent > light.brightnessComponent)
        #expect(view.insertionPointColor.usingColorSpace(.sRGB) == light)
    }

    // 글자 크기 설정을 키우면 글자와 칸이 함께 커진다
    @Test func textSizeFollowsSetting() throws {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.field(SkillInputID.name)
        rig.setText(SkillInputID.name, "크기")
        let scroll = try #require(view.enclosingScrollView)
        let size = try #require(view.font?.pointSize)
        let height = scroll.frame.height
        rig.store.typeSize = .xxxLarge
        rig.spin(0.2)
        #expect(try #require(view.font?.pointSize) > size)
        #expect(scroll.frame.height > height)
        #expect(view.string == "크기")
    }

    // 비활성 칸은 쓸 수 없고 모양이 구분된다
    @Test func disabledIsDistinctAndInert() throws {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        rig.setText(SkillInputID.name, "그대로")
        let enabledColor = try #require(view.textColor?.usingColorSpace(.sRGB))
        rig.store.enabled = false
        rig.spin()
        #expect(!view.isEditable)
        #expect(rig.window.firstResponder !== view)
        #expect(try #require(view.textColor?.usingColorSpace(.sRGB)) != enabledColor)
        #expect(view.isAccessibilityEnabled() == false)
        rig.click(view)
        #expect(rig.window.firstResponder !== view)
        rig.key("a", code: KeyCode.a)
        rig.paste("붙임")
        #expect(view.string == "그대로")
        #expect(rig.store.name == "그대로")
        rig.dragBoard.clearContents()
        rig.dragBoard.setString("끌기", forType: .string)
        #expect(!rig.drop(on: view).accepted)
        // 다시 켜면 쓰던 글 그대로 쓸 수 있다.
        rig.store.enabled = true
        rig.spin()
        #expect(view.isEditable)
        #expect(view.string == "그대로")
    }

    // MARK: 접근성

    // VoiceOver가 이름·도움말·오류를 읽는다
    @Test func voiceOverReadsNameHelpAndError() {
        let rig = SkillInputRig()
        defer { rig.tearDown() }
        let view = rig.field(SkillInputID.name)
        #expect(view.accessibilityLabel() == "이름")
        #expect(view.accessibilityIdentifier() == SkillInputID.name)
        #expect(view.accessibilityHelp() == "스킬 이름이에요")
        #expect(view.accessibilityPlaceholderValue() == "스킬 이름")
        #expect(view.isAccessibilityElement())
        rig.store.error = "이름을 적어 주세요"
        rig.spin()
        // 오류가 도움말보다 먼저 읽힌다.
        #expect(view.accessibilityHelp() == "이름을 적어 주세요. 스킬 이름이에요")
        rig.store.error = nil
        rig.spin()
        #expect(view.accessibilityHelp() == "스킬 이름이에요")
        rig.setText(SkillInputID.name, "읽을 글")
        #expect(view.accessibilityValue() == "읽을 글")

        #expect(rig.field(SkillInputID.body).accessibilityLabel() == "본문")
        #expect(rig.field(SkillInputID.secret).accessibilityLabel() == "키")
        #expect(rig.field(SkillInputID.secret).accessibilityHelp() == "저장한 값은 다시 볼 수 없어요")
    }
}
