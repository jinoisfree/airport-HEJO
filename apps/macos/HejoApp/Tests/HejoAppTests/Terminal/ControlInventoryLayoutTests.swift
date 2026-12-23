// HEJO v1 10단계 추가 3(갈래 D). controls.md의 L1(창 크기 조절)·L2(가운데·채팅 너비 손잡이) 동작 시험.
// 시험 이름이 `l1_`·`l2_`로 시작한다(`ControlInventoryTests`의 대응표 검사가 찾는다).
import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite @MainActor struct ControlInventoryLayoutTests {
    private func model(_ h: TerminalHarness, window width: CGFloat) async -> TerminalModel {
        await h.model.perform(.resizeTerminal(contentWidth: width))
        return h.model
    }

    // 대응표: L1·L2가 동작 이름에 이어져 있고 controls.md에 있다.
    @Test func l1_l2_controlMapCoversTheNewControls() throws {
        #expect(try ControlInventoryTests.controlIDs().isSuperset(of: ["L1", "L2"]))
        #expect(TerminalControlMap.actions["L1"] == [.resizeTerminal])
        #expect(TerminalControlMap.actions["L2"] == [.setChatWidth, .resetChatWidth, .adjustChatWidth])
    }

    // L1: 창 정책 — 크기를 바꿀 수 있는 제목 있는 패널이고, 최소 내용 크기는 (1252, 680)이다.
    @Test func l1_windowPolicyIsResizableWithTheMinimumContentSize() {
        let mask = TerminalWindowPolicy.styleMask
        #expect(mask.contains(.resizable) && mask.contains(.titled) && mask.contains(.fullSizeContentView) && mask.contains(.nonactivatingPanel))
        let size = TerminalWindowPolicy.minimumContentSize()
        #expect(size == NSSize(width: TerminalColumnLayout.minimumWindowWidth, height: 680))
        // 이 스타일 마스크로 실제 패널을 만들어도 크기 조절이 켜져 있다(창을 화면에 띄우지 않는다).
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: mask, backing: .buffered, defer: true)
        panel.contentMinSize = size
        #expect(panel.styleMask.contains(.resizable))
        #expect(panel.contentMinSize == size)
        // 뷰도 같은 최소 크기를 쓴다.
        let source = try? SourceFiles.terminalView("TerminalRootView.swift")
        #expect(source?.contains("TerminalWindowPolicy.minimumContentSize()") == true)
    }

    // L1: 창 너비가 바뀌면 채팅 너비는 유지되고 가운데가 늘고 준다(가운데가 최소에 닿으면 채팅이 최소까지 준다).
    @Test func l1_resizingKeepsChatWidthAndMovesTheCenter() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = await model(h, window: 1280)
        #expect(m.columns == TerminalColumnLayout.Columns(chat: 448, center: 452))
        await m.perform(.setChatWidth(480))
        #expect(m.columns == TerminalColumnLayout.Columns(chat: 476, center: 424))
        await m.perform(.resizeTerminal(contentWidth: 1320))
        #expect(m.columns.chat == 476)
        await m.perform(.setChatWidth(480))
        #expect(m.columns == TerminalColumnLayout.Columns(chat: 480, center: 460))
        await m.perform(.resizeTerminal(contentWidth: 1600))
        #expect(m.columns.chat == 480 && m.columns.center == 1600 - 380 - 480)
        await m.perform(.resizeTerminal(contentWidth: 1260))   // 가운데가 424 밑으로 가려 한다
        #expect(m.columns.center == 424 && m.columns.chat == 1260 - 380 - 424)
        await m.perform(.resizeTerminal(contentWidth: TerminalColumnLayout.minimumWindowWidth))
        #expect(m.columns == TerminalColumnLayout.Columns(chat: 448, center: 424))
        // 선호값은 그대로라 다시 넓히면 돌아온다. 요청·저장 변화는 없다.
        await m.perform(.resizeTerminal(contentWidth: 1600))
        #expect(m.columns.chat == 480)
        #expect(m.chatWidthPreference == 480)
    }

    // L1: 잘못된 너비(0·음수·NaN)는 무시한다.
    @Test func l1_ignoresNonsenseWidths() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = await model(h, window: 1500)
        for bad in [0, -10, .nan, .infinity] as [CGFloat] { await m.perform(.resizeTerminal(contentWidth: bad)) }
        #expect(m.contentWidth == 1500)
    }

    // L2: 끌기(= 시작 너비에서 이동량을 뺀 값을 정한다) — 채팅이 넓어진 만큼 가운데가 좁아지고, 저장된다.
    @Test func l2_dragSwapsCenterAndChatAndPersists() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = await model(h, window: 1600)
        let start = m.columns
        #expect(start.chat == 448)
        // 손잡이를 왼쪽으로 100 끈다.
        await m.perform(.setChatWidth(TerminalColumnLayout.dragged(startChat: start.chat, translation: -100, windowWidth: 1600)))
        #expect(m.columns.chat == 548 && m.columns.center == start.center - 100)
        #expect(TerminalLayoutPreferences(defaults: h.settings).chatWidth == 548)
        // 오른쪽으로 되돌리면 448에서 멈춘다.
        await m.perform(.setChatWidth(TerminalColumnLayout.dragged(startChat: 548, translation: 400, windowWidth: 1600)))
        #expect(m.columns.chat == 448)
        // 한도: 가운데가 최소가 될 때까지.
        await m.perform(.setChatWidth(5000))
        #expect(m.columns.center == TerminalColumnLayout.centerMinimum)
        #expect(m.columns.chat == 1600 - 380 - TerminalColumnLayout.centerMinimum)
    }

    // L2: 새 모델이 저장된 채팅 너비로 시작한다(다음에 열 때).
    @Test func l2_savedChatWidthIsRestoredOnTheNextLaunch() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = await model(h, window: 1700)
        await m.perform(.setChatWidth(620))
        let next = TerminalModel(
            dependencies: TerminalDependencies(connect: { fatalError("연결하지 않는다") }, login: { _, _, _ in fatalError("연결하지 않는다") }),
            settingsDefaults: h.settings, settingsCenter: NotificationCenter())
        #expect(next.chatWidthPreference == 620)
        next.resizeTerminal(contentWidth: 1700)
        #expect(next.columns.chat == 620)
    }

    // L2: 두 번 누르면 기본 너비(448)로 돌아가고 저장된 값이 지워진다.
    @Test func l2_doubleClickResetsToTheDefaultWidth() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = await model(h, window: 1700)
        await m.perform(.setChatWidth(700))
        #expect(m.columns.chat == 700)
        await m.perform(.resetChatWidth)
        #expect(m.columns.chat == TerminalColumnLayout.defaultChatWidth && m.chatWidthPreference == nil)
        #expect(h.settings.object(forKey: TerminalLayoutPreferences.chatWidthKey) == nil)
    }

    // L2: 증가·감소는 24pt씩이고 448 밑·최대 위로 가지 않는다(접근성 조절 동작이 부르는 동작).
    @Test func l2_incrementAndDecrementMoveByTwentyFour() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = await model(h, window: 1600)
        await m.perform(.adjustChatWidth(steps: 1))
        #expect(m.columns.chat == 472)
        await m.perform(.adjustChatWidth(steps: 1))
        #expect(m.columns.chat == 496)
        await m.perform(.adjustChatWidth(steps: -1))
        #expect(m.columns.chat == 472)
        await m.perform(.adjustChatWidth(steps: -1))
        await m.perform(.adjustChatWidth(steps: -1))
        #expect(m.columns.chat == 448)   // 최소에서 멈춤
        for _ in 0..<100 { await m.perform(.adjustChatWidth(steps: 1)) }
        #expect(m.columns.center == TerminalColumnLayout.centerMinimum)   // 최대에서 멈춤
        // 창이 좁아 채팅이 줄어 있을 때(선호 > 낼 수 있는 값) 감소는 보이는 값에서 24 줄인다.
        await m.perform(.resizeTerminal(contentWidth: 1300))
        let shown = m.columns.chat
        await m.perform(.adjustChatWidth(steps: -1))
        #expect(m.columns.chat == max(448, shown - 24))
    }

    // L2: 손잡이는 이름 '채팅 너비 조절'의 조절 가능 요소(증가·감소)이고 좌우 크기 조절 커서를 쓴다. 두 번 누르면 기본값.
    // (실제 AX 트리의 역할·값·증가·감소는 ChatWidthHandleAXTests가 실제 창에 띄워 확인하고, 다른 프로세스에서의 동작은 scripts/ui-smoke가 확인한다.)
    @Test func l2_handleIsAnAdjustableElementNamedChatWidth() throws {
        #expect(ChatWidthHandle.accessibilityName == "채팅 너비 조절")
        #expect(ChatWidthHandle.cursor == NSCursor.resizeLeftRight)
        #expect(ResizeCursorView(cursor: ChatWidthHandle.cursor).cursor == NSCursor.resizeLeftRight)
        #expect(TerminalColumnLayout.adjustStep == 24)
        let source = try SourceFiles.terminalView("ChatWidthHandle.swift")
        // SwiftUI 손잡이 모양은 접근성에서 숨기고(값 없는 AXUnknown 방지), AppKit 뷰가 AXSlider(값·증가·감소)를 맡는다.
        #expect(source.contains(".accessibilityHidden(true)") && !source.contains(".accessibilityRepresentation"))
        #expect(source.contains("accessibilityRole() -> NSAccessibility.Role?") && source.contains(".slider"))
        #expect(source.contains("override func accessibilityPerformIncrement()") && source.contains("override func accessibilityPerformDecrement()"))
        // 접근성 없는 커서 영역은 접근성에 나타나지 않는다.
        #expect(!ResizeCursorView(cursor: ChatWidthHandle.cursor).isAccessibilityElement())
        #expect(ChatWidthHandle.accessibilityValue(448) == "448pt" && ChatWidthHandle.accessibilityValue(471.6) == "472pt")
        #expect(source.contains("model.adjustChatWidth(steps: steps)"))
        #expect(source.contains("onTapGesture(count: 2)") && source.contains("model.resetChatWidth()"))
        #expect(source.contains("DragGesture") && source.contains("coordinateSpace: .global"))
        // 손잡이는 연결선 자리 너비(32)다.
        #expect(TerminalColumnLayout.connectorWidth == 32)
    }

    // L1·L2: 실제 화면 전체(`TerminalRootView`)를 최소·기본·넓은 창 크기에 올리면 창 너비가 모델에 전해지고 두 열이 그 너비로 나뉜다.
    @Test func l1_rootViewReportsItsWidthAndSplitsTheColumns() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        let min = TerminalWindowPolicy.minimumContentSize()
        for (width, height) in [(min.width, min.height), (1280, 800), (1700, 900)] as [(CGFloat, CGFloat)] {
            let hosting = NSHostingView(rootView: TerminalRootView(model: m).memoryPhotos())
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            hosting.layoutSubtreeIfNeeded()
            let reported = await waitUntil { m.contentWidth == width }
            #expect(reported, "창 \(width): 모델이 받은 너비 \(m.contentWidth)")
            let columns = m.columns
            #expect(columns.chat == 448 && columns.center == width - TerminalColumnLayout.fixedWidth - 448)
            #expect(columns.center >= TerminalColumnLayout.centerMinimum)
        }
    }

    // v1-1 REQ-HV11-07: `+ New Project`(GATES)와 `+ New Topic`(가운데)은 같은 단추(높이·모서리·글자 크기)이고, 실제 화면 전체에서
    // 두 단추의 위·아래 가장자리 세로 위치 차이가 1pt 이하다(최소·기본·넓은·높은 창).
    @Test func l1_newProjectAndNewTopicButtonsLineUp() async throws {
        #expect(DashedButton.newProjectTitle == "+ New Project" && DashedButton.newTopicTitle == "+ New Topic")
        // 글자·모양 값은 단추 한 곳에만 있고 두 자리 모두 그 단추를 쓴다(모서리를 따로 넘기지 않는다).
        let gates = try SourceFiles.terminalView("GatesView.swift")
        let center = try SourceFiles.terminalView("CenterView.swift")
        #expect(gates.contains("DashedButton(title: DashedButton.newProjectTitle)"))
        #expect(center.contains("DashedButton(title: DashedButton.newTopicTitle)"))
        // 단추는 모서리·높이·글자 크기를 바깥에서 받지 않는다(한 곳의 상수). 둘이 달라질 길이 없다.
        let components = try SourceFiles.terminalView("Components.swift")
        #expect(components.contains("static let radius: CGFloat = 12") && components.contains("static let fontSize: CGFloat = 12"))
        #expect(!components.contains("var radius: CGFloat = 12\n    let action"))

        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let m = h.model
        let min = TerminalWindowPolicy.minimumContentSize()
        for (width, height) in [(min.width, min.height), (1280, 800), (1700, 900), (1400, 1200)] as [(CGFloat, CGFloat)] {
            let sink = DashedFrameSink()
            let hosting = NSHostingView(rootView: TerminalRootView(model: m).memoryPhotos()
                .onPreferenceChange(DashedButtonFrames.self) { frames in sink.frames = frames })
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            hosting.layoutSubtreeIfNeeded()
            let found = await waitUntil {
                hosting.layoutSubtreeIfNeeded()
                return sink.frames[DashedButton.newProjectTitle] != nil && sink.frames[DashedButton.newTopicTitle] != nil
            }
            #expect(found, "창 \(width)×\(height): 두 단추의 위치를 읽지 못했다 \(sink.frames)")
            guard let project = sink.frames[DashedButton.newProjectTitle], let topic = sink.frames[DashedButton.newTopicTitle] else { continue }
            #expect(project.height == DashedButton.height && topic.height == DashedButton.height, "높이 \(project.height) / \(topic.height)")
            #expect(abs(project.minY - topic.minY) <= 1, "창 \(width)×\(height): 위 가장자리 \(project.minY) / \(topic.minY)")
            #expect(abs(project.maxY - topic.maxY) <= 1, "창 \(width)×\(height): 아래 가장자리 \(project.maxY) / \(topic.maxY)")
            // 서로 다른 열에 있다(같은 단추를 두 번 잰 것이 아니다).
            #expect(project.maxX < topic.minX)
        }
    }
}

/// 점선 단추 위치를 받아 두는 상자(`onPreferenceChange`가 쓴다).
private final class DashedFrameSink: @unchecked Sendable {
    var frames: [String: CGRect] = [:]
}
