// 통화의 시작·주제·끊는 조건·자동 끊기(T-06).
import AppKit
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
struct VoiceCallLifecycleTests {
    private static let offline = HejoError.connectionFailed(.timeout)

    // MARK: 시작

    @Test("헤드가 없거나 연결이 없으면 서버에 묻지 않는다")
    func noHead() {
        let bench = VoiceBench(connected: false)
        bench.model.start()
        #expect(bench.model.phase == .failed(.startFailed))
        bench.model.update(context: bench.context(head: nil))
        #expect(bench.model.phase == .idle)
        bench.model.start()
        #expect(bench.model.phase == .needsSetup(.headMissing))
        #expect(bench.server.log.isEmpty && bench.engines.isEmpty)
        bench.model.dismiss()
        #expect(bench.model.phase == .idle)
    }

    @Test("시작 전 관문 결과가 화면 상태가 되고 엔진은 만들지 않는다", arguments: [
        (VoiceSessionBlock.unsupported, VoicePhase.needsSetup(.unsupported)), (.signIn, .needsSetup(.signIn)),
        (.notEnabled, .needsSetup(.enable)), (.headMissing, .needsSetup(.headMissing)), (.costProtection, .failed(.costProtection)),
        (.quota, .failed(.quota)), (.failed, .failed(.startFailed)),
    ])
    func blockedBeforeStart(_ block: VoiceSessionBlock, _ expected: VoicePhase) async {
        let bench = VoiceBench()
        bench.server.checkResults = [.failure(block)]
        bench.model.start()
        #expect(bench.model.phase == .connecting)
        #expect(await waitUntil { bench.model.phase == expected })
        #expect(bench.engines.isEmpty && bench.server.createdTitles.isEmpty)
        #expect(bench.server.count("enable") == 0)
        #expect(bench.model.lastEnded == nil)
    }

    @Test("켜기 전에는 읽기만 하고, 켜기를 누르면 켠 뒤 통화를 시작한다")
    func enableThenStart() async {
        let bench = VoiceBench()
        bench.server.checkResults = [.failure(VoiceSessionBlock.notEnabled)]
        bench.model.start()
        #expect(await waitUntil { bench.model.settings?.auth == "api_key" })
        #expect(bench.model.phase == .needsSetup(.enable))
        #expect(bench.server.log == ["check", "settings"])
        bench.model.enable()
        #expect(bench.model.enabling)
        #expect(await waitUntil { bench.engines.count == 1 && bench.engine.ready })
        #expect(!bench.model.enabling && bench.model.settings?.ready == true)
        #expect(bench.server.count("enable") == 1)
    }

    @Test("켜는 사이 안내를 닫으면 마이크를 열지 않는다")
    func dismissWhileEnabling() async {
        let bench = VoiceBench()
        bench.server.checkResults = [.failure(VoiceSessionBlock.notEnabled)]
        bench.model.start()
        #expect(await waitUntil { bench.model.phase == .needsSetup(.enable) })
        bench.model.enable()
        bench.model.dismiss()
        #expect(await waitUntil { !bench.model.enabling })
        #expect(bench.model.phase == .idle && bench.engines.isEmpty && bench.server.count("check") == 1)
    }

    @Test("연결되면 듣는 상태가 되고 통화마다 엔진을 새로 만든다")
    func connects() async {
        let bench = VoiceBench()
        bench.preferences.greeting = false
        await bench.connect()
        #expect(bench.engine.greeting == false)
        #expect(bench.model.topicID == "MARK-topic-1" && bench.model.startedAt == bench.time.date)
        #expect(bench.engine.replies.first == .session(sdp: "v=0\r\nanswer\r\n", protocol: "frameless_bidi"))
        await bench.engine.post(.phase(name: "thinking", deep: true))
        #expect(bench.model.phase == .thinking(deep: true))
        await bench.engine.post(.phase(name: "speaking", deep: false))
        #expect(bench.model.phase == .speaking(deep: false))
        await bench.engine.post(.phase(name: "모르는 것", deep: false))
        #expect(bench.model.phase == .speaking(deep: false))
        bench.model.hangUp()
        await bench.connect()
        #expect(bench.engines.count == 2)
    }

    @Test("마이크를 열지 못하면 이유를 보인다", arguments: [
        (VoiceEngineError.microphoneDenied, VoicePhase.needsSetup(.microphoneDenied)),
        (.microphoneTimeout, .failed(.microphoneTimeout)), (.loadFailed, .failed(.startFailed)),
    ])
    func engineFails(_ error: VoiceEngineError, _ expected: VoicePhase) async {
        let bench = VoiceBench()
        bench.prepareEngine = { $0.startError = error }
        bench.model.start()
        #expect(await waitUntil { bench.model.phase == expected })
        #expect(await waitUntil { bench.engine.stops > 0 })
        #expect(bench.model.lastEnded == nil)
    }

