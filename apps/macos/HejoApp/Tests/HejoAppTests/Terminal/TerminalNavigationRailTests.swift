import AppKit
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
struct TerminalNavigationRailTests {
    private func buttons(in view: NSView) -> [NavigationButton] {
        if let button = view as? NavigationButton { return [button] }
        return view.subviews.flatMap { buttons(in: $0) }
    }

    @Test func hostedButtonsExposeSelectionAndAcceptKeyboardInput() throws {
        typealias Item = TerminalNavigationRail.Item
        let items: [(Item, String, String)] = [
            (.chat, "nav.chat", "채팅"), (.artifacts, "nav.artifacts", "아티팩트"), (.schedule, "nav.schedule", "예약"),
            (.finance, "nav.finance", "가계부"),
            (.skills, "nav.skills", "스킬 장터"), (.settings, "nav.settings", "설정")
        ]
        for dark in [false, true] {
            let palette = TerminalPalette.make(isDark: dark)
            for (selection, _, _) in items {
                var actions: [Item] = []
                let rail = TerminalNavigationRail(selection: selection) { actions.append($0) }
                let host = ViewProbe.host(rail.frame(height: 600), width: 64, dark: dark)
                let controls = buttons(in: host)
                #expect(controls.count == 6)
                for (item, identifier, name) in items {
                    let button = try #require(controls.first { $0.accessibilityIdentifier() == identifier })
                    #expect(button.toolTip == name)
                    #expect(button.accessibilityLabel() == name)
                    #expect(button.isAccessibilitySelected() == (selection == item))
                    #expect(button.image != nil)
                    #expect(button.layer?.backgroundColor == (selection == item ? NSColor(palette.accent).cgColor : nil))
                    #expect(button.contentTintColor == NSColor(selection == item ? TerminalPalette.amberInk : palette.ink))
                    let frame = button.convert(button.bounds, to: host)
                    #expect(frame.size == CGSize(width: 36, height: 36))
                    #expect(frame.minX == 10)
                    #expect(host.bounds.width - frame.maxX == 18)
                    #expect(item == .settings ? frame.maxY == 600 : frame.maxY <= 212)
                    #expect(button.acceptsFirstResponder)
                    let space = try #require(NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                        context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
                    button.keyDown(with: space)
                }
                #expect(actions == [.chat, .artifacts, .schedule, .finance, .skills, .settings])
            }
        }
    }

    @Test func railFitsAlongsideTheRunwayAndResizableChat() {
        typealias Layout = TerminalColumnLayout
        let rail = TerminalNavigationRail(selection: .chat) { _ in }
        let measured = ViewProbe.naturalWidth(of: rail)
        #expect(measured == 64)
        for width in [Layout.minimumWindowWidth, 1280, 1680] {
            for step in [0, 1, 100] {
                let preference = Layout.nudged(chat: 448, steps: step, windowWidth: width)
                let columns = Layout.columns(windowWidth: width, chatPreference: preference)
                #expect(measured + columns.runway + 32 + columns.chat + 24 == width)
                #expect(columns.center >= 424 && columns.chat >= 448)
            }
        }
    }

    @Test func financeRequiresAConnection() async {
        let harness = await TerminalHarness.make(credential: nil, ready: false)
        defer { harness.cleanup() }
        #expect(TerminalFinanceSheet(harness.model) == nil)
    }

    /// 금융 대화는 일반 채팅 경로(내장 금융 공간)를 쓴다. 그 공간에 들어가기 전에는 결산 초안이 일반 프로젝트의 입력창·질문창으로 새지 않는다.
    @Test func financeDraftDoesNotLeakIntoAGeneralProjectBeforeEnteringTheFinanceSpace() async throws {
        let harness = await TerminalHarness.make()
        defer { harness.cleanup() }
        let model = harness.model
        let sheet = try #require(TerminalFinanceSheet(model))
        #expect(sheet.profiles == ["mira", "nova", "atlas"])
        #expect(model.overlay == nil)
        let desk = FinanceDesk(ledger: FinanceModel(client: sheet.client, profiles: sheet.profiles), terminal: model)
        #expect(!desk.chatReady)
        desk.draft("결산 질문")
        desk.newTopic()
        #expect(model.overlay == nil && model.topicStart == nil)
        #expect(model.selectedProjectID == "proj_a" && model.draft.text.isEmpty)
        model.selectProject("proj_b")
        #expect(model.draft.text.isEmpty)
        #expect(model.overlay == nil && model.topicStart == nil)
    }
}
