// 설정 > 업무 관리 > 관제 기록부 탭(REQ-CDM-02, 시험 T-04): 자리, 안내 상태, 최소 창에서의 세 단.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite(.serialized, .oneWindow) struct HeadMemoryTabTests {
    @Test func tabSitsUnderControlRoom() throws {
        let work = try #require(SettingsSearch.groups.first { $0.title == "업무 관리" }).tabs
        let room = try #require(work.firstIndex(of: .controlRoom))
        #expect(work[room + 1] == .headMemory)
        #expect(SettingsTab.allCases.last == .headMemory, "기존 탭 순서를 바꾸지 않는다")
        #expect(SettingsTab.headMemory.rawValue == "headMemory", "식별자 settings.section.headMemory")
        #expect(SettingsAnchor.headMemory.tab == .headMemory && SettingsAnchor.headMemoryProfile.tab == .controlRoom)
        #expect(SettingsAnchor.allCases.filter { $0.tab == .headMemory } == [.headMemory])
    }

    @Test func guideFollowsConnectionThenHead() {
        typealias Panel = HeadMemoryPanel
        for page in [Panel.Page.hejo, .claude, .learning] {
            for unassigned in [false, true] {
                #expect(Panel.guide(connected: false, unassigned: unassigned, page: page) == .disconnected)
            }
            #expect(Panel.guide(connected: true, unassigned: false, page: page) == nil)
        }
        #expect(Panel.guide(connected: true, unassigned: true, page: .hejo) == .unassigned)
        #expect(Panel.guide(connected: true, unassigned: true, page: .claude) == nil)
        #expect(Panel.guide(connected: true, unassigned: true, page: .learning) == nil)
    }

    /// 창 최소 폭에서 설정 페이지와 기록부에 남는 폭을 화면이 쓰는 상수로 계산한다.
    @Test func threeColumnsFitTheMinimumWindow() {
        let window = TerminalWindowPolicy.minimumContentSize().width
        let page = window - TerminalColumnLayout.leftInset - TerminalColumnLayout.rightInset - SettingsRootView.sidebarWidth - 1
        let inner = page - 2 * HeadMemoryPanel.sideInset
        let widths = HeadMemoryPanel.columnWidths(total: inner)
        #expect(window == 1252 && page == 947 && inner == 915)
        #expect(widths.filter == 190 && abs(widths.detail - 347.7) < 0.01 && abs(widths.list - 375.3) < 0.01)
        #expect(abs(widths.filter + widths.list + widths.detail + 2 - inner) < 0.01)
        // 폭이 줄면 가운데 목록이 줄어든다.
        let wide = HeadMemoryPanel.columnWidths(total: 1400)
        #expect(wide.detail == 400 && wide.list > widths.list)
    }

    private func node(_ window: NSWindow, _ identifier: String) -> AXNode? {
        RowInteraction.find(window, identifier: identifier).first
    }

    @Test func realPanelShowsItsColumnsSideBySideAtMinimumSize() async throws {
        let memory = Memory(
            id: "mem_1", kind: "decision", line: "최소 폭에서도 한 줄 요약이 목록 단 안에 머물러야 하는 조금 긴 기억", body: "본문", keywords: ["정산"],
            projectID: "proj_b", topicID: "topic_z", sensitive: true, status: "active", userConfirmed: true,
            createdAt: "2026-12-03T12:14:00Z", updatedAt: "2026-12-03T12:14:00Z", remindAt: nil)
        let item = String(decoding: try JSONEncoder().encode(memory), as: UTF8.self)
        let harness = await TerminalHarness.make {
            ControlRoomScene.install($0)
            $0.plugin("GET", "/head/memory", .ok(#"{"items":[\#(item)],"total":1,"limit":30,"offset":0}"#))
            $0.plugin("GET", "/head/memory/mem_1", .ok(item.dropLast() + #","sources":[],"links":[],"history":[]}"#))
        }
        defer { harness.cleanup() }
        let model = harness.model
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        context.headMemoryPanel = { AnyView(HeadMemoryPanel(terminal: model)) }
        model.navigation.context = context
        try #require(await waitUntil { model.headProject != nil })
        model.openHeadMemory()
        let window = RowInteraction.show(TerminalRootView(model: model).memoryPhotos(), size: TerminalWindowPolicy.minimumContentSize())
        defer { RowInteraction.close(window) }
        try #require(await waitUntil { self.node(window, "headMemory.row.mem_1") != nil }, "기록부가 목록까지 그려진다")

        try await Task.sleep(for: .milliseconds(300))
        await RowInteraction.click(window, try #require(node(window, "headMemory.row.mem_1")))
        try #require(await waitUntil { self.node(window, "headMemory.detail.line") != nil }, "고른 기억의 상세가 그려진다")

        let content = window.convertToScreen(window.contentView!.frame)
        #expect(content.width == TerminalWindowPolicy.minimumContentSize().width, "내용이 창을 넓히지 않는다")
        let ids = ["headMemory.filters", "headMemory.list", "headMemory.detail"]
        let frames = try ids.map { try #require(node(window, $0), "\($0)").frame }
        for (id, frame) in zip(ids, frames) {
            #expect(frame.width > 0 && frame.height > 100 && content.insetBy(dx: -1, dy: -1).contains(frame), "\(id) \(frame)")
        }
        #expect(frames[0].maxX <= frames[1].minX + 1 && frames[1].maxX <= frames[2].minX + 1, "\(frames)")
        #expect(frames[1].width >= 340, "\(frames[1])")
        for id in ["headMemory.source", "headMemory.preview", "headMemory.rebuild"] {
            let frame = try #require(node(window, id), "\(id)").frame
            #expect(content.contains(frame) && frame.width > 20, "\(id) \(frame)")
        }
        #expect(node(window, "headMemory.panel") != nil && node(window, "settings.section.headMemory") != nil)
        #expect(node(window, "headMemory.close") == nil)
        model.navigation.showChat()
        #expect(await model.enterHead())
        try #require(await waitUntil { self.node(window, "headMemory.panel") == nil })
        #expect(node(window, "controlRoom.memory") == nil)
    }

    @Test func guidesStayWithoutErrorWhenUnassignedOrDisconnected() async throws {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0, assigned: false) }
        defer { harness.cleanup() }
        let model = harness.model
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        context.headMemoryPanel = { AnyView(HeadMemoryPanel(terminal: model)) }
        model.navigation.context = context
        try #require(await waitUntil { model.head != nil })
        model.openHeadMemory()
        let window = RowInteraction.show(TerminalRootView(model: model).memoryPhotos(), size: CGSize(width: 1280, height: 768))
        defer { RowInteraction.close(window) }
        #expect(await waitUntil { self.node(window, "headMemory.unassigned") != nil })
        #expect(node(window, "headMemory.error") == nil)
        model.shutdown()
        #expect(await waitUntil { self.node(window, "headMemory.disconnected") != nil })
        #expect(node(window, "headMemory.error") == nil && model.navigation.showingSettings)
    }
}