    @Test("엔진이 알린 실패 코드를 화면 상태로 바꾼다", arguments: [
        ("microphone_denied", VoicePhase.needsSetup(.microphoneDenied)), ("microphone_timeout", .failed(.microphoneTimeout)),
        ("connection_lost", .failed(.connectionLost)), ("start_failed", .failed(.startFailed)),
    ])
    func endedBeforeConnect(_ code: String, _ expected: VoicePhase) async {
        let bench = VoiceBench()
        bench.model.start()
        #expect(await waitUntil { bench.engines.count == 1 && bench.engine.ready })
        await bench.engine.post(.ended(reason: .error, code: code))
        #expect(bench.model.phase == expected && bench.model.lastEnded == nil)
        #expect(await waitUntil { !bench.engine.micOpen })
    }

    @Test("여는 도중 끊으면 어느 단계에서든 마이크가 남지 않는다")
    func hangUpWhileStarting() async {
        let checking = VoiceBench()
        let gate = VoiceTestGate()
        checking.server.checkGate = gate
        checking.model.start()
        #expect(await waitUntil { gate.arrivals == 1 })
        checking.model.hangUp()
        #expect(checking.model.phase == .idle)
        gate.open()
        checking.server.checkGate = nil
        await checking.connect()  // 앞 시작은 엔진을 만들지 않았다
        #expect(checking.engines.count == 1)

        let opening = VoiceBench()
        let mic = VoiceTestGate()
        opening.prepareEngine = { $0.startGate = mic }
        opening.model.start()
        #expect(await waitUntil { mic.arrivals == 1 })
        opening.model.hangUp()
        #expect(await waitUntil { opening.engine.stops == 1 })
        mic.open()  // 멈춘 뒤에야 마이크가 열렸다
        #expect(await waitUntil { opening.engine.stops == 2 })
        #expect(!opening.engine.micOpen && opening.model.phase == .idle)
    }

    @Test("여는 도중 헤드가 바뀌면 끝낸다")
    func headChangesWhileStarting() async {
        let bench = VoiceBench()
        let mic = VoiceTestGate()
        bench.prepareEngine = { $0.startGate = mic }
        bench.model.start()
        #expect(await waitUntil { mic.arrivals == 1 })
        bench.model.update(context: bench.context(head: "MARK-other"))
        #expect(bench.model.phase == .idle)
        mic.open()
        #expect(await waitUntil { bench.engine.stops == 2 })
        #expect(!bench.engine.micOpen)
    }

    // MARK: 요금 관문

    @Test("관문이 막으면 엔진에 답이 가지 않고 자동으로 다시 시도하지 않는다", arguments: [
        (VoiceSessionBlock.quota, VoicePhase.failed(.quota), "quota"),
        (.costProtection, .failed(.costProtection), "cost_protection"), (.signIn, .needsSetup(.signIn), "sign_in"),
        (.notEnabled, .needsSetup(.enable), "not_enabled"), (.failed, .failed(.startFailed), "start_failed"),
    ])
    func sessionRefused(_ block: VoiceSessionBlock, _ expected: VoicePhase, _ code: String) async {
        let bench = VoiceBench()
        bench.server.sessionResult = .failure(block)
        bench.model.start()
        #expect(await waitUntil { bench.engines.count == 1 && bench.engine.ready })
        let reply = await bench.engine.post(.session(sdp: "v=0", history: []))
        #expect(reply == .refused(code: code))
        #expect(bench.model.phase == expected)
        #expect(await waitUntil { !bench.engine.micOpen })
        // 웹 보기가 뒤늦게 다시 물어도 서버로 가지 않는다.
        #expect(await bench.engine.post(.session(sdp: "v=0", history: [])) == .refused(code: "ended"))
        await bench.engine.post(.ended(reason: .error, code: code))
        bench.time.advance(3600)
        #expect(bench.model.phase == expected)
        #expect(bench.server.count("session") == 1 && bench.server.count("check") == 1 && bench.engines.count == 1)
    }

    @Test("세션을 여는 사이 끊으면 받은 답을 넘기지 않는다")
    func hangUpDuringSession() async {
        let bench = VoiceBench()
        let gate = VoiceTestGate()
        bench.server.sessionGate = gate
        bench.model.start()
        #expect(await waitUntil { bench.engines.count == 1 && bench.engine.ready })
        let engine = bench.engine
        let asked = Task { await engine.post(.session(sdp: "v=0", history: [])) }
        #expect(await waitUntil { gate.arrivals == 1 })
        bench.model.hangUp()
        gate.open()
        #expect(await asked.value == .refused(code: "ended"))
    }

