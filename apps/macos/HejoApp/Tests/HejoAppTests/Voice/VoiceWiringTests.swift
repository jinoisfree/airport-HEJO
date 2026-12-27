// 통화 모델이 터미널 모델·서버 이벤트·창 여닫기에 실제로 이어져 있는지 본다.
// 엔진만 가짜(`FakeVoiceEngine`)이고 요청은 모의 서버까지 실제 클라이언트로 나간다. 마이크·키체인·네트워크를 쓰지 않는다.
// HEJO_VOICE_EVIDENCE에 폴더를 주면 실제 화면 전체의 그림을 저장한다(눈으로 확인하는 용도).
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite("음성대화 배선", .serialized)
struct VoiceWiringTests {
    private nonisolated static let voiceTopic = "topic_voice"
    private nonisolated static let space = ControlRoomScene.projectID

    /// 음성 주제에서 헤드가 낸 허락 요청.
    private static func approval(_ id: String) -> String {
        let pending = Fixture.approval(id, project: space, topic: voiceTopic)
        return #"{"pending":\#(pending.replacingOccurrences(of: #""profile":"atlas""#, with: #""profile":"default""#))}"#
    }

    /// 통화를 열 수 있는 서버와 화면 모델.
    @MainActor
    private final class Scene {
        var engines: [FakeVoiceEngine] = []
        var events: [HejoEvent] = []
        private(set) var harness: TerminalHarness!
        var model: TerminalModel { harness.model }
        var server: MockHejoServer { harness.server }
        var call: VoiceCallModel { harness.model.voiceCall }
        /// 엔진이 아직 없으면 이 시험만 실패로 적고 빈 엔진을 준다. `try? #require`는 실패를 적지 않는다.
        var engine: FakeVoiceEngine {
            if let engine = engines.last { return engine }
            Issue.record("통화 엔진이 만들어지지 않았다")
            return FakeVoiceEngine()
        }

