import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite(.serialized, .oneWindow)
struct ControlRoomPointerTests {
    init() { keepTestLoopRunning() }

    @Test("관제실 그림 위를 실제로 누르면 관제실 프로젝트가 열린다",
          arguments: [CGPoint(x: 200, y: 60), CGPoint(x: 290, y: 10), CGPoint(x: 40, y: 122)])
    func pressRoom(point: CGPoint) async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        try #require(await waitUntil { h.model.headProject != nil && h.model.selectedProjectID == "proj_a" })
        let window = RowInteraction.show(ControlRoomBox(model: h.model).frame(width: 300)
            .environment(\.palette, TerminalPalette.make(isDark: true)), size: CGSize(width: 300, height: ControlRoomBox.height))
        defer { RowInteraction.close(window) }
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        let content = try #require(window.contentView)
        try #require(await waitUntil {
            RowInteraction.find(window, identifier: ControlRoomBox.accessibilityIdentifier).first?.frame
                .contains(window.convertPoint(toScreen: point)) == true
        })
        try await Task.sleep(for: .milliseconds(700))
        let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        await RowInteraction.click(window, screenPoint: window.convertPoint(toScreen: point))
        #expect(!(hit is WindowVisibilityReader.VisibilityView), "누름을 받은 뷰 \(String(describing: hit))")
        #expect(await waitUntil(timeout: .seconds(5)) { h.model.selectedProjectID == ControlRoomScene.projectID })
    }

    @Test("간단 창의 관제실 그림을 누르면 한 번만 접힌다")
    func pressLightRoom() async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        var closed = 0
        h.model.closeHandler = { closed += 1 }
        let window = RowInteraction.show(ControlRoomBox(model: h.model, collapsible: true)
            .environment(\.palette, TerminalPalette.make(isDark: true)), size: CGSize(width: 150, height: ControlRoomBox.height))
        defer { RowInteraction.close(window) }
        let point = window.convertPoint(toScreen: CGPoint(x: 70, y: 60))
        try #require(await waitUntil {
            RowInteraction.find(window, identifier: ControlRoomBox.accessibilityIdentifier).first?.frame.contains(point) == true
        })
        await RowInteraction.click(window, screenPoint: point)
        #expect(await waitUntil { closed == 1 })
    }

    @Test("음성 티켓의 그림을 누르면 해당 직원의 작업을 연다")
    func pressTicket() async throws {
        var opened: [String] = []
        let card = VoiceTicketCard(holders: [TicketSample.holder(0, .working)], showsTools: true,
                                   displayName: TicketSample.name, open: { opened.append($0.id) })
        let window = RowInteraction.show(TicketProbe.dressed(card, reduceMotion: false),
                                         size: CGSize(width: 470, height: VoiceTicketCard.height))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil { !RowInteraction.find(window, identifier: DelegationLinksView.accessibilityID).isEmpty })
        await RowInteraction.click(window, screenPoint: window.convertPoint(toScreen: CGPoint(x: 160, y: 22)))
        #expect(await waitUntil(timeout: .seconds(3)) { opened == ["hdg_0"] })
    }

    @Test("게이트의 두 번째 프로젝트를 누르면 선택이 바뀐다")
    func pressGate() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let window = RowInteraction.show(GatesView(model: h.model).memoryPhotos()
            .environment(\.palette, TerminalPalette.make(isDark: true)), size: CGSize(width: 216, height: 600))
        defer { RowInteraction.close(window) }
        func second() -> AXNode? {
            RowInteraction.nodes(window).first { $0.label?.hasPrefix("가계부 자동화,") == true }
        }
        try #require(await waitUntil { second() != nil })
        await RowInteraction.click(window, try #require(second()))
        #expect(await waitUntil(timeout: .seconds(3)) { h.model.selectedProjectID == "proj_b" })
    }

    @Test("작업 줄의 단계 단추를 누르면 접히고 다시 펼쳐진다")
    func pressSteps() async throws {
        let (defaults, _, cleanup) = TestDefaults.make("steps")
        defer { cleanup() }
        defaults.set(ToolDisplayMode.detailed.rawValue, forKey: ChatPreferences.Keys.toolDisplay)
        let activity = Activity(id: "a", kind: .tool, name: "search", label: "search", context: nil,
                                state: .running, startedAt: Fixture.ts, endedAt: nil)
        let message = Message(id: "m", topicID: "t", seq: 1, authorKind: .agent, authorProfile: "atlas",
                              text: "", state: .streaming, createdAt: Fixture.ts, activities: [activity])
        let line = WorkLine(message: message, name: "Atlas", stopRequested: false,
                            preferences: ChatPreferences(defaults: defaults))
        let window = RowInteraction.show(line, size: CGSize(width: 360, height: 110))
        defer { RowInteraction.close(window) }
        func button(_ label: String) -> AXNode? { RowInteraction.nodes(window).first { $0.label == label || $0.title == label } }
        try await Task.sleep(for: .milliseconds(300))
        for label in ["단계 접기", "단계 펼치기"] {
            try #require(await waitUntil(timeout: .seconds(3)) { button(label) != nil }, "\(label) \(RowInteraction.nodes(window).compactMap(\.text))")
            await RowInteraction.click(window, try #require(button(label)))
        }
        #expect(await waitUntil { button("단계 접기") != nil })
    }
}