    // MARK: 음성 주제

    @Test("같은 날에는 주제를 이어 쓰고 최근 글을 넘긴다")
    func reusesTopic() async {
        let bench = VoiceBench()
        await bench.connect()
        #expect(bench.server.createdTitles == ["음성대화 12월 22일"])
        #expect(bench.preferences.lastTopic == .init(serverKey: "MARK-server", topicID: "MARK-topic-1", day: "2026-12-22"))
        #expect(bench.engine.history.isEmpty)
        bench.model.hangUp()
        bench.server.messages = [
            Message(id: "MARK-1", topicID: "MARK-topic-1", seq: 1, authorKind: .user, text: "안녕", state: .completed, createdAt: VoiceBench.ts),
            VoiceBench.reply("MARK-2", delivery: "MARK-d", text: "반가워요", state: .completed),
            VoiceBench.reply("MARK-3", delivery: "MARK-d", text: "쓰다 만 글", state: .cancelled),
        ]
        await bench.connect()
        #expect(bench.server.createdTitles.count == 1)
        #expect(bench.engine.history == [.init(role: .user, text: "안녕"), .init(role: .assistant, text: "반가워요")])
        #expect(bench.server.sessionHistory == bench.engine.history)
    }

    @Test("날짜·서버가 바뀌거나 주제가 보관·삭제되면 새로 만든다")
    func newTopic() async {
        let bench = VoiceBench()
        await bench.connect()
        bench.model.hangUp()
        bench.server.topics["MARK-topic-1"] = VoiceBench.topic("MARK-topic-1", archived: true)
        await bench.connect()
        #expect(bench.model.topicID == "MARK-topic-2")
        bench.model.hangUp()
        bench.server.topics = [:]
        await bench.connect()
        #expect(bench.model.topicID == "MARK-topic-3")
        bench.model.hangUp()
        bench.time.advance(12 * 3600)  // 서울 시각으로 자정을 넘긴다
        await bench.connect()
        #expect(bench.server.createdTitles.last == "음성대화 12월 23일" && bench.preferences.lastTopic?.day == "2026-12-23")
        bench.model.hangUp()
        bench.model.update(context: bench.context(connection: UUID(), key: "MARK-second"))
        await bench.connect()
        #expect(bench.server.createdTitles.count == 5 && bench.preferences.lastTopic?.serverKey == "MARK-second")
    }

    @Test("주제가 있는지 확인하지 못하면 새로 만들지 않는다")
    func topicUnknown() async {
        let bench = VoiceBench()
        await bench.connect()
        bench.model.hangUp()
        bench.server.topicError = Self.offline
        bench.model.start()
        #expect(await waitUntil { bench.model.phase == .failed(.startFailed) })
        #expect(bench.server.createdTitles.count == 1)
    }

    @Test("만든 결과를 모르면 뒤늦은 이벤트의 주제를 다음 통화가 쓴다")
    func lateCreation() async {
        let bench = VoiceBench()
        bench.server.createErrors = [Self.offline]
        bench.model.start()
        #expect(await waitUntil { bench.model.phase == .failed(.startFailed) })
        let late = VoiceBench.topic("MARK-late")
        bench.model.handle(VoiceBench.updated(VoiceBench.topic("MARK-other", title: "다른 제목"), reason: .created))
        #expect(bench.preferences.lastTopic == nil)
        bench.model.handle(VoiceBench.updated(late, reason: .created))
        bench.server.topics["MARK-late"] = late
        await bench.connect()
        #expect(bench.model.topicID == "MARK-late" && bench.server.createdTitles.count == 1)
    }

    @Test("만드는 중에 끊고 다시 걸어도 주제는 하나다")
    func sharedCreation() async {
        let bench = VoiceBench()
        let gate = VoiceTestGate()
        bench.server.createGate = gate
        bench.model.start()
        #expect(await waitUntil { gate.arrivals == 1 })
        bench.model.hangUp()
        bench.model.start()
        #expect(await waitUntil { bench.server.count("check") == 2 })
        gate.open()
        #expect(await waitUntil { bench.engines.count == 1 && bench.engine.ready })
        #expect(bench.server.createdTitles.count == 1 && bench.model.topicID == "MARK-topic-1")
    }

    // MARK: 끊는 조건

