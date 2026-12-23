// T-10b 문서: 실제 창의 글을 끌어 고르면 막대가 뜨고, 고른 글이 그대로 넘어가는가.
// 클립보드는 이름 있는 시험용만 쓰고, 일반 클립보드가 바뀌지 않았음을 함께 본다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
private final class PaperRig {
    let window: NSWindow
    let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.artifact.text." + UUID().uuidString))
    var quotes: [String] = []
    var opened: [URL] = []
    private let hosting: NSHostingView<AnyView>
    private let previousMenu: NSMenu?
    private let markdown: String
    private let canQuote: Bool

    init(_ markdown: String, size: NSSize = NSSize(width: 900, height: 420), zoom: Int = 100, canQuote: Bool = true) {
        self.markdown = markdown
        self.canQuote = canQuote
        board.clearContents()
        NSApplication.shared.finishLaunching()
        previousMenu = NSApp.mainMenu
        MainMenu.install(on: NSApp)
        window = TerminalPanel(
            contentRect: NSRect(origin: NSPoint(x: 120, y: 120), size: size), styleMask: TerminalWindowPolicy.styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        hosting = NSHostingView(rootView: AnyView(EmptyView()))
        hosting.frame = NSRect(origin: .zero, size: size)
        let container = NSView(frame: hosting.frame)
        container.addSubview(hosting)
        window.contentView = container
        show(zoom: zoom)
        keepTestLoopRunning()
        window.makeKeyAndOrderFront(nil)
        spin()
    }

    func show(zoom: Int) {
        hosting.rootView = AnyView(
            ArtifactDocumentView(markdown: markdown, zoom: zoom, onQuote: canQuote ? { [weak self] in self?.quotes.append($0) } : nil, pasteboard: board)
                .environment(\.openURL, OpenURLAction { [weak self] in self?.opened.append($0); return .handled }))
        spin()
    }

    func resize(width: CGFloat) {
        hosting.setFrameSize(NSSize(width: width, height: hosting.frame.height))
        spin()
    }

    var paper: ArtifactPaperScrollView {
        func search(_ view: NSView) -> ArtifactPaperScrollView? {
            if let found = view as? ArtifactPaperScrollView { return found }
            for child in view.subviews { if let found = search(child) { return found } }
            return nil
        }
        return search(hosting)!
    }

    var text: ArtifactPaperTextView { paper.textView }
    var bar: ArtifactQuoteBar { paper.bar }
    var scroll: NSScrollView { text.enclosingScrollView! }

    func select(_ part: String) {
        let range = (text.string as NSString).range(of: part)
        #expect(range.location != NSNotFound)
        text.setSelectedRange(range)
        spin()
    }

    /// 글자가 놓인 자리(종이 보기의 좌표).
    func rect(of part: String) -> NSRect {
        let manager = text.layoutManager!, origin = text.textContainerOrigin
        let glyphs = manager.glyphRange(forCharacterRange: (text.string as NSString).range(of: part), actualCharacterRange: nil)
        return text.convert(manager.boundingRect(forGlyphRange: glyphs, in: text.textContainer!).offsetBy(dx: origin.x, dy: origin.y), to: paper)
    }

    /// 마우스로 그 글자를 처음부터 끝까지 끈다.
    func drag(over part: String) {
        let area = rect(of: part)
        func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: paper.convert(NSPoint(x: x, y: area.minY + 8), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        inNestedRunLoop { [text] in
            NSApp.postEvent(event(.leftMouseDragged, area.midX), atStart: false)
            NSApp.postEvent(event(.leftMouseDragged, area.maxX), atStart: false)
            NSApp.postEvent(event(.leftMouseUp, area.maxX), atStart: false)
            text.mouseDown(with: event(.leftMouseDown, area.minX))
        }
        spin()
    }

    func key(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        if NSApp.keyWindow !== window { window.makeKeyAndOrderFront(nil) }
        #expect(NSApp.keyWindow === window, "시험 창이 키 창이 아니다")
        guard NSApp.keyWindow === window else { return }
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        expectGeneralPasteboardUnchanged { NSApp.sendEvent(event) }
        spin()
    }

    /// 줄이 바뀌는 글자 자리들.
    var lineBreaks: [Int] {
        var breaks: [Int] = []
        let manager = text.layoutManager!
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, _, _, glyphs, _ in breaks.append(glyphs.location) }
        return breaks
    }

    func spin() {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
        hosting.layoutSubtreeIfNeeded()
    }

    func tearDown() {
        window.orderOut(nil)
        window.close()
        NSApp.mainMenu = previousMenu
        board.releaseGlobally()
    }
}

@Suite(.serialized, .oneWindow) @MainActor struct ArtifactDocumentViewTests {
    private static let long = "# 일정표\n\n첫 문단입니다.\n\n고를 문장은 여기에 있다.\n\n" + (1...60).map { "\($0)번째 문단입니다. 종이 폭보다 길어서 줄이 바뀌도록 조금 길게 적어 둔 글이고 끝까지 읽을 필요는 없습니다." }.joined(separator: "\n\n")

