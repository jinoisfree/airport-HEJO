// '맨 아래로 가기' 버튼의 모양과 누르기(작업 scroll-to-bottom의 AC-01·05·09).
// 색은 같은 그림 안의 견본 칸과 견준다. 색 공간이 바뀌어도 버튼과 견본이 함께 바뀌므로 비교가 흔들리지 않는다.
import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Observable
private final class LatestButtonBox {
    var newReplies = 0
    var visible = true
    var enabled = true
    @ObservationIgnored var presses = 0
}

/// 상자의 값을 `body` 안에서 읽어, 값이 바뀌면 버튼을 다시 그리게 한다.
private struct LatestButtonStage: View {
    let box: LatestButtonBox
    let reduceMotion: Bool

    var body: some View {
        let palette = TerminalPalette.make(isDark: true)
        ZStack {
            palette.cardBackground
            LatestMessageButton(newReplies: box.newReplies, visible: box.visible, enabled: box.enabled) { box.presses += 1 }
        }
        .frame(width: 240, height: 120)
        .environment(\.palette, palette)
        .environment(\.hejoReduceMotion, reduceMotion)
    }
}

/// 버튼과 견본 칸을 함께 그린 그림에서 읽은 색(0~255).
@MainActor
private struct LatestButtonPixels {
    typealias RGB = [Double]
    let fill: RGB
    let swatch: RGB
    let behind: RGB

    /// 창에 띄우지 않고 그린다. 창에 띄우면 실제 마우스가 위에 있을 때 버튼이 밝아져 색이 달라진다.
    static func capture(newReplies: Int, dark: Bool, expected: Color, behind: Color) throws -> LatestButtonPixels {
        let view = ZStack(alignment: .topLeading) {
            behind
            LatestMessageButton(newReplies: newReplies, visible: true, enabled: true) {}
                .padding(.leading, 20).padding(.top, 20)
            expected.frame(width: 10, height: 10).padding(.leading, 180).padding(.top, 5)
        }
        .frame(width: 200, height: 100)
        .environment(\.palette, TerminalPalette.make(isDark: dark))
        .environment(\.hejoReduceMotion, true)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        hosting.wantsLayer = true
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / 200
        func color(_ x: CGFloat, _ y: CGFloat) throws -> RGB {
            let pixel = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
            let found = try #require(pixel)
            return [found.redComponent, found.greenComponent, found.blueComponent].map { Double($0) * 255 }
        }
        // 버튼은 (20, 20)에서 시작하고 글자는 12 안쪽부터라, 7 안쪽은 바탕만 있는 곳이다.
        return LatestButtonPixels(fill: try color(27, 35), swatch: try color(185, 10), behind: try color(195, 95))
    }

    /// 채널마다의 차이 중 가장 큰 것.
    static func gap(_ a: RGB, _ b: RGB) -> Double { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }
}

@MainActor
@Suite("맨 아래로 가기 버튼", .serialized, .oneWindow)
struct LatestMessageButtonTests {
    private static let identifier = "chat.latest"

    private static func fittingSize(newReplies: Int, visible: Bool = true) -> CGSize {
        NSHostingView(rootView: LatestMessageButton(newReplies: newReplies, visible: visible, enabled: true) {}
            .environment(\.hejoReduceMotion, true)).fittingSize
    }

    private static func expectedFill(dark: Bool, newReplies: Int) -> Color {
        if newReplies > 0 { return Color(hex: 0x75BAFF) }
        return dark ? Color(hex: 0x4A4E59) : .white
    }

    private static func node(_ window: NSWindow) -> AXNode? { RowInteraction.find(window, identifier: identifier).first }