    private func expectEnded(_ bench: VoiceBench, _ reason: VoiceEndReason, phase: VoicePhase = .idle) async {
        #expect(bench.model.phase == phase)
        #expect(bench.model.lastEnded?.reason == reason && bench.model.lastEnded?.topicID == "MARK-topic-1")
        #expect(bench.model.startedAt == nil && bench.model.caption == nil && !bench.model.muted)
        #expect(await waitUntil { !bench.engine.micOpen && bench.engine.stops > 0 })
    }

    @Test("끊기와 말로 끊기, 통화 시간")
    func userEnds() async {
        let bench = VoiceBench()
        await bench.connect()
        await bench.engine.post(.caption(.init(role: .user, text: "안녕", final: false)))
        #expect(bench.model.caption?.text == "안녕")
        bench.time.advance(12)
        bench.model.hangUp()
        await expectEnded(bench, .user)
        #expect(bench.model.lastEnded?.duration == 12 && bench.model.lastEnded?.endedAt == bench.time.date)
        #expect(bench.engine.commands.last == .end)
        await bench.connect()
        await bench.engine.post(.ended(reason: .voice, code: nil))
        await expectEnded(bench, .spoken)
    }

    @Test("화면 잠금")
    func screenLock() async {
        let bench = VoiceBench()
        await bench.connect()
        bench.lock.post(name: VoiceSystemWatch.screenLocked, object: nil)
        await expectEnded(bench, .screenLocked)
    }

    @Test("잠자기")
    func sleep() async {
        let bench = VoiceBench()
        await bench.connect()
        bench.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        await expectEnded(bench, .sleep)
    }

    @Test("앱 종료는 함수가 돌아오기 전에 엔진에 끝내라고 알린다")
    func appQuit() async {
        let bench = VoiceBench()
        await bench.connect()
        bench.model.shutDown()
        #expect(bench.engine.commands.last == .end)
        await expectEnded(bench, .appQuit)
    }

    @Test("서버 전환")
    func serverChange() async {
        let bench = VoiceBench()
        await bench.connect()
        bench.model.update(context: bench.context(connection: UUID(), key: "MARK-second"))
        await expectEnded(bench, .serverChanged)
        var opened: [String] = []
        bench.model.onOpenTopic = { opened.append($0) }
        bench.model.openTopic()
        #expect(opened.isEmpty)  // 다른 서버의 주제는 열지 않는다
    }

    @Test("헤드 변경과 헤드 해제")
    func headChange() async {
        for head in ["MARK-other", nil] {
            let bench = VoiceBench()
            await bench.connect()
            bench.model.update(context: bench.context(head: head))
            await expectEnded(bench, .headChanged)
        }
    }

    @Test("터미널 닫기는 이어가기 설정을 따른다")
    func terminalClosed() async {
        let bench = VoiceBench()
        await bench.connect()
        bench.model.terminalClosed()
        #expect(bench.model.phase == .listening)
        bench.preferences.keepsWhenClosed = false
        bench.model.terminalClosed()
        await expectEnded(bench, .terminalClosed)
    }

    @Test("음성대화 끄기")
    func turnedOff() async {
        let bench = VoiceBench()
        await bench.connect()
        bench.model.voiceTurnedOff()
        await expectEnded(bench, .turnedOff)
        #expect(bench.model.settings == nil)
    }

    @Test("연결된 뒤 끊기면 이유가 남고 스스로 다시 걸지 않는다")
    func connectionLost() async {
        let bench = VoiceBench()
        await bench.connect()
        await bench.engine.post(.ended(reason: .error, code: "connection_lost"))
        await expectEnded(bench, .connectionLost, phase: .failed(.connectionLost))
        bench.time.advance(600)
        #expect(bench.engines.count == 1)
        await bench.connect()
        #expect(bench.engines.count == 2)
    }

    @Test("같은 서버에 다시 연결되면 통화를 이어 새 연결로 보낸다")
    func reconnect() async {
        let bench = VoiceBench()
        await bench.connect()
        bench.model.update(context: nil)
        #expect(await waitUntil { bench.time.isSleeping(atLeast: VoiceCallModel.offlineLimit) })
        let second = FakeVoiceServer()
        second.topics["MARK-topic-1"] = VoiceBench.topic("MARK-topic-1")
        bench.model.update(context: bench.context(connection: UUID(), server: second))
        #expect(await waitUntil { second.count("messages") == 1 && second.count("topic") == 1 })
        #expect(bench.model.phase == .listening && bench.engine.micOpen)
        await bench.delegate()
        #expect(second.sent.count == 1 && bench.server.sent.isEmpty)
    }

