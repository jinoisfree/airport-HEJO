// 표 보기와 칸 고치기를 실제 창에서 마우스와 키 이벤트로 시험한다(키는 `NSApplication.sendEvent`로 주 메뉴까지 거친다).
// 클립보드는 이름 있는 시험용만 쓰고, 동작마다 일반 클립보드가 그대로인지 확인한다.
import AppKit
import Observation
import SwiftUI
import Testing
@testable import HejoApp

@MainActor @Observable
private final class TableText {
    var text: String
    var zoom = 100
    init(_ text: String) { self.text = text }
}

private struct TableEditorHost: View {
    @Bindable var model: TableText
    let pasteboard: NSPasteboard
    var body: some View { ArtifactTableEditor(text: $model.text, zoom: model.zoom, pasteboard: pasteboard) }
}

@MainActor
private final class TableRig {
    let window: NSWindow
    let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.table." + UUID().uuidString))
    let model: TableText
    private let previousMenu: NSMenu?

    init(_ text: String = "", width: CGFloat = 900, view: ((NSPasteboard) -> AnyView)? = nil) {
        model = TableText(text)
        board.clearContents()
        NSApplication.shared.finishLaunching()
        previousMenu = NSApp.mainMenu
        MainMenu.install(on: NSApp)
        window = TerminalPanel(
            contentRect: NSRect(x: 80, y: 80, width: width, height: 600), styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view?(board) ?? AnyView(TableEditorHost(model: model, pasteboard: board)))
        keepTestLoopRunning()
        window.makeKeyAndOrderFront(nil)
        spin()
    }