    /// 요소가 사라진 뒤에도 같은 자리를 누를 수 있게 좌표로 누른다. 누름과 뗌 사이를 끊지 않는 이유는 `SkillClick`과 같다.
    private static func press(_ window: NSWindow, at screenPoint: CGPoint) async throws {
        let point = window.convertPoint(fromScreen: screenPoint)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    // MARK: 모양(AC-01·05)

    @Test("높이는 30이고, 숨기면 자리를 차지하지 않는다")
    func height() {
        for count in [0, 3, 120] {
            #expect(abs(Self.fittingSize(newReplies: count).height - 30) <= 0.5, "새 답 \(count)개")
        }
        #expect(Self.fittingSize(newReplies: 0, visible: false).height == 0)
    }

    @Test("글자가 잘리지 않고 다 들어간다")
    func titleFits() {
        let extras = [(0, "맨 아래"), (3, "새 답 3개"), (120, "새 답 99+개")].map { count, title in
            let text = NSHostingView(rootView: Text(title).font(.system(size: 12.5, weight: .semibold)).fixedSize()).fittingSize.width
            return Self.fittingSize(newReplies: count).width - text
        }
        // 글자를 뺀 폭(여백 21, 간격 4, 꺾쇠)은 글자와 상관없이 같다.
        for extra in extras {
            #expect(extra > 25 && extra < 45, "글자를 뺀 폭 \(extra)")
            #expect(abs(extra - extras[0]) <= 1, "글자를 뺀 폭 \(extras)")
        }
    }

    @Test("바탕색이 채팅 바탕과 다르고, 새 답이 있으면 파랗다", arguments: [true, false], [0, 3])
    func fillColor(dark: Bool, newReplies: Int) throws {
        let pixels = try LatestButtonPixels.capture(
            newReplies: newReplies, dark: dark, expected: Self.expectedFill(dark: dark, newReplies: newReplies),
            behind: TerminalPalette.make(isDark: dark).cardBackground)
        #expect(LatestButtonPixels.gap(pixels.fill, pixels.swatch) <= 3, "버튼 \(pixels.fill), 견본 \(pixels.swatch)")
        // 라이트의 흰 버튼과 채팅 바탕은 채널 차이가 8뿐이라 한도를 그보다 낮게 둔다.
        #expect(LatestButtonPixels.gap(pixels.fill, pixels.behind) >= 5, "버튼 \(pixels.fill), 채팅 바탕 \(pixels.behind)")
    }

    @Test("쉬는 동안에도 뒤에 있는 것이 비쳐 보이지 않는다", arguments: [true, false], [0, 3])
    func fillIsOpaque(dark: Bool, newReplies: Int) throws {
        let pixels = try LatestButtonPixels.capture(
            newReplies: newReplies, dark: dark, expected: Self.expectedFill(dark: dark, newReplies: newReplies),
            behind: Color(hex: 0xFF0000))
        #expect(LatestButtonPixels.gap(pixels.fill, pixels.swatch) <= 3, "버튼 \(pixels.fill), 견본 \(pixels.swatch)")
    }

    // MARK: 손쉬운 사용(AC-09)

    @Test("손쉬운 사용에 식별자·이름·도움말이 있고, 새 답 수가 이름에 들어간다")
    func accessibility() async throws {
        let box = LatestButtonBox()
        let window = RowInteraction.show(LatestButtonStage(box: box, reduceMotion: true), size: CGSize(width: 240, height: 120))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil { Self.node(window) != nil })
        #expect(RowInteraction.find(window, identifier: Self.identifier).count == 1)
        let node = try #require(Self.node(window))
        #expect(node.role == "AXButton")
        #expect(node.label == "맨 아래로 가기")
        #expect(node.help == "맨 아래로 가기")
        #expect(abs(node.frame.height - 30) <= 0.5, "틀 \(node.frame)")

        box.newReplies = 3
        #expect(await waitUntil { Self.node(window)?.label == "새 답 3개, 맨 아래로 가기" })
        box.newReplies = 120
        #expect(await waitUntil { Self.node(window)?.label == "새 답 99+개, 맨 아래로 가기" })
    }

    // MARK: 누르기

    @Test("보일 때만 눌리고, 막히거나 숨으면 같은 자리를 눌러도 반응하지 않는다", arguments: [true, false])
    func pressing(reduceMotion: Bool) async throws {
        let box = LatestButtonBox()
        let window = RowInteraction.show(
            LatestButtonStage(box: box, reduceMotion: reduceMotion), size: CGSize(width: 240, height: 120))
        defer { RowInteraction.close(window) }
        window.makeKeyAndOrderFront(nil)
        try #require(await waitUntil { Self.node(window) != nil })
        let frame = try #require(Self.node(window)).frame
        let point = CGPoint(x: frame.midX, y: frame.midY)

        try await Self.press(window, at: point)
        #expect(await waitUntil(timeout: .seconds(5)) { box.presses == 1 }, "보일 때 누름 \(box.presses)번")

        box.enabled = false
        try #require(await waitUntil { Self.node(window).map { SkillLibraryStage.isEnabled($0) } == false })
        try await Self.press(window, at: point)
        #expect(box.presses == 1, "막혔을 때는 눌리지 않는다")

        box.enabled = true
        box.visible = false
        try #require(await waitUntil { Self.node(window) == nil }, "숨으면 손쉬운 사용에도 없다")
        try await Self.press(window, at: point)
        #expect(box.presses == 1, "숨었을 때는 눌리지 않는다")

        // 같은 자리가 다시 눌려야 위의 두 번이 헛누름이 아니었음을 알 수 있다.
        box.visible = true
        try #require(await waitUntil { Self.node(window) != nil })
        try await Task.sleep(for: .milliseconds(300))
        try await Self.press(window, at: point)
        #expect(await waitUntil(timeout: .seconds(5)) { box.presses == 2 }, "다시 보일 때 누름 \(box.presses)번")
    }
}
