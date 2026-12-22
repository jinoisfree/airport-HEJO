import AppKit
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
