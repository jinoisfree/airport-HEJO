import AppKit
import SwiftUI
import Testing
import Foundation
import HejoCore
@testable import HejoApp

@MainActor struct DevHubTests {
    @Test func waitingAndDisconnect() throws {
        let hub = DevHub()
        let json = #"{"state":"connected","items":[{"server_id":"a","agent_id":"1","name":"A","state":"running","permissions":0,"questions":0,"updated_at":"t"},{"server_id":"b","agent_id":"1","name":"B","state":"waiting","permissions":1,"questions":0,"updated_at":"t"}]}"#
        hub.apply(try JSONDecoder().decode(HubList.self, from: Data(json.utf8)))
        #expect(hub.items.map(\.name) == ["B","A"])
        hub.selected = hub.items.first?.id
        hub.draft = "초안"
        hub.selected = hub.items.last?.id
        #expect(hub.draft.isEmpty)
        hub.apply(nil)
        #expect(hub.items.allSatisfy { $0.state == "disconnected" })
        hub.selected = hub.items.first?.id
        #expect(hub.draft == "초안")
        #expect(!hub.canSend)
    }
}

extension DevHubTests {
    @Test func watchStopsWhenCancelled() async {
        let hub = DevHub()
        var calls = 0
        let task = Task { await hub.watch { calls += 1; throw CancellationError() } }
        #expect(await waitUntil { calls > 0 })
        task.cancel()
        await task.value
        #expect(calls == 1)
    }