        static func make(assigned: Bool = true) async -> Scene {
            let scene = Scene()
            scene.harness = await TerminalHarness.make { server in
                ControlRoomScene.install(server, assigned: assigned)
                server.route("GET", "/api/status", .ok(#"{"version":"1.0.6","auth_required":true,"profiles":["default"]}"#))
                server.plugin("GET", "/head/voice", .ok(
                    #"{"profile":"default","ready":true,"auth":"subscription","model":null,"voice":"","voices":[],"instructions":"","restorable":true}"#))
                server.route("GET", "/api/audio/voice-live/status", .ok(
                    #"{"ok":true,"engines":{"gpt-live":{"available":true,"auth":"subscription"}}}"#))
                server.route("POST", "/api/audio/voice-live/session", .ok(
                    #"{"ok":true,"session":{"id":"rtc_example_1"},"transport":{"type":"webrtc","sdp":"v=0 answer"},"protocol":"frameless_bidi"}"#))
                server.plugin("POST", "/projects/\(space)/topics") { request in
                    guard case .string(let title)? = request.json["title"] else { return .error(400, code: "bad_request") }
                    return .created(topic(title: title))
                }
                server.plugin("GET", "/topics/\(voiceTopic)", .ok(topic()))
                server.plugin("GET", "/topics/\(voiceTopic)/messages", .ok(Fixture.page([])))
                server.plugin("POST", "/topics/\(voiceTopic)/messages", .created(Fixture.sendResult(
                    message: Fixture.message("msg_v1", topic: voiceTopic, seq: 1, user: true, text: "오늘 일정 알려줘"),
                    deliveries: [Fixture.delivery("dlv_v1", message: "msg_v1", profile: "default", state: "queued")])))
            } makeVoiceEngine: { [weak scene] in
                let engine = FakeVoiceEngine()
                scene?.engines.append(engine)
                return engine
            }
            scene.model.installPresentation(settings: PetSettings(defaults: scene.harness.settings))
            scene.model.onEvent = { [weak scene] in scene?.events.append($0) }
            #expect(await waitUntil { scene.model.head != nil })
            return scene
        }

        func connect() async {
            let before = engines.count
            call.start()
            #expect(await waitUntil { self.engines.count == before + 1 && self.engine.ready })
            let reply = await engine.post(.session(sdp: "v=0 offer", history: []))
            #expect(reply == .session(sdp: "v=0 answer", protocol: "frameless_bidi"))
            await engine.post(.phase(name: "listening", deep: false))
            #expect(call.phase == .listening && call.topicID == voiceTopic)
        }

        /// 주제의 답이 끝나고 이륙한 것처럼 이벤트를 보낸다.
        func finishReply(topic id: String, project: String, message: String, delivery: String, event: String) {
            server.emit("message.completed", id: event + "-1", data: EventJSON.completed(
                topic: id, message: Fixture.message(message, topic: id, seq: 2, profile: "default", text: "회의가 두 건 있어요", delivery: delivery),
                delivery: Fixture.delivery(delivery, message: "msg_v1", profile: "default", state: "done", reply: message)))
            for (number, status) in [(2, "BOARDING"), (3, "DEPARTED")] {
                server.emit("topic.updated", id: "\(event)-\(number)", data: updated(id, project: project, status: status))
            }
        }

        func updated(_ id: String, project: String, status: String) -> String {
            let previous = status == "DEPARTED" ? "BOARDING" : "DEPARTED"
            return #"{"topic":\#(Fixture.topic(id, project: project, title: "제목", no: 9, status: status)),"previous_status":"\#(previous)","reason":"status","takeoff":\#(status == "DEPARTED")}"#
        }

        func completed(_ id: String) -> Bool {
            events.contains { if case .messageCompleted(let data) = $0 { data.topicID == id } else { false } }
        }

        nonisolated static func topic(title: String = "음성대화") -> String {
            Fixture.topic(voiceTopic, project: space, title: title, no: 9, recipient: "default")
        }
    }

    @Test("통화를 열면 관제실에 음성 주제를 만들고, 말은 그 주제로 나가며 답은 엔진에 돌아온다")
    func opensThroughRealClients() async throws {
        let scene = await Scene.make()
        defer { scene.harness.cleanup() }
        await scene.connect()
        #expect(scene.server.sent("POST", "/projects/\(Self.space)/topics").count == 1)

        guard case .turn = await scene.engine.post(.delegate(prompt: "오늘 일정 알려줘", context: "", route: .fast, action: .new)) else {
            Issue.record("말이 전달되지 않았다")
            return
        }
        let sent = try #require(scene.server.sent("POST", "/topics/\(Self.voiceTopic)/messages").first)
        #expect(sent.json["to"] == .array([.string("default")]))
        guard case .object(let voice)? = sent.json["voice"] else { Issue.record("voice 표시가 없다"); return }
        #expect(voice["route"] == .string("fast"))

        scene.finishReply(topic: Self.voiceTopic, project: Self.space, message: "msg_v2", delivery: "dlv_v1", event: "e1")
        #expect(await waitUntil { scene.engine.turns.contains { $0.text.contains("회의가 두 건 있어요") } })
    }

    @Test("통화 중인 주제의 완료·이륙은 알림과 안 읽음에서 빠지고 이륙 수는 센다. 다른 주제와 끊은 뒤는 그대로다")
    func quietsOnlyTheCall() async {
        let scene = await Scene.make()
        defer { scene.harness.cleanup() }
        await scene.connect()
        let model = scene.model
        let today = model.takeoff.todayCount

        scene.finishReply(topic: Self.voiceTopic, project: Self.space, message: "msg_v2", delivery: "dlv_v1", event: "e1")
        #expect(await waitUntil { model.takeoff.todayCount == today + 1 })
        #expect(!scene.completed(Self.voiceTopic))
        #expect(!model.hasUnreadReply(Self.voiceTopic))
        #expect(model.latestAnswerSeq(topicID: Self.voiceTopic) > 0, "통화 중에도 답이 온 것은 비행기가 안다")
        #expect(model.takeoff.currentNotice == nil)

        scene.finishReply(topic: "topic_b", project: "proj_a", message: "msg_b2", delivery: "dlv_b", event: "e2")
        #expect(await waitUntil { model.takeoff.todayCount == today + 2 })
        #expect(scene.completed("topic_b"))
        #expect(model.hasUnreadReply("topic_b"))
        #expect(model.takeoff.currentNotice?.topicID == "topic_b")

        scene.call.hangUp()
        scene.finishReply(topic: Self.voiceTopic, project: Self.space, message: "msg_v4", delivery: "dlv_v2", event: "e3")
        #expect(await waitUntil { model.takeoff.todayCount == today + 3 })
        #expect(scene.completed(Self.voiceTopic) && model.hasUnreadReply(Self.voiceTopic))
    }

    @Test("통화 중인 주제의 허락 요청은 알림에 그대로 나가고 통화는 답을 기다린다")
    func keepsApprovals() async {
        let scene = await Scene.make()
        defer { scene.harness.cleanup() }
        await scene.connect()
        scene.server.emit("approval.requested", id: "a1", data: Self.approval("pnd_v"))
        #expect(await waitUntil { scene.call.phase == .asking })
        #expect(scene.engine.attention == [true])
        #expect(scene.events.contains { if case .approvalRequested(let data) = $0 { data.pending.id == "pnd_v" } else { false } })
        #expect(scene.model.pending.items.contains { $0.id == "pnd_v" })
    }

    @Test("같은 서버에 다시 연결해도 통화가 이어지고 새 연결의 이벤트를 받는다")
    func survivesReconnect() async {
        let scene = await Scene.make()
        defer { scene.harness.cleanup() }
        await scene.connect()
        let streams = scene.server.requests.filter { $0.method == "STREAM" }.count
        scene.model.reconnect()
        #expect(await waitUntil {
            scene.server.requests.filter { $0.method == "STREAM" }.count > streams && scene.model.eventStream == .live
        })
        #expect(await waitUntil { scene.model.head != nil })
        #expect(scene.call.phase == .listening && scene.engine.micOpen)
        // 새 연결의 이벤트가 이 통화에 닿는다. 열린 허락은 서버의 주제에도 보인다: 다시 연결한 통화가 늦게 읽어도 지우지 않는다.
        scene.server.plugin("GET", "/topics/\(Self.voiceTopic)", .ok(
            Scene.topic().replacingOccurrences(of: #""pending_count":0"#, with: #""pending_count":1"#)))
        scene.server.emit("approval.requested", id: "a2", data: Self.approval("pnd_w"))
        #expect(await waitUntil { scene.call.phase == .asking })
        scene.server.plugin("GET", "/topics/\(Self.voiceTopic)", .ok(Scene.topic()))
        scene.server.emit("topic.updated", id: "a3", data: scene.updated(Self.voiceTopic, project: Self.space, status: "BOARDING"))
        #expect(await waitUntil { scene.call.phase == .listening })
    }

    @Test("터미널을 닫으면 설정을 따르고, 앱을 끝내면 언제나 마이크를 놓는다")
    func followsWindowAndQuit() async {
        let scene = await Scene.make()
        defer { scene.harness.cleanup() }
        await scene.connect()
        scene.model.voicePreferences.keepsWhenClosed = true
        scene.model.presentation.onHide?()
        #expect(scene.call.phase == .listening)
        scene.model.voicePreferences.keepsWhenClosed = false
        scene.model.presentation.onHide?()
        #expect(scene.call.phase == .idle && scene.call.lastEnded?.reason == .terminalClosed)
        let first = scene.engine
        #expect(await waitUntil { !first.micOpen })

        await scene.connect()
        scene.call.shutDown()
        let second = scene.engine
        #expect(second !== first && scene.call.phase == .idle)
        #expect(await waitUntil { !second.micOpen })
    }

    @Test("헤드가 지정되지 않았으면 안내를 보이고 마이크를 열지 않는다")
    func needsHead() async {
        let scene = await Scene.make(assigned: false)
        defer { scene.harness.cleanup() }
        scene.call.start()
        #expect(await waitUntil { scene.call.phase == .needsSetup(.headMissing) })
        #expect(scene.engines.isEmpty)
        #expect(!scene.server.requests.contains { $0.path.hasPrefix("/api/audio/") })
    }

    @Test("통화 줄은 통화 중인 주제에만 보이고, 시작 전 안내는 보고 있는 채팅에 보인다")
    func barPlacement() async {
        let scene = await Scene.make()
        defer { scene.harness.cleanup() }
        #expect(VoiceCallPlacement.showsBar(scene.call, topicID: "topic_a"))
        await scene.connect()
        #expect(VoiceCallPlacement.showsBar(scene.call, topicID: Self.voiceTopic))
        #expect(!VoiceCallPlacement.showsBar(scene.call, topicID: "topic_a"))
        scene.call.openTopic()
        #expect(await waitUntil { scene.model.selectedTopicID == Self.voiceTopic })
        #expect(scene.model.isHeadSelected)
    }

    // MARK: 실제 화면

    @Test("가장 좁은 전체 창과 라이트 창에서도 위쪽 막대와 통화 줄이 넘치지 않는다")
    func fitsRealScreens() async throws {
        let scene = await Scene.make()
        defer { scene.harness.cleanup() }
        let model = scene.model
        model.presentation.onSwitch = { _ in true }
        try await check(model, "full-idle", size: TerminalWindowPolicy.minimumContentSize())
        #expect(await model.enterHead())
        #expect(await waitUntil { model.selectedTopicID == ControlRoomScene.topicID })
        try await check(model, "full-room-nocall", size: TerminalWindowPolicy.minimumContentSize())
        model.selectProject("proj_a")
        await scene.connect()
        try await check(model, "full-elsewhere", size: TerminalWindowPolicy.minimumContentSize())
        scene.call.openTopic()
        #expect(await waitUntil { model.selectedTopicID == Self.voiceTopic })
        await scene.engine.post(.caption(VoiceCaption(role: .user, text: "내일 일정이랑 회의 자료를 같이 정리해 줘", final: false)))
        try await check(model, "full-call", size: TerminalWindowPolicy.minimumContentSize())
        try #require(model.switchTerminalMode())
        #expect(await waitUntil { model.lightReady })
        try await check(model, "light-elsewhere", size: LightWindowLayout.minimumSize)
        scene.call.openTopic()
        #expect(await waitUntil { model.selectedTopicID == Self.voiceTopic })
        try await check(model, "light-call", size: LightWindowLayout.minimumSize)
        scene.call.hangUp()
        try await check(model, "light-ended", size: LightWindowLayout.minimumSize)
    }

    private func check(_ model: TerminalModel, _ name: String, size: CGSize) async throws {
        let bar = ViewProbe.reportedSize(of: TopBarView(model: model), proposedWidth: size.width, height: 56)
        #expect(bar.width <= size.width, "\(name) 위쪽 막대 \(bar)")
        for dark in [true, false] {
            let palette = TerminalPalette.make(isDark: dark)
            let root = TerminalRootView(model: model).environment(\.palette, palette).environment(\.hejoReduceMotion, true)
                .environment(\.colorScheme, dark ? .dark : .light).frame(width: size.width, height: size.height)
            let hosting = NSHostingView(rootView: root)
            hosting.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: hosting.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            defer { window.contentView = nil; window.close() }
            for _ in 0..<10 {
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
            }
            #expect(hosting.fittingSize.width <= size.width, "\(name) 화면 \(hosting.fittingSize)")
            guard let folder = ProcessInfo.processInfo.environment["HEJO_VOICE_EVIDENCE"] else { continue }
            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }
}
