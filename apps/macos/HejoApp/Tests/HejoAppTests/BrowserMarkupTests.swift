import AppKit
import ImageIO
import SwiftUI
import Testing
@testable import HejoApp

/// 한 색으로 채운 그림. 선이 있는 자리만 색이 달라진다.
private func plain(_ width: Int, _ height: Int, gray: CGFloat = 0.5) throws -> CGImage {
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // 왼쪽 위 모서리만 파랗게 칠해 위아래가 뒤집히지 않았는지 본다.
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: height - height / 10, width: width / 10, height: height / 10))
    return try #require(context.makeImage())
}

private struct Pixels {
    let rep: NSBitmapImageRep
    init(_ data: Data) throws { rep = try #require(NSBitmapImageRep(data: data)) }

    /// 0~255 색. y=0은 위쪽 줄이다.
    func color(_ x: Int, _ y: Int) -> [Int] {
        var value = [Int](repeating: 0, count: 4)
        rep.getPixel(&value, atX: x, y: y)
        return Array(value.prefix(3))
    }
    func isRed(_ x: Int, _ y: Int) -> Bool {
        let c = color(x, y)
        return c[0] > 180 && c[1] < 90 && c[2] < 90
    }
}

@Suite("화면 표시 합성")
struct BrowserMarkupRendererTests {
    @Test("원본 픽셀 크기로 선이 있는 자리만 바뀐다")
    func strokeLandsOnItsPixels() throws {
        let image = try plain(1000, 600)
        let data = try #require(BrowserMarkupRenderer.png(image, strokes: [[CGPoint(x: 0.2, y: 0.25), CGPoint(x: 0.8, y: 0.25)]]))
        let before = try Pixels(#require(BrowserMarkupRenderer.png(image, strokes: [])))
        let after = try Pixels(data)
        #expect(after.rep.pixelsWide == 1000 && after.rep.pixelsHigh == 600)
        for x in [205, 500, 795] { #expect(after.isRed(x, 150)) }
        // 빨간 선 바로 바깥은 흰 테두리다.
        #expect(after.color(500, 153).allSatisfy { $0 > 200 })
        for (x, y) in [(500, 160), (500, 140), (190, 150), (810, 150), (500, 450), (20, 20)] {
            #expect(after.color(x, y) == before.color(x, y))
        }
        #expect(after.color(20, 20)[2] > 200 && after.color(20, 20)[0] < 60, "왼쪽 위 모서리가 그대로 위에 있다")
    }

    @Test("점 하나도 보인다")
    func singlePointIsVisible() throws {
        let data = try #require(BrowserMarkupRenderer.png(plain(1000, 600), strokes: [[CGPoint(x: 0.5, y: 0.5)]]))
        #expect(try Pixels(data).isRed(500, 300))
    }

    @Test("표시가 없으면 원본 색 그대로다", arguments: [CGFloat(0), 0.5, 1])
    func emptyMarkupKeepsTheImage(gray: CGFloat) throws {
        let data = try #require(BrowserMarkupRenderer.png(plain(200, 100, gray: gray), strokes: []))
        let pixels = try Pixels(data)
        #expect(pixels.rep.pixelsWide == 200 && pixels.rep.pixelsHigh == 100)
        #expect(pixels.color(150, 80).allSatisfy { abs($0 - Int(gray * 255)) <= 1 })
    }
}

@Suite("화면 표시 상태") @MainActor
struct BrowserMarkupTests {
    private func markup() throws -> BrowserMarkup { BrowserMarkup(image: try plain(1000, 600)) }
    private let area = CGRect(x: 0, y: 0, width: 500, height: 300)

    @Test("창 비율이 달라도 그림의 같은 자리를 가리킨다")
    func windowShapeDoesNotMoveTheStroke() throws {
        for container in [CGSize(width: 500, height: 900), CGSize(width: 1600, height: 300), CGSize(width: 850, height: 480)] {
            let markup = try markup()
            let rect = SecureScreenLayout.fitted(CGSize(width: 1000, height: 600), in: container)
            let spot = CGPoint(x: rect.minX + rect.width * 0.75, y: rect.minY + rect.height * 0.2)
            markup.drag(from: spot, to: spot, in: rect)
            let data = try #require(BrowserMarkupRenderer.png(markup.image, strokes: markup.strokes))
            #expect(try Pixels(data).isRed(750, 120))
        }
    }

    @Test("끌기 한 번이 선 하나이고 그림 밖은 가장자리에서 잘린다")
    func dragOutsideStopsAtTheEdge() throws {
        let markup = try markup()
        let start = CGPoint(x: 250, y: 150)
        markup.drag(from: start, to: start, in: area)
        markup.drag(from: start, to: CGPoint(x: 9000, y: 150), in: area)
        markup.drag(from: start, to: CGPoint(x: -50, y: -50), in: area)
        markup.endDrag()
        #expect(markup.strokes.count == 1)
        let stroke = try #require(markup.strokes.first)
        #expect(stroke.count == 3)
        #expect(stroke[0] == CGPoint(x: 0.5, y: 0.5))
        #expect(stroke[1].x > 0.999 && stroke[1].x <= 1 && stroke[1].y == 0.5)
        #expect(stroke[2] == .zero)
        // 같은 자리에서 다시 눌러도 새 선이다.
        markup.drag(from: start, to: start, in: area)
        #expect(markup.strokes.count == 2)
    }

    @Test("되돌리기는 마지막 선만, 모두 지우기는 전부 지운다")
    func undoAndClear() throws {
        let markup = try markup()
        for x in [50.0, 100, 150] {
            markup.drag(from: CGPoint(x: x, y: 30), to: CGPoint(x: x, y: 60), in: area)
            markup.endDrag()
        }
        let first = Array(markup.strokes.prefix(2))
        markup.undo()
        #expect(markup.strokes == first)
        markup.clear()
        #expect(markup.strokes.isEmpty)
        markup.undo()
        #expect(markup.strokes.isEmpty)
    }

    @Test("끄는 도중 되돌리면 남은 끌기가 앞선 선에 이어지지 않는다")
    func undoDuringDrag() throws {
        let markup = try markup()
        let first = CGPoint(x: 50, y: 30), second = CGPoint(x: 100, y: 30)
        markup.drag(from: first, to: first, in: area)
        markup.endDrag()
        markup.drag(from: second, to: second, in: area)
        markup.undo()
        markup.drag(from: second, to: CGPoint(x: 200, y: 200), in: area)
        #expect(markup.strokes == [[CGPoint(x: 0.1, y: 0.1)]])
    }

    @Test("붙이지 못하면 이유와 그린 선이 남고 다시 붙일 수 있다")
    func failureKeepsTheDrawing() async throws {
        let markup = try markup()
        markup.drag(from: CGPoint(x: 250, y: 150), to: CGPoint(x: 250, y: 150), in: area)
        let strokes = markup.strokes
        await markup.attach { _ in "첨부는 더 넣을 수 없습니다." }
        #expect(markup.failure == "첨부는 더 넣을 수 없습니다.")
        #expect(!markup.attaching)
        #expect(markup.strokes == strokes)

        var delivered: Data?
        await markup.attach { delivered = $0; return nil }
        #expect(markup.failure == nil)
        #expect(try Pixels(#require(delivered)).isRed(500, 300))
    }

    @Test("그림을 만들지 못하면 넘기지 않고 이유를 남긴다")
    func renderFailureIsShown() async throws {
        let markup = try markup()
        var calls = 0
        await markup.attach(render: { _, _ in nil }) { _ in calls += 1; return nil }
        #expect(calls == 0)
        #expect(markup.failure == BrowserMarkup.renderFailure)
        #expect(!markup.attaching)
    }

    @Test("붙이는 동안과 붙인 뒤에는 다시 붙이거나 고칠 수 없다")
    func attachRunsOnce() async throws {
        let markup = try markup()
        markup.drag(from: CGPoint(x: 250, y: 150), to: CGPoint(x: 250, y: 150), in: area)
        markup.endDrag()
        let strokes = markup.strokes
        var calls = 0
        await markup.attach { _ in
            calls += 1
            await markup.attach { _ in calls += 1; return nil }
            markup.undo()
            markup.clear()
            markup.drag(from: .zero, to: .zero, in: self.area)
            return nil
        }
        await markup.attach { _ in calls += 1; return nil }
        #expect(calls == 1)
        #expect(markup.strokes == strokes)
    }

    @Test("만드는 사이 창이 닫히면 넘기지 않는다")
    func closedWindowDropsTheImage() async throws {
        let markup = try markup()
        markup.visible = false
        var calls = 0
        await markup.attach { _ in calls += 1; return nil }
        #expect(calls == 0)
    }
}

@Suite("화면 표시 창", .serialized, .oneWindow) @MainActor
struct BrowserMarkupWindowTests {
    private final class Outcome {
        var images: [Data] = []
        var cancels = 0
        var reason: String?
    }

    private func open(_ outcome: Outcome, gray: CGFloat, size: CGSize, dark: Bool) throws -> ArtifactPickRig {
        ArtifactPickRig(
            BrowserMarkupView(image: try plain(1280, 800, gray: gray), onCancel: { outcome.cancels += 1 },
                              onAttach: { outcome.images.append($0); return outcome.reason }),
            size: size, dark: dark)
    }

    /// 그림 기준 0~1 좌표를 따라 마우스로 끈다.
    private func drag(_ rig: ArtifactPickRig, _ points: [CGPoint]) async throws {
        #expect(await rig.until { rig.node("chat.browserMarkup.canvas") != nil })
        let frame = rig.window.convertFromScreen(try #require(rig.ax("chat.browserMarkup.canvas")).frame)
        #expect(abs(frame.width / frame.height - 1.6) < 0.02, "그림 비율을 지킨다")
        for (index, point) in (points + [points[points.count - 1]]).enumerated() {
            let type: NSEvent.EventType = index == 0 ? .leftMouseDown : index == points.count ? .leftMouseUp : .leftMouseDragged
            NSApp.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: frame.minX + frame.width * point.x, y: frame.maxY - frame.height * point.y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: rig.window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)))
            rig.spin()
        }
    }