    @Test func sendsOnlyToSelectedMonitor() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        h.server.plugin("POST", "/studio/jobs", .ok(Self.page))
        let hub = DevHub()
        hub.apply(try await client.hubList())
        hub.selected = hub.items[3].id
        hub.draft = "허락"
        h.server.plugin("POST", "/studio/jobs", .ok(#"{"state":"unknown","prior_unknown":true}"#))
        let delivery = hub.send(client)
        hub.draft = ""
        #expect(hub.work.hasUnsentWork)
        hub.draft = "허락"
        hub.selected = hub.items[0].id
        await delivery?.value
        #expect(hub.messages.isEmpty)
        hub.selected = hub.items[3].id
        let sent = h.server.sent("POST", "/studio/jobs")
        #expect(sent.count == 2)
        let data = try #require(sent.last?.body)
        let body = try JSONDecoder().decode([String:String].self, from: data)
        #expect(body["command"] == "hub_message")
        #expect(body["agent_id"] == hub.current?.agent_id)
        #expect(body["server_id"] == hub.current?.server_id)
        #expect(hub.draft == "허락")
        #expect(hub.messages.last?.contains("앞서") == true)
    }

    private static var page: String {
        let names = ["사진 보관함", "노선 즐겨찾기", "표 내려받기", "도서 검색", "주간 요약", "문서 정리"]
        let rows = (0..<14).map { i in
            let state = i < 3 ? "waiting" : i < 9 ? "running" : i == 9 ? "disconnected" : "finished"
            let name = i < names.count ? names[i] : "개발 \(i+1)"
            return #"{"server_id":"demo","agent_id":"agent_\#(i)","state":"\#(state)","name":"\#(name)","permissions":\#(i == 0 ? 1 : 0),"questions":\#((1...2).contains(i) ? 1 : 0),"updated_at":"2026-12-30T11:30:00Z"}"#
        }
        return #"{"state":"connected","items":[\#(rows.joined(separator: ","))]}"#
    }

    // 합성 자료만 쓰는 실제 창 측정. 평소 시험에는 창을 띄우지 않는다.
    @Test func windowSample() async throws {
        guard let dir = ProcessInfo.processInfo.environment["HEJO_HUB_SAMPLE"] else { return }
        NSApplication.shared.finishLaunching()
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            let list = Self.page
            server.plugin("POST", "/studio/jobs") { request in
                guard request.json["command"] == .string("hub_detail") else { return .ok(list) }
                let id = request.json["agent_id"]
                let tool = #"{"id":"one","kind":"tool","title":"사진 목록 확인","detail":"{\"name\":\"Bash\",\"input\":{\"command\":\"ls -l samples\"},\"description\":\"사진 이름을 확인합니다.\"}","blocked":"","masked":false,"fingerprint":"demo1","questions":[],"actions":[{"id":"reject","label":"거절","behavior":"deny"},{"id":"accept","label":"허용","behavior":"allow"}]}"#
                let question = #"{"id":"two","kind":"question","title":"표시 순서","detail":"","blocked":"","masked":false,"fingerprint":"demo2","questions":[{"header":"순서","question":"어떤 순서로 보여 드릴까요?","multi_select":false,"options":[{"label":"최신순"},{"label":"이름순"}]}],"actions":[]}"#
                let card = id == .string("agent_0") ? tool : (id == .string("agent_1") || id == .string("agent_2")) ? question : ""
                let reply = card.isEmpty ? "검색 결과를 정리하고 있어요. 빠진 항목이 있는지 확인할게요." : "작업을 이어가기 전에 확인할 내용이 있어요."
                return .ok(#"{"state":"connected","questions":[\#(card)],"timeline":[{"kind":"user_message","text":"목록을 정리해 줘.","masked":false,"truncated":false},{"kind":"assistant_message","text":"\#(reply)","masked":false,"truncated":false}]}"#)
            }
            let topic = ControlRoomScene.topicID
            server.plugin("GET", "/topics/\(topic)/agents/default/settings", .ok(Fixture.settings(topic: topic, profile: "default")))
            server.plugin("GET", "/topics/\(topic)/agents/default/context", .ok(Fixture.context(topic: topic, profile: "default")))
            server.plugin("GET", "/topics/\(topic)/messages", .ok(Fixture.page([
                Fixture.message("first", topic: topic, seq: 1, user: true, text: "오늘 맡긴 개발을 한눈에 보고 싶어."),
                Fixture.message("second", topic: topic, seq: 2, profile: "default", text: "왼쪽에서 개발을 고르면 그 개발로 지시를 보낼 수 있어요.")
            ])))
        }
        defer { h.cleanup() }
        _ = await h.model.enterHead()
        try #require(await waitUntil { h.model.selectedTopicID == ControlRoomScene.topicID })
        let client = try #require(h.model.pluginClient)
        let window = CoverableWindow(contentRect: NSRect(x: 10,y: 30,width: 1687,height: 880), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        defer { window.close() }
        func mount<V: View>(_ view: V) {
            let host = NSHostingView(rootView: view.environment(\.palette, TerminalPalette.make(isDark: true)).memoryPhotos())
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
        }
        func measure(_ name: String) async throws {
            try await Task.sleep(for: .seconds(2))
            let start = Date(), cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            try await Task.sleep(for: .seconds(6))
            let percent = 100 * Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e9 / Date().timeIntervalSince(start)
            print("HUB CPU",name,percent,window.occlusionState.contains(.visible))
        }
        let hub = DevHub()
        mount(DevHubView(model:h.model,client:client,close:{},hub:hub).background(Color(red:0.04,green:0.08,blue:0.13)))
        try await measure("open")
        #expect(!h.server.sent("POST","/studio/jobs").isEmpty)
        func capture(_ name: String) async throws {
            try await Task.sleep(for: .seconds(1))
            let shot = Process()
            shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-o", "-l", String(window.windowNumber), dir + "/" + name + ".png"]
            try shot.run()
            shot.waitUntilExit()
            #expect(shot.terminationStatus == 0)
        }
        try #require(hub.items.count == 14)
        for width in [1687,1280] {
            window.setContentSize(NSSize(width:width,height:880))
            if hub.flip.state.side == .dev { hub.flip.flip(reduceMotion: true, clearFocus: {}) }
            try await capture("wall-\(width)")
            for (index, name) in [(0,"permission"), (1,"question"), (3,"chat")] {
                hub.selected = hub.items[index].id
                if hub.flip.state.side == .tower { hub.flip.flip(reduceMotion: false, clearFocus: {}) }
                try await capture("\(name)-\(width)")
            }
        }
        let reads = h.server.sent("POST","/studio/jobs").filter { $0.json["command"] == .string("hub_detail") }
        print("HUB detail reads", reads.count)
        #expect((6...9).contains(reads.count))
        window.setContentSize(NSSize(width:1687,height:880))
        window.isCovered = true
        let hidden = h.server.sent("POST","/studio/jobs").count
        try await Task.sleep(for: .seconds(9))
        #expect(h.server.sent("POST","/studio/jobs").count == hidden)
        mount(ChatView(model:h.model))
        window.isCovered = false
        let before = h.server.sent("POST","/studio/jobs").count
        try await measure("chat only")
        mount(TerminalRootView(model:h.model))
        try await measure("closed")
        try await Task.sleep(for:.seconds(1))
        #expect(h.server.sent("POST","/studio/jobs").count == before)
    }
}

extension DevHubTests {
    @Test func summaryAndDetailBudget() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let hub = DevHub()
        let client = try #require(h.model.pluginClient)
        hub.apply(try JSONDecoder().decode(HubList.self, from: Data(Self.page.replacingOccurrences(of: "finished", with: "error").utf8)))
        #expect(hub.counts.values.reduce(0,+) == 14)
        #expect(hub.counts["error"] == 4)
        #expect(!hub.items[0].localTime.contains("T11:"))
        h.server.plugin("POST", "/studio/jobs", .ok(#"{"state":"connected","questions":[],"timeline":[]}"#))
        for _ in 0..<2 {
            for item in hub.items.prefix(6) { await hub.details.read(item, client: client) }
        }
        #expect(h.server.sent("POST", "/studio/jobs").count == 6)
    }
}
