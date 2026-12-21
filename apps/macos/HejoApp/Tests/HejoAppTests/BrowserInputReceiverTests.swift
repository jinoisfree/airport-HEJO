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
}