    @Test("서버 연결이 오래 돌아오지 않으면 끊는다")
    func offlineTooLong() async {
        let bench = VoiceBench()
        await bench.connect()
        bench.model.update(context: nil)
        #expect(await waitUntil { bench.time.isSleeping(atLeast: VoiceCallModel.offlineLimit) })
        bench.time.advance(VoiceCallModel.offlineLimit)
        #expect(await waitUntil { bench.model.phase == .failed(.connectionLost) })
        await expectEnded(bench, .connectionLost, phase: .failed(.connectionLost))
    }

    // MARK: 자동 끊기

    @Test("설정한 시간 동안 조용하면 끊고, 말하면 다시 센다")
    func idle() async {
        let bench = VoiceBench()
        bench.preferences.idleMinutes = 1
        await bench.connect()
        #expect(await waitUntil { bench.time.isSleeping(atLeast: 60) })
        bench.time.advance(40)
        await bench.engine.post(.caption(.init(role: .user, text: "음", final: true)))
        bench.time.advance(20)  // 처음 센 60초가 지났지만 말한 지는 20초다
        #expect(await waitUntil { bench.time.isSleeping(atLeast: 40) })
        #expect(bench.model.phase == .listening)
        bench.time.advance(40)
        #expect(await waitUntil { bench.model.phase == .idle })
        await expectEnded(bench, .idle)
    }

    @Test("헤드가 일하거나 허락을 기다리는 동안은 끊지 않는다")
    func idleWhileBusy() async {
        let bench = VoiceBench()
        bench.preferences.idleMinutes = 1
        await bench.connect()
        #expect(await waitUntil { bench.time.isSleeping(atLeast: 60) })
        await bench.delegate()
        for _ in 0..<3 {
            bench.time.advance(60)
            #expect(await waitUntil { bench.time.isSleeping(atLeast: 60) })
        }
        #expect(bench.model.phase == .listening)
        bench.model.handle(VoiceBench.approval("MARK-ap"))
        bench.model.handle(VoiceBench.completed("MARK-m", delivery: "MARK-dlv-1", text: "끝"))
        for _ in 0..<3 {
            bench.time.advance(60)
            #expect(await waitUntil { bench.time.isSleeping(atLeast: 60) })
        }
        #expect(bench.model.phase == .asking)
        bench.model.handle(VoiceBench.approved("MARK-ap"))
        #expect(bench.model.phase == .listening)
        bench.time.advance(60)
        #expect(await waitUntil { bench.model.phase == .idle })
        #expect(bench.model.lastEnded?.reason == .idle)
    }

    @Test("엔진이 끝내 연결되지 않으면 실패로 닫는다")
    func neverConnects() async {
        let bench = VoiceBench()
        bench.model.start()
        #expect(await waitUntil { bench.time.isSleeping(atLeast: VoiceCallModel.connectLimit) })
        bench.time.advance(VoiceCallModel.connectLimit)
        #expect(await waitUntil { bench.model.phase == .failed(.startFailed) })
        #expect(await waitUntil { !bench.engine.micOpen })
        #expect(bench.model.lastEnded == nil)
    }

    // MARK: 버튼

    @Test("음소거는 엔진이 확인한 뒤에 표시하고, 여는 중에 누른 것은 열린 뒤 보낸다")
    func controls() async {
        let bench = VoiceBench()
        let mic = VoiceTestGate()
        bench.prepareEngine = { $0.startGate = mic }
        bench.model.start()
        #expect(await waitUntil { mic.arrivals == 1 })
        bench.model.toggleMute()
        bench.model.toggleDeepNext()
        #expect(bench.engine.commands.isEmpty && !bench.model.muted && bench.model.deepNext)
        mic.open()
        #expect(await waitUntil { bench.engine.commands == [.mute(true), .deepNext(true)] })
        await bench.engine.post(.muted(true))
        #expect(bench.model.muted)
        bench.model.toggleMute()
        bench.model.stopSpeaking()
        bench.model.cancelTurn()
        #expect(bench.engine.commands.suffix(3) == [.mute(false), .stopSpeaking, .cancelTurn])
        await bench.engine.post(.phase(name: "listening", deep: false))
        await bench.delegate(route: .fast)
        #expect(bench.model.deepNext)
        await bench.delegate(route: .deep)
        #expect(!bench.model.deepNext && bench.server.sent.map(\.voice.route) == [.fast, .deep])
        var opened: [String] = []
        bench.model.onOpenTopic = { opened.append($0) }
        bench.model.openTopic()
        #expect(opened == ["MARK-topic-1"])
    }
}