    private let circle = (0...24).map { step -> CGPoint in
        let angle = Double(step) / 24 * 2 * .pi
        return CGPoint(x: 0.5 + 0.2 * cos(angle), y: 0.5 + 0.25 * sin(angle))
    }

    @Test("마우스로 그린 자리가 붙인 그림의 같은 자리에 있고 실패하면 이유가 보인다", arguments: [true, false])
    func drawAndAttach(dark: Bool) async throws {
        let outcome = Outcome()
        outcome.reason = "첨부는 더 넣을 수 없습니다."
        // 가로로 긴 창과 세로로 긴 창에서 모두 같은 자리여야 한다.
        let rig = try open(outcome, gray: dark ? 0.08 : 1,
                           size: dark ? CGSize(width: 850, height: 480) : CGSize(width: 560, height: 700), dark: dark)
        defer { rig.close() }
        try await drag(rig, circle)
        try rig.render("browser-markup-\(dark ? "dark" : "light")")
        await rig.press("chat.browserMarkup.attach")
        #expect(await rig.until { rig.node("chat.browserMarkup.notice")?.label == outcome.reason })
        try rig.render("browser-markup-\(dark ? "dark" : "light")-failed")
        let pixels = try Pixels(#require(outcome.images.first))
        #expect(pixels.rep.pixelsWide == 1280 && pixels.rep.pixelsHigh == 800)
        for (x, y) in [(896, 400), (384, 400), (640, 600), (640, 200)] {
            #expect((-3...3).contains { pixels.isRed(x + $0, y) || pixels.isRed(x, y + $0) }, "(\(x), \(y))에 선이 있다")
        }
        #expect(!pixels.isRed(640, 400))

        // 그린 선이 남아 있어 다시 붙이면 같은 그림이다.
        outcome.reason = nil
        await rig.press("chat.browserMarkup.attach")
        #expect(await rig.until { outcome.images.count == 2 })
        #expect(outcome.images.first == outcome.images.last)
    }

    @Test("⌘Z는 마지막 선을 되돌리고 Esc는 취소한다")
    func keyboardShortcuts() async throws {
        let outcome = Outcome()
        outcome.reason = "연결이 끊겼습니다."
        let rig = try open(outcome, gray: 0.5, size: CGSize(width: 850, height: 590), dark: true)
        defer { rig.close() }
        try await drag(rig, circle)
        rig.key("z", code: 6, .command)
        await rig.press("chat.browserMarkup.attach")
        #expect(await rig.until { rig.node("chat.browserMarkup.notice")?.label == outcome.reason })
        let pixels = try Pixels(#require(outcome.images.first))
        #expect(!(-3...3).contains { pixels.isRed(896 + $0, 400) })
        #expect(outcome.cancels == 0)
        rig.escape()
        #expect(await rig.until { outcome.cancels == 1 })
    }
}
