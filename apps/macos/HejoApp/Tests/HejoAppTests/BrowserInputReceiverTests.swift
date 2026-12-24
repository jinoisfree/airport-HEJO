import AppKit
import HejoCore
import Testing
@testable import HejoApp

@MainActor
@Suite("브라우저 공용 입력")
struct BrowserInputReceiverTests {
    @Test("한글은 조합 확정 후 한 번만 보내고 특수키와 휠은 사이트 입력으로 변환한다")
    func keyboard() throws {
        _ = NSApplication.shared
        let view = BrowserInputEventView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: CGPoint(x: 50, y: 75), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        var clickCount = 0
        var blurred = false
        view.onBlur = { blurred = true }
        var text: [String] = [], keys: [String] = []
        view.send = {
            switch $0 {
            case .click(let point):
                #expect(point == CGPoint(x: 0.25, y: 0.25))
                clickCount += 1
                return clickCount != 2
            case .text(let value): text.append(value)
            case .key(let key): keys.append(key)
            default: Issue.record("예상하지 않은 입력")
            }
            return true
        }
        let range = NSRange(location: NSNotFound, length: 0)
        view.insertText("before", replacementRange: range)
        view.mouseDown(with: click)
        view.setMarkedText("ㅎ", selectedRange: NSRange(), replacementRange: range)
        view.setMarkedText("한", selectedRange: NSRange(), replacementRange: range)
        #expect(view.hasMarkedText() && text.isEmpty)
        view.insertText(NSAttributedString(string: "한"), replacementRange: range)
        view.unmarkText()
        view.insertText("\n", replacementRange: range)
        view.setMarkedText("ㄱ", selectedRange: NSRange(), replacementRange: range)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(blurred && !view.hasMarkedText())
        view.insertText("after", replacementRange: range)
        view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        view.unmarkText()
        view.mouseDown(with: click)
        view.insertText("rejected", replacementRange: range)
        #expect(text == ["한"])
        view.mouseDown(with: click)
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        view.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        #expect(keys == ["Backspace", "Enter", "ArrowLeft"])
        #expect(BrowserInputEventView.scrollPixels(-1, precise: false) == 40)
        #expect(BrowserInputEventView.scrollPixels(900, precise: true) == -800)
    }

    /// 창에 올린 입력 뷰와 시험용 클립보드. 보낸 입력을 순서대로 기록한다.
    @MainActor
    private final class PasteRig {
        let view = BrowserInputEventView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let window: NSWindow
        let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.browserinput." + UUID().uuidString))
        var events: [String] = []

        init() {
            _ = NSApplication.shared
            window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            board.clearContents()
            view.pasteboard = board
            view.send = { [weak self] in
                switch $0 {
                case .click: self?.events.append("click")
                case .text(let text): self?.events.append(text)
                case .key(let key): self?.events.append(key)
                case .wheel(let delta, _): self?.events.append(String(delta))
                case .scroll: Issue.record("예상하지 않은 입력")
                }
                return true
            }
        }

        func click() throws {
            view.mouseDown(with: try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: 50, y: 75), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }

        func copy(_ text: String) {
            board.clearContents()
            board.setString(text, forType: .string)
        }

