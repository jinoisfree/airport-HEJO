import AppKit
import SwiftUI
import Testing
import Foundation
import Observation
import HejoCore
@testable import HejoApp

@MainActor @Suite(.serialized) struct HubApprovalClickTests {
    nonisolated static func item(_ id: String, _ state: String, _ at: String, _ perms: Int = 0) -> String {
        #"{"server_id":"demo","agent_id":"\#(id)","state":"\#(state)","name":"개발 \#(id)","permissions":\#(perms),"questions":0,"updated_at":"\#(at)"}"#
    }
    nonisolated static func list(_ rows: [String]) -> String { #"{"state":"connected","items":[\#(rows.joined(separator: ","))]}"# }
    nonisolated static func card(_ n: Int, _ cmd: String) -> String {
        #"{"id":"req\#(n)","kind":"tool","title":"Bash","detail":"{\n  \"name\": \"Bash\",\n  \"input\": {\n    \"command\": \"\#(cmd)\"\n  }\n}","blocked":"","masked":false,"fingerprint":"fp\#(n)","questions":[],"actions":[{"id":"reject","label":"거절","behavior":"deny"},{"id":"accept","label":"허용","behavior":"allow"}]}"#
    }
    nonisolated static func detail(_ cards: [String]) -> String {
        #"{"state":"connected","questions":[\#(cards.joined(separator: ","))],"timeline":[{"kind":"assistant_message","text":"확인할 내용이 있어요.","masked":false,"truncated":false}]}"#
    }
    private func window(_ cards: [String], moving: Bool = false, others: String = "running") async throws -> (TerminalHarness, NSWindow, DevHub, () -> Void) {
        final class Box: @unchecked Sendable { var cards: [String] = []; var tick = 0 }
        let box = Box(); box.cards = cards
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            let topic = ControlRoomScene.topicID
            server.plugin("GET", "/topics/\(topic)/agents/default/settings", .ok(Fixture.settings(topic: topic, profile: "default")))
            server.plugin("GET", "/topics/\(topic)/agents/default/context", .ok(Fixture.context(topic: topic, profile: "default")))
            server.plugin("GET", "/topics/\(topic)/messages", .ok(Fixture.page([Fixture.message("first", topic: topic, seq: 1, user: true, text: "안녕")])))
            server.plugin("POST", "/studio/jobs") { r in
                if r.json["command"] == .string("hub_list") {
                    if moving { box.tick += 1 }
                    let t = String(format: "2026-12-30T11:30:%02dZ", box.tick)
                    return .ok(Self.list([Self.item("a", box.cards.isEmpty ? others : "waiting", t, box.cards.count), Self.item("b", others, t)] + (0..<6).map { Self.item("c\($0)", others, "2026-12-30T11:30:00Z") }))
                }
                if r.json["command"] == .string("hub_answer") {
                    if case .string(let q)? = r.json["question_id"] { box.cards.removeAll { $0.contains("\"id\":\"\(q)\"") } }
                    return .ok(#"{"state":"accepted"}"#)
                }
                return .ok(Self.detail(r.json["agent_id"] == .string("a") ? box.cards : []))
            }
        }
        _ = await h.model.enterHead()
        try #require(await waitUntil { h.model.selectedTopicID == ControlRoomScene.topicID })
        let client = try #require(h.model.pluginClient)
        let hub = DevHub()
        let view = DevHubView(model: h.model, client: client, close: {}, hub: hub).background(Color(red: 0.04, green: 0.08, blue: 0.13))
            .environment(\.palette, TerminalPalette.make(isDark: true)).memoryPhotos()
        NSApplication.shared.finishLaunching()
        let w = CoverableWindow(contentRect: NSRect(x: 40, y: 40, width: 1280, height: 880), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = UUID().uuidString
        w.contentView = NSHostingView(rootView: view)
        w.orderFront(nil)
        w.isCovered = false
        try #require(await waitUntil(timeout: .seconds(15)) { hub.items.count == 8 })
        hub.selected = "demo/a"
        hub.flip.flip(reduceMotion: true, clearFocus: {})
        return (h, w, hub, { RowInteraction.close(w); h.cleanup() })
    }
    private func buttons(_ w: NSWindow) -> [CGRect] {
        RowInteraction.nodes(w).filter { $0.role == "AXButton" && ($0.title == "허용" || $0.label == "허용") }.map(\.frame)
    }

    private func press(_ w: NSWindow, _ frame: CGRect, interval: Int, count: Int = 2) async throws {
        let p = w.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        for n in 1...count {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                w.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: type == .leftMouseDown ? 1 : 0)))
            }
            if n < count { try await Task.sleep(for: .milliseconds(interval)) }
        }
    }

    @Test(arguments: [120, 300, 600, 900]) func bottomDoubleClick(interval: Int) async throws {
        let (h, w, hub, done) = try await window([Self.card(1, "echo 1"), Self.card(2, "echo 2")])
        defer { done() }
        try #require(await waitUntil(timeout: .seconds(10)) { buttons(w).count == 2 })
        try await Task.sleep(for: .milliseconds(800))
        let last = try #require(buttons(w).min { $0.midY < $1.midY })
        try await press(w, last, interval: interval)
        try await Task.sleep(for: .milliseconds(100))
        let sent = h.server.sent("POST", "/studio/jobs").filter { $0.json["command"] == .string("hub_answer") }.map { "\($0.json["question_id"]!)" }
        #expect(sent.count == 1)
        let item = try #require(hub.current)
        if interval == 300 {
            #expect(hub.details.page(item)?.questions.count == 2)
            // 부하가 높아 900ms 수면이 1초를 넘길 수 있어 실제 잠금 전환 시각을 잰다.
            @MainActor final class Timing { var start: ContinuousClock.Instant?; var end: ContinuousClock.Instant? }
            let timing = Timing()
            _ = withObservationTracking { hub.details.placement } onChange: {
                MainActor.assumeIsolated { timing.start = .now }
            }
            try #require(await waitUntil { hub.details.page(item)?.questions.count == 1 })
            let next = try #require(hub.details.page(item)?.questions.first)
            #expect(hub.details.busy(next))
            _ = withObservationTracking { hub.details.placement } onChange: {
                MainActor.assumeIsolated { timing.end = .now }
            }
            try #require(await waitUntil { !hub.details.busy(next) })
            let start = try #require(timing.start)
            let end = try #require(timing.end)
            #expect(start.duration(to: end) >= .seconds(1))
        }
    }

}

