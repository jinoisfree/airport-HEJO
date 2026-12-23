// 무빙워크를 실제 창(NSWindow + NSHostingView, 터미널 화면 전체)에 띄워 확인한다: 누르면 같은 자리에서 폭 2배이고 다른 칸의 배치는
// 그대로, 다시 누르기·바깥 누르기·Esc로 돌아오며 바깥 누르기는 아래 버튼을 누르지 않음, 확대 전후 같은 사람들, 프로젝트를 바꾸거나
// 창을 닫으면 원래 크기, 손 모양 커서, 보조 기술에서 숨김, 창이 안 보이면 계산이 멈춤, 옛 승객 코드가 남지 않음.
// 누르기·키는 앱의 정상 경로(`NSApp.sendEvent`)로 넣는다. 실제 키체인·`~/.hermes`·트랙패드를 쓰지 않는다(모의 서버).
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor struct MovingBeltWindowTests {
    private static let windowSize = NSSize(width: 1280, height: 800)

    @MainActor private struct Scene {
        let harness: TerminalHarness
        let window: NSWindow
        let hosting: NSView
        let control: BeltControlView

        var model: TerminalModel { harness.model }
        /// 벨트의 창 좌표 틀.
        var beltFrame: NSRect { control.convert(control.bounds, to: nil) }
        var runtime: BeltRuntime? { control.runtime }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            harness.cleanup()
        }
    }

    /// 모의 서버에 연결한 터미널 화면 전체를 실제 창에 띄운다(앱의 창과 같은 호스팅 설정).
    private func show() async throws -> Scene {
        NSApplication.shared.finishLaunching()
        let harness = await TerminalHarness.make()
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: Self.windowSize), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: TerminalRootView(model: harness.model).memoryPhotos())
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        window.contentView = hosting
        // 누르기가 앱의 정상 경로로 단추에 닿도록 키 창으로 만든다.
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        var control: BeltControlView?
        _ = await waitUntil {
            control = Self.find(BeltControlView.self, in: hosting).first
            return control != nil && control!.window != nil && control!.runtime != nil
        }
        let found = try #require(control, "창 안에 벨트가 없다")
        return Scene(harness: harness, window: window, hosting: hosting, control: found)
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var found: [T] = []
        if let match = view as? T { found.append(match) }
        for child in view.subviews { found += find(type, in: child) }
        return found
    }

    /// 벨트를 뺀 모든 AppKit 뷰의 창 좌표 틀(다른 칸의 배치가 그대로인지 보는 데 쓴다).
    private static func layout(of scene: Scene) -> [String] {
        func walk(_ view: NSView, _ path: String) -> [String] {
            // 벨트 자신(과 그것을 싸는 SwiftUI 호스트)은 뺀다.
            if view is BeltControlView || !find(BeltControlView.self, in: view).isEmpty && view.subviews.count == 1 { return [] }
            let frame = view.convert(view.bounds, to: nil)
            var lines = ["\(path) \(type(of: view)) \(frame.integral)"]
            for (index, child) in view.subviews.enumerated() { lines += walk(child, path + "/\(index)") }
            return lines
        }
        return walk(scene.hosting, "")
    }

    /// 확대 상태를 바꾸는 동작 하나를 한 차례(사이에 `await` 없이) 안에서 한다: 바로 전 배치를 찍고, 동작하고, 배치를 마친 뒤 다시 찍는다.
    /// 그 사이에는 모델의 비동기 읽기(목록 다음 쪽, 입력창 설정)가 끼어들 수 없으므로, 벨트 말고 바뀐 틀은 모두 그 동작 탓이다.
    /// 벨트 폭이 그 차례 안에 `expected`가 되었는지도 확인한다.
    private func toggle(_ scene: Scene, _ step: String, expected width: CGFloat, _ action: () -> Void) {
        scene.hosting.layoutSubtreeIfNeeded()
        let before = Self.layout(of: scene)
        action()
        scene.hosting.layoutSubtreeIfNeeded()
        let after = Self.layout(of: scene)
        #expect(abs(scene.beltFrame.width - width) < 0.5, "\(step): 벨트 폭 \(scene.beltFrame.width)")
        #expect(after == before, "\(step): 바뀐 틀 \(Set(after).symmetricDifference(before).sorted())")
    }

    private func click(_ scene: Scene, at point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: scene.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            NSApp.sendEvent(event)
        }
    }

    private func pressEscape(_ scene: Scene) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: scene.window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: BeltControlView.escapeKeyCode)!
        NSApp.sendEvent(event)
    }

    private func clickBelt(_ scene: Scene) {
        let frame = scene.beltFrame
        click(scene, at: NSPoint(x: frame.minX + 10, y: frame.midY))
    }

    private func waitForWidth(_ scene: Scene, _ width: CGFloat) async -> Bool {
        await waitUntil {
            scene.hosting.layoutSubtreeIfNeeded()
            return abs(scene.beltFrame.width - width) < 0.5
        }
    }

    // MARK: 20.AC-01·02

    /// 누르면 같은 자리에서 폭 2배, 다른 칸의 배치 그대로. 다시 누르기·Esc·바깥 누르기로 돌아오고, 바깥 누르기는 아래 버튼을 누르지 않는다.
    @Test func pressZoomsInPlaceAndEveryWayBackRestores() async throws {
        let scene = try await show()
        defer { scene.close() }
        var closeRequests = 0
        scene.model.closeHandler = { closeRequests += 1 }
        #expect(await waitForWidth(scene, TerminalColumnLayout.movingWalkWidth))
        let small = scene.beltFrame
        let big = small.width * 2

        // 누름 → 같은 자리(왼쪽 위 그대로)에서 폭 2배, 높이 그대로, 다른 뷰의 틀은 그대로.
        toggle(scene, "누름으로 확대", expected: big) { clickBelt(scene) }
        let zoomed = scene.beltFrame
        #expect(abs(zoomed.minX - small.minX) < 0.5 && abs(zoomed.maxY - small.maxY) < 0.5 && abs(zoomed.height - small.height) < 0.5)

        // 다시 누름 → 원래 폭.
        toggle(scene, "다시 누름", expected: small.width) { clickBelt(scene) }

        // Esc → 원래 폭.
        toggle(scene, "누름으로 확대", expected: big) { clickBelt(scene) }
        toggle(scene, "Esc", expected: small.width) { pressEscape(scene) }

        // 바깥 누르기(위쪽 막대의 '터미널 닫기' 단추 자리) → 원래 폭, 단추는 눌리지 않는다.
        let closeButton = NSPoint(x: 30, y: scene.hosting.frame.height - 28)
        toggle(scene, "누름으로 확대", expected: big) { clickBelt(scene) }
        toggle(scene, "바깥 누르기", expected: small.width) { click(scene, at: closeButton) }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(closeRequests == 0, "바깥 누르기가 아래 버튼까지 눌렀다")
        #expect(!scene.control.zoomed)

        // 대조: 확대하지 않았을 때는 같은 누르기가 그 단추를 누른다(시험의 누르기가 실제로 단추에 닿는다).
        click(scene, at: closeButton)
        #expect(await waitUntil { closeRequests == 1 })
        #expect(abs(scene.beltFrame.width - small.width) < 0.5)
    }

    // MARK: 20.AC-03

    /// 확대 전후로 사람 수와 사람·차례가 같고(장면을 새로 만들지 않음) 세로 위치가 보이는 길이의 비율대로 옮겨진다.
    @Test func zoomKeepsTheSamePeopleAndScalesPositions() async throws {
        let scene = try await show()
        defer { scene.close() }
        let runtime = try #require(scene.runtime)
        _ = await waitUntil { runtime.simulation != nil }
        let before = try #require(runtime.simulation)
        let wasRunning = runtime.steppedFrames > 0
        clickBelt(scene)
        #expect(await waitForWidth(scene, TerminalColumnLayout.movingWalkWidth * 2))
        _ = await waitUntil { runtime.zoomAmount == 1 }
        let after = try #require(runtime.simulation)
        #expect(after.riders.map(\.id) == before.riders.map(\.id))
        #expect(after.riders.count == before.riders.count)
        #expect(abs(after.length - before.length / 2) < 0.01)
        if !wasRunning && runtime.steppedFrames == 0 {
            // 이 실행 환경에서는 창이 가려진 것으로 보여(계산이 멈춤) 위치를 정확히 비교할 수 있다.
            for (a, b) in zip(before.riders, after.riders) { #expect(abs(b.y - a.y / 2) < 1e-6) }
            #expect(after.steps == before.steps)
        } else {
            #expect(after.steps >= before.steps)
            print("MovingBeltWindowTests: 창이 보여 계산이 돌고 있어 위치는 BeltRuntimeTests의 비율 시험으로 확인한다")
        }
    }

    // MARK: 20.AC-04

    /// 프로젝트를 바꾸면 원래 크기로 돌아가고 그 프로젝트의 구성으로 바뀐다.
    @Test func projectChangeRestoresSize() async throws {
        let scene = try await show()
        defer { scene.close() }
        let runtime = try #require(scene.runtime)
        _ = await waitUntil { runtime.key != nil }
        let firstKey = runtime.key
        clickBelt(scene)
        #expect(await waitForWidth(scene, TerminalColumnLayout.movingWalkWidth * 2))
        scene.model.selectProject("proj_b")
        #expect(await waitForWidth(scene, TerminalColumnLayout.movingWalkWidth))
        #expect(await waitUntil { runtime.key != nil && runtime.key != firstKey })
    }

    /// 창을 닫으면(숨기면) 원래 크기로 돌아가고, 다시 열어도 원래 크기다.
    @Test func closingTheWindowRestoresSize() async throws {
        let scene = try await show()
        defer { scene.close() }
        clickBelt(scene)
        #expect(await waitForWidth(scene, TerminalColumnLayout.movingWalkWidth * 2))
        scene.window.orderOut(nil)
        #expect(await waitForWidth(scene, TerminalColumnLayout.movingWalkWidth))
        scene.window.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await waitForWidth(scene, TerminalColumnLayout.movingWalkWidth))
        #expect(!scene.control.zoomed)
    }

    // MARK: 20.AC-05

    /// 벨트 위에서 손 모양 커서가 설정되고 벗어나면 풀린다.
    @Test func handCursorOverTheBelt() async throws {
        let scene = try await show()
        defer { scene.close() }
        let control = scene.control
        #expect(control.trackingAreas.contains { $0.options.contains(.cursorUpdate) && $0.options.contains(.mouseEnteredAndExited) })
        let point = NSPoint(x: scene.beltFrame.midX, y: scene.beltFrame.midY)
        let enter = NSEvent.enterExitEvent(
            with: .cursorUpdate, location: point, modifierFlags: [], timestamp: 0, windowNumber: scene.window.windowNumber,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        NSCursor.arrow.set()
        control.cursorUpdate(with: enter)
        #expect(NSCursor.current == NSCursor.pointingHand)
        let exit = NSEvent.enterExitEvent(
            with: .mouseExited, location: NSPoint(x: scene.beltFrame.maxX + 40, y: point.y), modifierFlags: [], timestamp: 0,
            windowNumber: scene.window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        control.mouseExited(with: exit)
        #expect(NSCursor.current == NSCursor.arrow)
    }

    // MARK: 18.AC-09

    /// 벨트는 보조 기술에서 숨겨져 있다: 벨트 뷰는 접근성 요소가 아니고, 벨트만 띄운 창의 접근성 트리에 요소가 없다.
    @Test func beltIsHiddenFromAccessibility() async throws {
        let scene = try await show()
        defer { scene.close() }
        #expect(!scene.control.isAccessibilityElement())
        #expect((scene.control.accessibilityChildren() ?? []).isEmpty)

        let harness = await TerminalHarness.make(ready: false)
        defer { harness.cleanup() }
        func children<V: View>(of view: V) async -> Int {
            let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 60, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: view.frame(width: 28, height: 440).environment(\.palette, TerminalPalette.make(isDark: true)))
            window.contentView = hosting
            window.orderFront(nil)
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(100))
            let count = Self.accessibilityDescendants(of: hosting)
            window.orderOut(nil)
            window.contentView = nil
            return count
        }
        let belt = await children(of: MovingBeltView(model: harness.model))
        let control = await children(of: Text("대조 글"))
        #expect(belt == 0)
        if control == 0 { print("MovingBeltWindowTests: 이 실행 환경에서는 접근성 트리가 만들어지지 않아 대조가 비어 있다") }
    }

    private static func accessibilityDescendants(of element: NSAccessibilityProtocol) -> Int {
        let children = (element.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }
        return children.reduce(children.count) { $0 + accessibilityDescendants(of: $1) }
    }

    // MARK: 18.AC-06·07 (화면 몫)

    /// 창이 안 보이면 계산 걸음이 늘지 않는다. 창이 실제로 보이는 실행 환경이면 보일 때는 늘어난다.
    @Test func noStepsWhileTheWindowIsHidden() async throws {
        let scene = try await show()
        defer { scene.close() }
        let runtime = try #require(scene.runtime)
        _ = await waitUntil { runtime.simulation != nil }
        let visible = scene.window.occlusionState.contains(.visible)
        if visible {
            let before = runtime.steppedFrames
            #expect(await waitUntil(timeout: .seconds(5)) { runtime.steppedFrames > before + 3 })
        } else {
            print("MovingBeltWindowTests: 이 실행 환경에서는 창이 가려진 것으로 보고된다(occlusionState=\(scene.window.occlusionState.rawValue)). 보일 때의 진행은 BeltRuntimeTests가 확인한다")
        }
        scene.window.orderOut(nil)
        try? await Task.sleep(for: .milliseconds(50))
        let frames = runtime.steppedFrames
        let steps = runtime.simulation?.steps
        for _ in 0..<5 {
            scene.hosting.needsDisplay = true
            scene.hosting.layoutSubtreeIfNeeded()
            scene.hosting.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(60))
        }
        #expect(runtime.steppedFrames == frames)
        #expect(runtime.simulation?.steps == steps)
    }

    /// 동작 줄이기에서는 계산이 돌지 않고 멈춘 한 장면만 그린다.
    @Test func reducedMotionNeverSteps() async throws {
        let harness = await TerminalHarness.make(ready: false)
        defer { harness.cleanup() }
        let runtime = BeltRuntime()
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 60, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = MovingBeltView(model: harness.model, runtime: runtime)
            .frame(width: 28, height: 440)
            .environment(\.palette, TerminalPalette.make(isDark: true))
            .environment(\.hejoReduceMotion, true)
        let hosting = NSHostingView(rootView: root)
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        for _ in 0..<5 {
            hosting.needsDisplay = true
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(40))
        }
        #expect(runtime.simulation == nil)
        #expect(runtime.steppedFrames == 0)
    }

    // MARK: 18.AC-08

    /// 앱 제품 소스에 옛 승객 코드(동그라미 승객 함수와 옛 벨트 화면)가 없고, 벨트 화면을 쓰는 곳은 한 곳뿐이다.
    @Test func oldPassengerCodeIsGoneAndTheBeltIsUsedOnce() throws {
        var sources = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { sources.deleteLastPathComponent() }   // 이 파일 → Views → Belt → HejoAppTests → Tests → HejoApp
        sources.appendPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 50)
        var uses: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for banned in ["MovingWalkView", "passengers(time:", "func passengers"] {
                #expect(!text.contains(banned), "\(file.lastPathComponent)에 옛 승객 코드 '\(banned)'가 남아 있다")
            }
            #expect(!(text.contains("TerminalPalette.avatar(profile)") && text.contains("progress < 0.06")), "\(file.lastPathComponent)에 동그라미 승객 코드가 남아 있다")
            if file.lastPathComponent != "MovingBeltView.swift" {
                let count = text.components(separatedBy: "MovingBeltView(").count - 1
                if count > 0 { uses.append("\(file.lastPathComponent)×\(count)") }
            }
        }
        #expect(uses == ["TerminalRootView.swift×1"])
    }
}