    // MARK: 고르기

    @Test func 마우스로_끌어_고르면_글_위에_막대가_뜨고_고른_글이_넘어간다() {
        let rig = PaperRig(Self.long)
        defer { rig.tearDown() }
        #expect(rig.bar.isHidden)
        rig.drag(over: "고를 문장은")
        #expect((rig.text.string as NSString).substring(with: rig.text.selectedRange()) == "고를 문장은")
        #expect(!rig.bar.isHidden && !rig.bar.quoteButton.isHidden && !rig.bar.copyButton.isHidden)
        #expect(rig.bar.quoteButton.title == "이 부분 고치기" && rig.bar.copyButton.title == "복사")
        let area = rig.rect(of: "고를 문장은")
        #expect(rig.bar.frame.maxY <= area.minY && area.minY - rig.bar.frame.maxY < 20)
        #expect(abs(rig.bar.frame.midX - area.midX) < 2)
        rig.bar.quoteButton.performClick(nil)
        #expect(rig.quotes == ["고를 문장은"])
        #expect(rig.bar.isHidden)
    }

    @Test func 넘기는_글은_앞뒤_공백만_뗀다() {
        let rig = PaperRig("첫 줄  두 칸\n\n둘째 문단")
        defer { rig.tearDown() }
        rig.text.setSelectedRange(NSRange(location: 1, length: (rig.text.string as NSString).length - 1))
        rig.bar.quoteButton.performClick(nil)
        #expect(rig.quotes == ["줄  두 칸\n둘째 문단"])
        // 공백만 고르면 뜨지 않는다.
        rig.text.setSelectedRange(NSRange(location: 1, length: 1))
        #expect(rig.bar.isHidden)
    }

    @Test func 고칠_수_없으면_복사만_뜬다() {
        let rig = PaperRig(Self.long, canQuote: false)
        defer { rig.tearDown() }
        rig.select("첫 문단")
        #expect(!rig.bar.isHidden && rig.bar.quoteButton.isHidden && !rig.bar.copyButton.isHidden)
    }

    @Test func 한도를_넘게_고르면_고치기를_막고_까닭을_보인다() {
        let rig = PaperRig(String(repeating: "가", count: 4_001))
        defer { rig.tearDown() }
        rig.text.setSelectedRange(NSRange(location: 0, length: 4_001))
        #expect(!rig.bar.quoteButton.isEnabled && rig.bar.quoteButton.title.contains("4,000자"))
        #expect(rig.bar.copyButton.isEnabled)
        rig.text.setSelectedRange(NSRange(location: 0, length: 4_000))
        #expect(rig.bar.quoteButton.isEnabled)
        rig.bar.quoteButton.performClick(nil)
        #expect(rig.quotes.map(\.count) == [4_000])
    }