extension HubApprovalClickTests {
    @Test(arguments: [false, true])
    func externalReplacementUnderPointer(removeFirst: Bool) async throws {
        let one = Self.card(1, "echo 1"), two = Self.card(2, "echo 2")
        let (h, w, hub, done) = try await window(removeFirst ? [one, two] : [one])
        defer { done() }
        let client = try #require(h.model.pluginClient)
        let item = try #require(hub.current)
        try #require(await waitUntil { buttons(w).count == (removeFirst ? 2 : 1) })
        #expect(hub.details.placement == nil)
        let frame = try #require(buttons(w).max { $0.midY < $1.midY })
        h.server.plugin("POST", "/studio/jobs", .ok(Self.detail([two])))
        await hub.details.read(item, client: client, force: true)
        try await Task.sleep(for: .milliseconds(150))
        let second = try #require(hub.details.page(item)?.questions.first)
        #expect(second.id == "req2")
        #expect(hub.details.busy(second))
        try await press(w, frame, interval: 0, count: 1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.server.sent("POST", "/studio/jobs").allSatisfy { $0.json["command"] != .string("hub_answer") })
        let lock = try #require(hub.details.placement)
        await hub.details.read(item, client: client, force: true)
        #expect(hub.details.placement == lock)
        try #require(await waitUntil { !hub.details.busy(second) })
        await hub.details.read(item, client: client, force: true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(hub.details.placement == nil)
        let other = try #require(hub.items.first { $0.id != item.id })
        await hub.details.read(other, client: client, force: true)
        #expect(hub.details.placement == nil)
        hub.selected = other.id
        try #require(await waitUntil { hub.details.placement != nil })
    }
}

extension HubApprovalClickTests {
    @Test(arguments: ["123", "12", "12-empty"])
    func lowerCardReplacementUnderPointer(_ mode: String) async throws {
        let one = Self.card(1, "echo 1"), two = Self.card(2, "echo 2"), three = Self.card(3, "echo 3")
        let initial = mode == "123" ? [one, two, three] : [one, two]
        let (h, w, hub, done) = try await window(initial)
        defer { done() }
        let client = try #require(h.model.pluginClient)
        let item = try #require(hub.current)
        try #require(await waitUntil { buttons(w).count == initial.count })
        let target = buttons(w).sorted { $0.midY > $1.midY }[1]
        func refresh(_ cards: [String]) async {
            h.server.plugin("POST", "/studio/jobs", .ok(Self.detail(cards)))
            await hub.details.read(item, client: client, force: true)
        }
        if mode == "12-empty" {
            await refresh([])
            try #require(await waitUntil { buttons(w).isEmpty })
            await refresh(initial)
            try #require(await waitUntil { buttons(w).count == initial.count })
            #expect(hub.details.placement == nil)
            await refresh([])
            try #require(await waitUntil { buttons(w).isEmpty })
        }
        await refresh([one, three])
        try await Task.sleep(for: .milliseconds(150))
        try await press(w, target, interval: 0, count: 1)
        let token = try #require(hub.details.placement)
        for _ in 0..<3 { await refresh([one, three]) }
        #expect(hub.details.placement == token)
        #expect(h.server.sent("POST", "/studio/jobs").allSatisfy { $0.json["command"] != .string("hub_answer") })
        try #require(await waitUntil { hub.details.placement == nil })
        await refresh([one, three])
        try await Task.sleep(for: .milliseconds(100))
        #expect(hub.details.placement == nil)
    }
}