        var menuEnabled: Bool {
            view.validateUserInterfaceItem(NSMenuItem(title: "", action: #selector(NSText.paste(_:)), keyEquivalent: ""))
        }

        func close() {
            window.contentView = nil
            board.releaseGlobally()
        }
    }

    @Test("붙여넣기는 화면을 눌러 키보드를 받는 동안 클립보드에 글이 있을 때만 켜지고 초점이 없으면 무시한다")
    func pasteAvailability() throws {
        let rig = PasteRig()
        defer { rig.close() }
        rig.copy("예시")
        #expect(!rig.menuEnabled)
        rig.view.paste(nil)
        #expect(rig.events.isEmpty)
        try rig.click()
        #expect(rig.menuEnabled)
        rig.board.clearContents()
        #expect(!rig.menuEnabled)
        rig.board.setData(Data([0]), forType: .png)
        #expect(!rig.menuEnabled)
        rig.view.paste(nil)
        rig.copy("예시")
        rig.view.paste(nil)
        #expect(rig.events == ["click", "예시"])
        rig.window.makeFirstResponder(nil)
        #expect(!rig.menuEnabled)
        rig.view.paste(nil)
        #expect(rig.events == ["click", "예시"])
    }

    @Test("붙여넣을 글은 줄바꿈 표기를 맞추고 끝의 줄바꿈만 뗀다", arguments: [
        ("a\r\nb\rc\u{2028}d\u{2029}e\nf", "a\nb\nc\nd\ne\nf"),
        ("a\r\n\r\nb\n\r\nc", "a\n\nb\n\nc"),
        ("\n가\t나 \r\n\n\u{2029}", "\n가\t나 "),
        ("\r\n\n\u{2028}", ""),
        ("a\u{0}b\u{85}", "a\u{0}b\u{85}"),
    ])
    func pasteCleaning(_ copied: String, _ expected: String) {
        #expect(Array(BrowserInputEventView.pasteText(copied).unicodeScalars) == Array(expected.unicodeScalars))
    }

    @Test("붙여넣기는 모은 휠과 조합 중인 한글 뒤에 글 전체를 한 번 넘기고 정리해서 빈 글이면 보내지 않는다")
    func pasteOrder() throws {
        let rig = PasteRig()
        defer { rig.close() }
        try rig.click()
        rig.view.setMarkedText("한", selectedRange: NSRange(), replacementRange: NSRange())
        rig.copy("\r\n")
        rig.view.paste(nil)
        #expect(rig.view.hasMarkedText())
        rig.view.scroll(at: .zero, deltaY: -7, precise: true)
        // 길이 검사는 받는 쪽이 한다. 여기서 자르거나 나누지 않는다.
        let long = String(repeating: "가", count: ScreenText.maxLength + 1)
        rig.copy(long + "\r\n")
        rig.view.paste(nil)
        #expect(!rig.view.hasMarkedText())
        rig.view.unmarkText()
        rig.view.insertText("뒤", replacementRange: NSRange())
        #expect(rig.events == ["click", "7", "한", long, "뒤"])
    }

    @Test("조합 중 붙여넣기는 조합을 먼저 확정하고, 입력기가 다시 확정해도 한 번만 보내며 새로 쓴 같은 글자는 보낸다")
    func pasteDuringComposition() throws {
        let rig = PasteRig()
        defer { rig.close() }
        let range = NSRange(location: NSNotFound, length: 0)
        try rig.click()
        rig.copy("abc")
        rig.view.setMarkedText("ㅎ", selectedRange: NSRange(), replacementRange: range)
        rig.view.setMarkedText("하", selectedRange: NSRange(), replacementRange: range)
        rig.view.paste(nil)
        rig.view.insertText("하", replacementRange: range)
        rig.view.unmarkText()
        #expect(rig.events == ["click", "하", "abc"])
        #expect(!rig.view.hasMarkedText())

        rig.view.setMarkedText("하", selectedRange: NSRange(), replacementRange: range)
        rig.view.paste(nil)
        rig.view.setMarkedText("하", selectedRange: NSRange(), replacementRange: range)
        rig.view.insertText("하", replacementRange: range)
        #expect(rig.events == ["click", "하", "abc", "하", "abc", "하"])
    }

    @Test("타자도 화면에 보내는 글의 제한을 쓴다")
    func typedText() throws {
        let rig = PasteRig()
        defer { rig.close() }
        try rig.click()
        let longest = String(repeating: "가", count: ScreenText.maxLength)
        for text in [longest, longest + "가", "a\u{7}", "a\nb"] {
            rig.view.insertText(text, replacementRange: NSRange())
        }
        #expect(rig.events == ["click", longest, "a\nb"])
    }

    @Test("휠은 실제 포인터 위치를 포함하고 이미지 밖이나 이동량이 없는 이벤트는 무시한다")
    func wheel() {
        let view = BrowserInputEventView(frame: CGRect(x: 20, y: 10, width: 200, height: 100))
        var points: [CGPoint] = []
        var pixels: [Int] = []
        view.send = {
            guard case .wheel(let delta, let point) = $0 else {
                Issue.record("포인터 좌표 누락")
                return false
            }
            points.append(point)
            pixels.append(delta)
            return true
        }
        view.scroll(at: CGPoint(x: 150, y: 25), deltaY: -12, precise: true)
        view.scroll(at: .zero, deltaY: 1, precise: false)
        view.scroll(at: CGPoint(x: 200, y: 50), deltaY: 1, precise: false)
        view.scroll(at: CGPoint(x: 50, y: 100), deltaY: 1, precise: false)
        view.scroll(at: .zero, deltaY: .nan, precise: true)
        view.scroll(at: .zero, deltaY: 0, precise: true)
        #expect(points == [CGPoint(x: 0.75, y: 0.25), .zero])
        #expect(pixels == [12, -40])
    }

    @Test("한 프레임 안의 방향 전환과 포인터 이동은 앞선 휠의 위치와 이동량을 보존한다")
    func reverseAndMove() {
        let view = BrowserInputEventView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        var points: [CGPoint] = []
        var pixels: [Int] = []
        view.send = {
            guard case .wheel(let delta, let point) = $0 else { return false }
            points.append(point)
            pixels.append(delta)
            return true
        }
        let start = CGPoint(x: 100, y: 50)
        view.scroll(at: start, deltaY: -14, precise: true)
        view.scroll(at: start, deltaY: 14, precise: true)
        view.scroll(at: .zero, deltaY: 3, precise: true)
        view.scroll(at: .zero, deltaY: -1, precise: false)
        #expect(pixels == [14, -14, -3, 40])
        #expect(points == [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.5), .zero, .zero])
    }

    @Test("같은 문서의 다음 화면에서도 관성에 소수 이동량을 합치고 취소 후에는 멈춘다")
    func momentum() {
        let view = BrowserInputEventView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        var pixels: [Int] = []
        view.bind { _ in Issue.record("이전 화면 입력"); return false }
        view.scroll(at: .zero, deltaY: -0.375, precise: true, phase: .began)
        view.scroll(at: .zero, deltaY: 0, precise: true, phase: .ended)
        // 같은 문서의 다음 화면: 전송 함수만 바뀌고 남은 소수 이동량은 유지한다.
        view.bind {
            if case .wheel(let delta, _) = $0 { pixels.append(delta) }
            return true
        }
        view.scroll(at: .zero, deltaY: -0.375, precise: true, momentum: .began)
        view.scroll(at: .zero, deltaY: 0, precise: true, momentum: .ended)
        #expect(pixels == [1])

        view.scroll(at: .zero, deltaY: -0.75, precise: true, phase: .began)
        view.scroll(at: .zero, deltaY: 0, precise: true, phase: .ended)
        view.scroll(at: .zero, deltaY: -0.625, precise: true, momentum: .began)
        view.scroll(at: .zero, deltaY: 0, precise: true, momentum: .ended)
        #expect(pixels == [1, 1])

        view.scroll(at: .zero, deltaY: -10, precise: true, phase: .began)
        view.scroll(at: .zero, deltaY: 0, precise: true, phase: .cancelled)
        view.scroll(at: .zero, deltaY: -5, precise: true, momentum: .ended)
        #expect(pixels == [1, 1])
    }

    @Test("연속 정밀 스크롤은 소수 이동량을 합쳐 한글 확정과 특수키 앞에 보낸다")
    func scrollOrder() throws {
        _ = NSApplication.shared
        let view = BrowserInputEventView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: CGPoint(x: 50, y: 75), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        var events: [String] = []
        view.send = {
            switch $0 {
            case .wheel(let delta, _): events.append(String(delta))
            case .click: events.append("click")
            case .text(let text): events.append(text)
            case .key(let key): events.append(key)
            default: Issue.record("예상하지 않은 입력")
            }
            return true
        }
        view.scroll(at: .zero, deltaY: -2, precise: true)
        view.mouseDown(with: click)
        view.scroll(at: .zero, deltaY: -3, precise: true, momentum: .changed)
        view.setMarkedText("한", selectedRange: NSRange(), replacementRange: NSRange())
        for _ in 0..<40 { view.scroll(at: .zero, deltaY: -0.25, precise: true) }
        view.unmarkText()
        view.scroll(at: .zero, deltaY: 700, precise: true)
        view.scroll(at: .zero, deltaY: 200, precise: true)
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(events == ["2", "click", "10", "한", "-700", "-200", "Enter"])
    }

    @Test("같은 문서의 연속 프레임에서 스크롤과 한글 조합을 보존하고 입력 순서대로 한 번만 보낸다")
    func frameUpdates() throws {
        _ = NSApplication.shared
        let view = BrowserInputEventView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: CGPoint(x: 50, y: 75), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        var events: [String] = []
        func frame(_ id: String) {
            view.bind { event in
                switch event {
                case .wheel(let delta, _): events.append(id + String(delta))
                case .click: events.append(id + "click")
                case .text(let text): events.append(id + text)
                case .key(let key): events.append(id + key)
                default: Issue.record("예상하지 않은 입력")
                }
                return true
            }
        }
        frame("a")
        view.scroll(at: .zero, deltaY: -5, precise: true)
        frame("b")
        view.mouseDown(with: click)
        view.setMarkedText("한", selectedRange: NSRange(), replacementRange: NSRange())
        for index in 0..<30 {
            view.scroll(at: .zero, deltaY: -0.2, precise: true)
            frame(String(index))
        }
        frame("c")
        view.unmarkText()
        view.scroll(at: .zero, deltaY: 3, precise: true)
        frame("d")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let expected = ["b5", "bclick", "c6", "c한", "d-3", "dEnter"]
        #expect(events == expected)

        view.setMarkedText("ㄱ", selectedRange: NSRange(), replacementRange: NSRange())
        view.scroll(at: .zero, deltaY: 20, precise: true)
        // 보낼 곳이 없어지면 조합과 남은 스크롤을 버리고 입력을 받지 않는다.
        view.bind(nil)
        #expect(!view.hasMarkedText())
        view.mouseDown(with: click)
        view.scroll(at: .zero, deltaY: 8, precise: true)
        frame("e")
        view.insertText("x", replacementRange: NSRange())
        view.mouseDown(with: click)
        view.setMarkedText("ㄱ", selectedRange: NSRange(), replacementRange: NSRange())
        view.scroll(at: .zero, deltaY: 9, precise: true)
        BrowserInputReceiver.dismantleNSView(view, coordinator: ())
        view.unmarkText()
        #expect(!view.hasMarkedText())
        #expect(events == expected + ["eclick"])
    }

    @Test("대상 교체와 포커스 해제 시 남은 스크롤을 버리고 거절된 묶음은 다시 보내지 않는다")
    func discardScroll() async throws {
        let view = BrowserInputEventView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        var pixels: [Int] = []
        view.send = { _ in Issue.record("이전 화면 입력"); return true }
        view.scroll(at: .zero, deltaY: 10, precise: true)
        // 대상이 바뀌면(보낼 곳이 없어졌다가 새로 묶임) 이전 대상의 남은 스크롤을 버린다.
        view.bind(nil)
        view.bind {
            if case .wheel(let delta, _) = $0 { pixels.append(delta) }
            return false
        }
        view.scroll(at: CGPoint(x: 25, y: 50), deltaY: 20, precise: true)
        view.resetInput()
        for _ in 0..<20 { view.scroll(at: .zero, deltaY: -2, precise: true) }
        // 같은 문서에서 다시 그려져 전송 함수만 바뀌어도 모으던 스크롤은 그대로 한 번 보낸다.
        view.bind {
            if case .wheel(let delta, _) = $0 { pixels.append(delta) }
            return false
        }
        // 다른 앱 시험이 메인 스레드를 오래 점유해도 되도록 시계가 아니라 양보 횟수로 기다린다.
        var waits = 0
        while pixels.isEmpty && waits < 800 {
            try await Task.sleep(for: .milliseconds(10))
            waits += 1
        }
        #expect(pixels == [40])
        view.scroll(at: .zero, deltaY: 1, precise: false)
        #expect(pixels == [40, -40])
    }
}