    func find<T: NSView>(_ type: T.Type, _ matches: (T) -> Bool = { _ in true }) -> T? {
        func search(_ view: NSView) -> T? {
            if let found = view as? T, matches(found) { return found }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        return search(window.contentView!)
    }

    var grid: ArtifactGridView { find(ArtifactGridView.self)! }
    var editor: ArtifactGridEditorView { find(ArtifactGridEditorView.self)! }
    var field: ArtifactCellTextView { editor.field }
    var bar: ArtifactGridBar { find(ArtifactGridBar.self)! }

    func spin() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03)) }

    private func send(_ event: NSEvent?) {
        if NSApp.keyWindow !== window { window.makeKeyAndOrderFront(nil) }
        guard NSApp.keyWindow === window, let event else {
            Issue.record("시험 창이 키 창이 아니다")
            return
        }
        expectGeneralPasteboardUnchanged { NSApp.sendEvent(event) }
        spin()
    }

    func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        send(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code))
    }

    func command(_ letter: String, _ code: UInt16, shift: Bool = false) {
        key(shift ? letter.uppercased() : letter, code, shift ? [.command, .shift] : .command)
    }

    func enter(_ flags: NSEvent.ModifierFlags = []) { key("\r", 36, flags) }
    func tab(shift: Bool = false) { key(shift ? "\u{19}" : "\t", 48, shift ? .shift : []) }
    func escape() { key("\u{1B}", 53) }
    enum Arrow: UInt16 { case left = 123, right, down, up }
    func arrow(_ arrow: Arrow, _ flags: NSEvent.ModifierFlags = []) {
        let code: [Arrow: Int] = [.up: NSUpArrowFunctionKey, .down: NSDownArrowFunctionKey, .left: NSLeftArrowFunctionKey, .right: NSRightArrowFunctionKey]
        key(String(UnicodeScalar(UInt16(code[arrow]!))!), arrow.rawValue, flags.union([.function, .numericPad]))
    }
    /// 글자 하나씩 친다.
    func type(_ text: String) { for character in text { key(String(character), 0) } }

    func mouse(_ type: NSEvent.EventType, _ row: Int, _ column: Int, _ flags: NSEvent.ModifierFlags = []) {
        let box = grid.grid.rect(ArtifactCell(row: row, column: column))
        send(NSEvent.mouseEvent(
            with: type, location: grid.convert(CGPoint(x: box.midX, y: box.midY), to: nil), modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func click(_ row: Int, _ column: Int, _ flags: NSEvent.ModifierFlags = []) {
        mouse(.leftMouseDown, row, column, flags)
        mouse(.leftMouseUp, row, column, flags)
    }

    func drag(from: (Int, Int), to: (Int, Int)) {
        mouse(.leftMouseDown, from.0, from.1)
        mouse(.leftMouseDragged, to.0, to.1)
        mouse(.leftMouseUp, to.0, to.1)
    }

    func put(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }

    var copied: String? { board.string(forType: .string) }

    func tearDown() {
        window.orderOut(nil)
        window.close()
        NSApp.mainMenu = previousMenu
        board.releaseGlobally()
    }
}

private func range(_ a: (Int, Int), _ b: (Int, Int)) -> ArtifactCellRange {
    ArtifactCellRange(ArtifactCell(row: a.0, column: a.1), ArtifactCell(row: b.0, column: b.1))
}

@Suite("아티팩트 표: 칸 고치기", .serialized, .oneWindow)
@MainActor
struct ArtifactTableEditorTests {
    private static let text = "\"이름\",무게\r\nA,\"1kg\"\r\nB,2kg\r\n"

    @Test func 칸을_누르면_바로_고치고_Enter는_저장하고_내려간다() {
        let rig = TableRig(Self.text)
        defer { rig.tearDown() }
        rig.click(1, 0)
        #expect(rig.editor.openCell == ArtifactCell(row: 1, column: 0))
        #expect(rig.window.firstResponder === rig.field)
        rig.command("a", 0)
        rig.type("Cd")
        // 저장 단추를 바로 눌러도 빠지지 않게 치는 대로 전한다.
        #expect(rig.model.text == "\"이름\",무게\r\nCd,\"1kg\"\r\nB,2kg\r\n")
        rig.enter()
        #expect(rig.editor.openCell == ArtifactCell(row: 2, column: 0))
        #expect(rig.field.string == "B")
        // 옮겨 온 칸은 통째로 골라져 있어 바로 갈아 쓴다.
        rig.type("E")
        rig.enter()
        #expect(rig.editor.openCell == nil)
        #expect(rig.model.text == "\"이름\",무게\r\nCd,\"1kg\"\r\nE,2kg\r\n")
    }

    @Test func Tab은_옆_칸으로_가고_Esc는_그_칸만_되돌린다() {
        let rig = TableRig(Self.text)
        defer { rig.tearDown() }
        rig.click(1, 0)
        rig.type("x")
        rig.tab()
        #expect(rig.editor.openCell == ArtifactCell(row: 1, column: 1))
        rig.type("9")
        rig.escape()
        #expect(rig.editor.openCell == nil)
        #expect(ArtifactTable(csv: rig.model.text).rows[1][1] == "1kg")
        #expect(ArtifactTable(csv: rig.model.text).rows[1][0].contains("x"))
        rig.enter()
        rig.tab()
        #expect(rig.editor.openCell == ArtifactCell(row: 2, column: 0))
        rig.tab(shift: true)
        #expect(rig.editor.openCell == ArtifactCell(row: 1, column: 1))
    }

    @Test func 조합_중인_Enter는_글자만_확정한다() {
        let rig = TableRig(Self.text)
        defer { rig.tearDown() }
        rig.click(1, 0)
        rig.command("a", 0)
        rig.field.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        rig.spin()
        #expect(rig.field.hasMarkedText())
        // 조합 중인 글자도 저장에 들어간다.
        #expect(ArtifactTable(csv: rig.model.text).rows[1][0] == "한")
        rig.enter()
        #expect(rig.editor.openCell == ArtifactCell(row: 1, column: 0))
        #expect(rig.field.string == "한")
        rig.field.unmarkText()
        rig.enter()
        #expect(rig.editor.openCell == ArtifactCell(row: 2, column: 0))
        #expect(ArtifactTable(csv: rig.model.text).rows[1][0] == "한")
    }

    @Test func 옵션_Enter는_칸_안에서_줄을_바꾼다() {
        let rig = TableRig(Self.text)
        defer { rig.tearDown() }
        rig.click(1, 0)
        rig.field.setSelectedRange(NSRange(location: 1, length: 0))
        rig.enter(.option)
        rig.type("b")
        rig.enter()
        #expect(rig.model.text == "\"이름\",무게\r\n\"A\nb\",\"1kg\"\r\nB,2kg\r\n")
    }

    @Test func 방향키로_칸을_옮긴다() {
        let rig = TableRig(Self.text)
        defer { rig.tearDown() }
        rig.click(1, 0)
        rig.arrow(.down)
        #expect(rig.editor.openCell == ArtifactCell(row: 2, column: 0))
        rig.arrow(.right)
        #expect(rig.editor.openCell == ArtifactCell(row: 2, column: 1))
        rig.arrow(.up)
        #expect(rig.editor.openCell == ArtifactCell(row: 1, column: 1))
        // 글 안에서는 커서가 움직인다.
        rig.field.isFresh = false
        rig.field.setSelectedRange(NSRange(location: 1, length: 0))
        rig.arrow(.left)
        #expect(rig.editor.openCell == ArtifactCell(row: 1, column: 1))
        rig.arrow(.left)
        #expect(rig.editor.openCell == ArtifactCell(row: 1, column: 0))
    }

    @Test func 실행_취소는_칸과_줄과_열에_모두_된다() {
        let rig = TableRig("a,b\n1,2\n")
        defer { rig.tearDown() }
        rig.click(1, 0)
        rig.command("a", 0)
        rig.type("7")
        rig.command("z", 6)
        #expect(rig.model.text == "a,b\n1,2\n")
        rig.command("z", 6, shift: true)
        #expect(rig.model.text == "a,b\n7,2\n")
        rig.enter()
        rig.editor.perform(.rowBelow)
        rig.editor.perform(.columnRight)
        let last = rig.model.text
        #expect(last == "a,,b\n7,,2\n,,\n")
        rig.command("z", 6)
        #expect(rig.model.text == "a,b\n7,2\n,\n")
        rig.command("z", 6)
        #expect(rig.model.text == "a,b\n7,2\n")
        rig.command("z", 6)
        #expect(rig.model.text == "a,b\n1,2\n")
        for _ in 0..<3 { rig.command("z", 6, shift: true) }
        #expect(rig.model.text == last)
    }

    @Test func 엑셀에서_복사한_여러_칸을_고른_칸부터_채운다() {
        let rig = TableRig("a,b\n1,2\n")
        defer { rig.tearDown() }
        rig.put("x\ty,z\r\n\"두\n줄\"\tw\r\n")
        rig.click(1, 1)
        rig.command("v", 9)
        #expect(ArtifactTable(csv: rig.model.text).rows == [["a", "b"], ["1", "x", "y,z"], ["", "두\n줄", "w"]])
        #expect(rig.editor.selection == range((1, 1), (2, 2)))
        rig.command("z", 6)
        #expect(rig.model.text == "a,b\n1,2\n")
        // 칸 하나를 복사한 글은 커서 자리에 들어간다.
        rig.put("끝\r\n")
        rig.click(1, 1)
        rig.field.setSelectedRange(NSRange(location: 1, length: 0))
        rig.command("v", 9)
        #expect(rig.model.text == "a,b\n1,2끝\n")
    }

    @Test func 쓰던_칸에_여러_줄을_붙이면_아래_칸을_덮지_않는다() {
        let rig = TableRig("주소,메모\n서울 ,가\n부산,나")
        defer { rig.tearDown() }
        rig.click(1, 0)
        rig.field.setSelectedRange(NSRange(location: 3, length: 0))
        rig.put("마포구\r\n합정동\r\n")
        rig.command("v", 9)
        rig.enter()
        #expect(ArtifactTable(csv: rig.model.text).rows == [["주소", "메모"], ["서울 마포구\n합정동", "가"], ["부산", "나"]])
    }

    @Test func 칸_안의_글을_복사하고_잘라낸다() {
        let rig = TableRig("a,b\n글자,2\n")
        defer { rig.tearDown() }
        rig.click(1, 0)
        rig.command("a", 0)
        rig.command("c", 8)
        #expect(rig.copied == "글자")
        rig.command("x", 7)
        #expect(rig.model.text == "a,b\n,2\n")
        rig.command("v", 9)
        #expect(rig.model.text == "a,b\n글자,2\n")
    }

    @Test func 여러_칸을_골라_복사하고_비운다() {
        let rig = TableRig("a,b\n1,2\n3,4\n")
        defer { rig.tearDown() }
        rig.drag(from: (1, 0), to: (2, 1))
        #expect(rig.editor.openCell == nil)
        rig.command("c", 8)
        #expect(rig.copied == "1\t2\n3\t4\n")
        rig.key("\u{7F}", 51)
        #expect(rig.model.text == "a,b\n,\n,\n")
        rig.command("z", 6)
        rig.click(1, 0)
        rig.escape()
        rig.click(2, 0, .shift)
        #expect(rig.editor.selection == range((1, 0), (2, 0)))
        // 고른 채 글자를 치면 첫 칸을 갈아 쓴다.
        rig.type("9")
        #expect(rig.model.text == "a,b\n9,2\n3,4\n")
    }

    @Test func 오른쪽_클릭_메뉴로_줄과_열을_바꾼다() throws {
        let rig = TableRig("a,b\n1,2\n3,4\n")
        defer { rig.tearDown() }
        func menu(_ row: Int, _ column: Int) throws -> NSMenu {
            let box = rig.grid.grid.rect(ArtifactCell(row: row, column: column))
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: rig.grid.convert(CGPoint(x: box.midX, y: box.midY), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: rig.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            return try #require((rig.editor.openCell == nil ? rig.editor : rig.field as NSView).menu(for: event))
        }
        func run(_ menu: NSMenu, _ title: String) throws {
            menu.update()
            let index = menu.indexOfItem(withTitle: title)
            try #require(index >= 0)
            #expect(menu.items[index].isEnabled, "\(title)")
            menu.performActionForItem(at: index)
            rig.spin()
        }
        try run(menu(1, 0), "위에 줄 추가")
        #expect(rig.model.text == "a,b\n,\n1,2\n3,4\n")
        try run(menu(1, 0), "줄 지우기")
        #expect(rig.model.text == "a,b\n1,2\n3,4\n")
        try run(menu(1, 1), "왼쪽에 열 추가")
        #expect(rig.model.text == "a,,b\n1,,2\n3,,4\n")
        try run(menu(1, 1), "열 지우기")
        #expect(rig.model.text == "a,b\n1,2\n3,4\n")

        // 연 칸의 메뉴에도 편집과 줄·열 항목이 함께 있다.
        rig.click(1, 0)
        rig.field.selectAll(nil)
        let open = try menu(1, 0)
        #expect(open.items.map(\.title).filter { !$0.isEmpty } == [
            "잘라내기", "복사", "붙여넣기", "모두 선택", "위에 줄 추가", "아래에 줄 추가", "줄 지우기", "왼쪽에 열 추가", "오른쪽에 열 추가", "열 지우기",
        ])
        try run(open, "복사")
        #expect(rig.copied == "1")

        // 머리 위에는 줄을 넣지 않는다.
        let head = try menu(0, 0)
        rig.escape()
        rig.editor.selection = range((0, 0), (0, 0))
        head.update()
        #expect(!head.items[head.indexOfItem(withTitle: "위에 줄 추가")].isEnabled)
    }

    @Test func 빈_표에도_쓸_수_있고_밖에서_바뀐_글을_따른다() {
        let rig = TableRig("")
        defer { rig.tearDown() }
        rig.click(0, 0)
        rig.type("q")
        rig.enter()
        #expect(rig.model.text == "q")
        rig.model.text = "새,글\n"
        rig.spin()
        #expect(rig.editor.table.rows == [["새", "글"]])
        rig.command("z", 6)
        #expect(rig.model.text == "새,글\n")
    }

    @Test func 쓰는_중에_확대해도_글이_남는다() {
        let rig = TableRig("a,b\n1,2\n")
        defer { rig.tearDown() }
        rig.click(1, 0)
        rig.command("a", 0)
        rig.type("8")
        rig.model.zoom = 150
        rig.spin()
        #expect(rig.editor.style.zoom == 150)
        #expect(rig.model.text == "a,b\n8,2\n")
        rig.command("z", 6)
        #expect(rig.model.text == "a,b\n1,2\n")
    }

    @Test func 자동으로_글을_바꾸지_않고_이름을_단다() {
        let rig = TableRig("이름,무게\nA,1\n")
        defer { rig.tearDown() }
        rig.click(1, 1)
        let field = rig.field
        #expect(!field.isAutomaticQuoteSubstitutionEnabled && !field.isAutomaticDashSubstitutionEnabled)
        #expect(!field.isAutomaticSpellingCorrectionEnabled && !field.isAutomaticTextReplacementEnabled && !field.isAutomaticTextCompletionEnabled)
        #expect(field.accessibilityLabel() == "A 줄의 무게 칸")
    }
}

@Suite("아티팩트 표: 보기", .serialized, .oneWindow)
@MainActor
struct ArtifactTableViewTests {
    private static let table = ArtifactTable(csv: "모델,무게,가격\nA 14형,1.4kg,219만\nB 13형,1.1kg,168만\n")

    private final class Quotes { var texts: [String] = [] }

    @Test func 칸을_고르면_막대가_뜨고_고치기로_넘긴다() {
        let quotes = Quotes()
        let rig = TableRig { board in AnyView(ArtifactTableView(table: Self.table, onQuote: { quotes.texts.append($0) }, pasteboard: board)) }
        defer { rig.tearDown() }
        #expect(rig.bar.isHidden)
        rig.click(1, 1)
        #expect(!rig.bar.isHidden)
        let area = rig.bar.superview!.convert(rig.grid.grid.rect(ArtifactCell(row: 1, column: 1)), from: rig.grid)
        #expect(rig.bar.frame.maxY <= area.minY)
        rig.bar.quoteButton.performClick(nil)
        #expect(quotes.texts == ["A 14형 줄의 무게 칸: 1.4kg"])
        #expect(rig.bar.isHidden)

        rig.drag(from: (1, 0), to: (2, 1))
        // 키보드로도 막대에 닿는다.
        rig.tab()
        rig.enter()
        #expect(quotes.texts.last == "모델,무게\nA 14형,1.4kg\nB 13형,1.1kg")
    }

    @Test func 넓혀_고르고_탭으로_나눈_글로_복사한다() {
        let rig = TableRig { board in AnyView(ArtifactTableView(table: Self.table, pasteboard: board)) }
        defer { rig.tearDown() }
        rig.click(1, 0)
        rig.click(2, 1, .shift)
        rig.command("c", 8)
        #expect(rig.copied == "A 14형\t1.4kg\nB 13형\t1.1kg\n")
        // 고치기를 부탁할 수 없으면 복사만 있다.
        #expect(rig.bar.quoteButton.isHidden)
        rig.arrow(.right, .shift)
        #expect(rig.grid.selection == range((1, 0), (2, 2)))
        rig.command("a", 0)
        #expect(rig.grid.selection == range((0, 0), (2, 2)))
        rig.escape()
        #expect(rig.grid.selection == nil)
        #expect(rig.bar.isHidden)
    }

    @Test func 줄이_아주_많아도_보이는_곳만_그린다() throws {
        let table = ArtifactTable(rows: (0..<5000).map { row in (0..<10).map { "\(row * $0)" } })
        let clock = ContinuousClock()
        var rig: TableRig!
        let elapsed = clock.measure { rig = TableRig { board in AnyView(ArtifactTableView(table: table, sheet: true, pasteboard: board)) } }
        defer { rig.tearDown() }
        #expect(elapsed < .seconds(3), "\(elapsed)")
        #expect(rig.grid.grid.rowCount == 5000)
        #expect(rig.grid.frame.height > 100_000)
        let canvas = try #require(rig.grid.subviews.first)
        #expect(canvas.frame.height < 1300)
        #expect((rig.grid.accessibilityChildren()?.count ?? 0) < 400)
        // 끝까지 내려도 그 자리를 그린다.
        rig.grid.scrollToVisible(rig.grid.grid.rect(ArtifactCell(row: 4999, column: 0)))
        rig.spin()
        #expect(canvas.frame.maxY >= rig.grid.grid.rect(ArtifactCell(row: 4999, column: 0)).maxY)
        #expect(canvas.frame.height < 1300)
    }

    @Test(arguments: [620, 1280]) func 열이_많으면_가로로_넘긴다(width: Int) {
        let table = ArtifactTable(rows: [(0..<30).map { "열 \($0)" }, (0..<30).map { "\($0)" }])
        let rig = TableRig(width: CGFloat(width)) { board in AnyView(ArtifactTableView(table: table, pasteboard: board)) }
        defer { rig.tearDown() }
        #expect(rig.grid.frame.width > rig.window.contentView!.bounds.width)
        #expect(rig.grid.enclosingScrollView!.frame.width <= rig.window.contentView!.bounds.width)
    }
}