    @Test func 스크롤하면_따라가다_숨고_돌아오면_다시_뜨고_풀면_사라진다() {
        let rig = PaperRig(Self.long)
        defer { rig.tearDown() }
        rig.select("고를 문장은")
        let before = rig.bar.frame.minY
        let clip = rig.scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 30))
        #expect(!rig.bar.isHidden && abs(rig.bar.frame.minY - (before - 30)) <= 1)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 900))
        #expect(rig.bar.isHidden)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 0))
        #expect(!rig.bar.isHidden)
        rig.text.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(rig.bar.isHidden)
    }

    // MARK: 복사와 키보드

    @Test func 단축키와_단추는_보통_글로_복사한다() {
        let rig = PaperRig("**굵은** 글\n\n| 가 | 나 |\n|---|---|\n| 1 | 2 |")
        defer { rig.tearDown() }
        rig.window.makeFirstResponder(rig.text)
        rig.select("굵은 글")
        rig.key("c", code: KeyCode.c, .command)
        #expect(rig.board.string(forType: .string) == "굵은 글")
        #expect(rig.board.types?.contains(.rtf) != true)
        rig.select("가\n나\n1\n2")
        expectGeneralPasteboardUnchanged { rig.bar.copyButton.performClick(nil) }
        #expect(rig.board.string(forType: .string) == "가\t나\n1\t2")
        #expect(rig.bar.isHidden)
    }

    @Test func 키보드로_막대에_닿고_누르고_닫는다() {
        let rig = PaperRig(Self.long)
        defer { rig.tearDown() }
        rig.window.makeFirstResponder(rig.text)
        rig.select("첫 문단")
        rig.key("\t", code: 48)
        #expect(rig.window.firstResponder === rig.bar.quoteButton)
        rig.key("\t", code: 48)
        #expect(rig.window.firstResponder === rig.bar.copyButton)
        rig.key("\r", code: 36)
        #expect(rig.board.string(forType: .string) == "첫 문단")
        #expect(rig.bar.isHidden && rig.window.firstResponder === rig.text)

        rig.select("고를 문장은")
        rig.key("\u{1B}", code: 53)
        #expect(rig.bar.isHidden && rig.text.selectedRange().length > 0)
        rig.select("일정표")
        rig.key("\t", code: 48)
        rig.key(" ", code: 49)
        #expect(rig.quotes == ["일정표"])
    }

    // MARK: 종이

    @Test func 확대해도_줄바꿈이_그대로이고_종이는_가운데에_있다() {
        let rig = PaperRig(Self.long)
        defer { rig.tearDown() }
        #expect(rig.text.frame.width == ArtifactPaper.width)
        let breaks = rig.lineBreaks
        #expect(breaks.count > 100)
        for zoom in [50, 100, 150, 200] {
            rig.show(zoom: zoom)
            #expect(abs(rig.scroll.magnification - CGFloat(zoom) / 100) < 0.001)
            #expect(rig.lineBreaks == breaks)
            let shown = rig.text.convert(rig.text.bounds, to: rig.paper)
            #expect(abs(shown.width - ArtifactPaper.width * CGFloat(zoom) / 100) < 1)
            #expect(abs(shown.midX - rig.paper.bounds.midX) < 2, "\(zoom)%")
        }
    }

    @Test func 좁으면_종이가_폭에_맞고_넓어지면_돌아온다() {
        let rig = PaperRig(Self.long, size: NSSize(width: 480, height: 400))
        defer { rig.tearDown() }
        let area = rig.text.convert(rig.text.bounds, to: rig.paper)
        #expect(area.minX >= 0 && area.maxX <= 480)
        rig.resize(width: 1_000)
        let wide = rig.text.convert(rig.text.bounds, to: rig.paper)
        #expect(wide.width == ArtifactPaper.width && abs(wide.midX - 500) < 2)
    }

    @Test func 막대의_글은_막대_바탕에서_읽힌다() throws {
        for dark in [false, true] {
            let rig = PaperRig(Self.long)
            defer { rig.tearDown() }
            rig.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            rig.select("고를 문장은")
            let ground = try #require(rig.bar.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) })
            for button in [rig.bar.quoteButton, rig.bar.copyButton] {
                let ink = try #require(button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
                #expect(MarkdownContrast.ratio(Self.hex(ink), Self.hex(ground)) >= 4.5)
            }
            #expect(rig.text.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
        }
    }

    private static func hex(_ color: NSColor) -> UInt32 {
        let color = color.usingColorSpace(.sRGB)!
        return [color.redComponent, color.greenComponent, color.blueComponent].reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
    }

    @Test func 링크는_웹_주소만_연다() {
        let rig = PaperRig("[주소](https://example.com/a)")
        defer { rig.tearDown() }
        rig.text.clicked(onLink: URL(string: "https://example.com/a")!, at: 0)
        rig.text.clicked(onLink: URL(fileURLWithPath: "/tmp/a"), at: 0)
        #expect(rig.opened.map(\.absoluteString) == ["https://example.com/a"])
    }

    @Test func 고칠_수_없고_화면_읽기가_글을_읽는다() {
        let rig = PaperRig("# 제목\n\n본문")
        defer { rig.tearDown() }
        #expect(!rig.text.isEditable && rig.text.isSelectable)
        #expect(rig.text.accessibilityLabel() == "문서 내용")
        #expect(rig.text.accessibilityValue() == "제목\n본문\n")
        #expect(rig.bar.copyButton.accessibilityLabel() == "복사")
        #expect(rig.bar.copyButton.accessibilityIdentifier() == "artifact.document.copy")
    }
}
