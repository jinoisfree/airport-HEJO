import AppKit
import SwiftUI
import Testing
@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor
struct TopicDeleteMenuTests {
    /// 화면에 창을 띄우지 않고 지정한 열을 위에서 아래로 훑어 실제 SwiftUI 문맥 메뉴를 읽는다.
    private func withMenu<V: View>(
        _ view: V, width: CGFloat, height: CGFloat, x: CGFloat,
        check: (NSMenu?) throws -> Void
    ) throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.frame(width: width, height: height))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try check(deletionMenu(in: host, window: window, x: x))
    }

    private func deletionMenu(in host: NSView, window: NSWindow, x: CGFloat) throws -> NSMenu? {
        host.layoutSubtreeIfNeeded()
        for y in stride(from: host.bounds.height - 8, to: 0, by: -12) {
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            if let menu = host.menu(for: event), menu.item(withTitle: "주제 삭제…") != nil {
                return menu
            }
        }
        return nil
    }

    @Test func studioNarrowWindowOffersDeletionInBothLists() async throws {
        let studio = try await StudioHost(width: 720, jobs: [
            StudioFixture.job("open", title: "준비", capabilities: ["status", "delete"]),
            StudioFixture.workspaceJob("stored", title: "준비", capabilities: ["status", "unarchive", "delete"],
                                       archived: true, tabs: [])
        ])
        defer { studio.close() }
        let model = studio.workspace
        model.search = "준비"
        for filter in [TopicListFilter.all, .archived] {
            model.filter = filter
            await studio.settle()
            let found = try deletionMenu(in: studio.host, window: studio.window, x: 345)
            let menu = try #require(found)
            #expect(menu.items.map(\.title) == ["주제 삭제…"])
            #expect(model.selectedID == "open")
            #expect(await studio.fake.count("delete") == 0)
        }
    }

    @Test func boardAndNarrowHeaderRetainActions() async throws {
        let harness = await TerminalHarness.make()
        defer { harness.model.shutdown(); harness.cleanup() }
        let model = harness.model
        let topic = try #require(model.displayedTopics.first)
        let selected = model.selectedTopicID
        try withMenu(DeparturesBoard(model: model).memoryPhotos(), width: 500, height: 320, x: 160) { menu in
            // 줄 우클릭: 고정, 한 주제 삭제와 선택 모드 켜기(여러 주제 보관·삭제).
            #expect(menu?.items.map(\.title) == ["고정", "주제 삭제…", TopicBulkText.startMenuTitle])
        }
        let header = ChatBoardingPass(topic: topic, project: nil, model: model)
        try withMenu(header, width: 448, height: 76, x: 80) { menu in
            #expect(menu?.items.filter { !$0.isSeparatorItem }.map(\.title) == ["제목 바꾸기…", "주제 보관", "주제 삭제…"])
        }
        #expect(model.selectedTopicID == selected)
        #expect(harness.server.sent("DELETE", "/topics/\(topic.id)").isEmpty)
    }

    @Test func actualSheetDefaultsToCancelAndRequiresExplicitDelete() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        let topic = try #require(model.selectedTopic)
        h.server.plugin("DELETE", "/topics/\(topic.id)", .ok(#"{"id":"\#(topic.id)","deleted":true}"#))
        let view = ChatBoardingPass(topic: topic, project: model.selectedProject, model: model)
        let host = NSHostingView(rootView: view.frame(width: 500, height: 76))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 76),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.orderOut(nil)
            window.close()
            window.contentView = nil
        }
        func buttons(in view: NSView) -> [NSButton] {
            (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
        }
        for name in ["취소", "삭제"] {
            host.layoutSubtreeIfNeeded()
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: NSPoint(x: 80, y: 38), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            let menu = try #require(host.menu(for: event))
            let index = menu.indexOfItem(withTitle: "주제 삭제…")
            try #require(index >= 0)
            menu.performActionForItem(at: index)
            try #require(await waitUntil { window.attachedSheet?.contentView != nil })
            let sheet = try #require(window.attachedSheet)
            let visible = buttons(in: try #require(sheet.contentView))
            let cancel = try #require(visible.first { $0.title == "취소" })
            let remove = try #require(visible.first { $0.title == "삭제" })
            #expect(cancel.keyEquivalent == "\r" || sheet.defaultButtonCell === cancel.cell)
            #expect(remove.keyEquivalent != "\r" && sheet.defaultButtonCell !== remove.cell)
            #expect(h.server.writes.isEmpty)
            (name == "취소" ? cancel : remove).performClick(nil)
            try #require(await waitUntil { window.attachedSheet == nil })
        }
        #expect(await waitUntil { model.displayedTopics.count == 1 })
        #expect(h.server.writes.map(\.pluginPath) == ["/topics/\(topic.id)"])
    }

    @Test func customerHeadAndFinanceShowTheMenuOnRowsAndHeaders() async throws {
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            FinanceScene.install(server)
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                Fixture.customerTopic("topic_a", title: "고객 문의", no: 1, source: "instagram")
            ])))
        }
        let model = h.model
        defer { model.shutdown(); h.cleanup() }
        func checkHeader() throws {
            let topic = try #require(model.selectedTopic)
            try withMenu(ChatBoardingPass(topic: topic, project: model.selectedProject, model: model),
                         width: 448, height: 76, x: 80) { menu in
                #expect(menu?.items.last?.title == "주제 삭제…")
            }
        }
        for id in ["topic_a", ControlRoomScene.topicID] {
            if id == ControlRoomScene.topicID { _ = await model.enterHead() }
            try #require(await waitUntil { model.displayedTopics.first?.id == id && model.selectedTopic?.id == id })
            try withMenu(DeparturesBoard(model: model).memoryPhotos(), width: 500, height: 320, x: 160) {
                #expect($0?.items.map(\.title) == ["고정", "주제 삭제…", TopicBulkText.startMenuTitle])
            }
            try checkHeader()
        }
        let client = try #require(model.pluginClient)
        let desk = FinanceDesk(ledger: FinanceModel(client: client, profiles: ["nova"]), terminal: model)
        defer { desk.close() }
        await desk.open()
        try #require(await waitUntil { desk.selectedTopicID == FinanceScene.topicID })
        let selection = desk.topicSelection(search: .constant("점검"), filter: .constant(.all))
        let view = TopicWorkspace(title: "금융 채팅", selection: selection, topicWidth: .constant(174),
                                  chatWidth: .constant(380), content: { Color.clear }, chat: { Color.clear })
        try withMenu(view, width: TopicLayout.minimumWidth, height: 440, x: 370) {
            #expect($0?.items.map(\.title) == ["고정", "주제 삭제…"])
        }
        try checkHeader()
        #expect(!h.server.writes.contains { $0.method == "DELETE" })
    }

    @Test func narrowPanelSearchAndArchiveSkipDrafts() throws {
        for id in ["stored", "archived", "draft"] {
            let archived = id == "archived"
            let row = TopicRowData(id: id, title: "보고서", preview: "", completed: false, busy: false, archived: archived)
            let selection = TopicSelection(
                rows: [row], selectedID: nil, search: .constant("보고"), filter: .constant(archived ? .archived : .all),
                filters: TopicListFilter.allCases, shortLabels: true,
                select: { _ in Issue.record("우클릭으로 선택이 바뀜") }, create: {}, toggleCompletion: {},
                deletionTarget: { key in
                    guard key != "draft" else { return nil }
                    return TopicDeletionTarget(id: key, title: row.title, detail: key) { Issue.record("확인 없이 삭제") }
                })
            let view = TopicWorkspace(title: "주제", selection: selection, topicWidth: .constant(174),
                                      chatWidth: .constant(380), content: { Color.clear }, chat: { Color.clear })
            try withMenu(view, width: TopicLayout.minimumWidth, height: 440, x: 370) { menu in
                #expect((menu != nil) == (id != "draft"))
            }
        }
    }

    @Test func matchingTitleDoesNotChangeSelectionAndEachConfirmationIsSingleUse() throws {
        var deleted: [String] = []
        var selected = "a"
        var pending: TopicDeleteConfirmation?
        let binding = Binding(get: { pending }, set: { pending = $0 })
        let target = TopicDeletionTarget(id: "b", title: "보고서", detail: "HJ002") { deleted.append("b") }
        let row = Button("보고서") { selected = "b" }
            .contextMenu { TopicDeleteMenuItem(target: target, pending: binding) }
        try withMenu(row, width: 160, height: 52, x: 80) { result in
            let menu = try #require(result)
            menu.performActionForItem(at: 0)
            let first = try #require(pending)
            for phrase in ["HJ002", "보고서", "HEJO 대화", "첨부", "개발팀장", "복구", "Hermes·Paseo 원본"] {
                #expect(first.message.contains(phrase))
            }
            first.cancel()
            pending = nil
            first.confirm()
            #expect(deleted.isEmpty)
            menu.performActionForItem(at: 0)
            let next = try #require(pending)
            #expect(deleted.isEmpty)
            next.confirm()
            next.confirm()
            #expect(deleted == ["b"])
            #expect(selected == "a")
        }
    }

    // 시크릿 대화는 원본이 남는다는 말 대신 Hermes 기록까지 지운다고 알린다(AC-7.4). 남는 고정 아티팩트 줄은 그대로 붙는다.
    @Test func secretTopicSaysHermesRecordsAreDeletedToo() {
        let kept = "Hermes·Paseo 원본과 작업 폴더는 그대로 남습니다."
        let erased = "Hermes에 있는 대화 기록까지 지웁니다. Hermes가 꺼져 있으면 다시 연결될 때 지웁니다. AI 모델 회사에 남는 기록은 지울 수 없습니다."
        func message(secret: Bool) -> String {
            TopicDeleteConfirmation(
                TopicDeletionTarget(id: "a", title: "시크릿 대화", detail: "HJ001", secret: secret) {}, note: "고정한 결과물 1개는 남아요."
            ).message
        }
        let secret = message(secret: true), plain = message(secret: false)
        #expect(secret.contains(erased) && !secret.contains("Hermes·Paseo") && !secret.contains("그대로 남습니다"))
        #expect(plain.contains(kept) && !plain.contains("Hermes에 있는"))
        #expect(secret == plain.replacingOccurrences(of: kept, with: erased))
    }
}
