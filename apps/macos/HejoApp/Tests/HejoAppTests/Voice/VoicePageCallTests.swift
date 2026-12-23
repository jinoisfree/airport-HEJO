// 제품이 싣는 통화 문서(call.html·bridge.js·controller.js·korean.js·Hermes 통화 코드)를 실제 웹 보기에서 처음부터 끝까지 돌린다.
// 상대는 같은 문서 안의 루프백 연결이고 마이크는 WebKit의 가짜 장치다. 외부 연결과 실제 마이크를 쓰지 않는다.
import HejoCore
import Testing
import WebKit

@testable import HejoApp

// WebKit은 한 번에 한 페이지만 마이크를 쥐게 한다. 엔진 시험과 겹치지 않게 같은 묶음에서 차례로 돈다.
extension WebVoiceEngineTests {
    /// ChatGPT 계정 통화의 상대. 말한 글과 넘기기를 보내고, 앱이 보낸 줄을 모은다.
    private static let peer = """
    globalThis.heard = []
    globalThis.toPage = []
    let clock = 1000
    globalThis.say = (text, role = 'input') => {
      channel.send(JSON.stringify({ type: role + '_transcript.added', item: { text }, start_ms: clock, end_ms: clock + 400 }))
      clock += 500
    }
    globalThis.handOff = id => channel.send(JSON.stringify({ type: 'delegation.created', item: { type: 'delegation', target: 'client', id } }))
    globalThis.spoken = () => heard.filter(frame => frame.channel === 'speakable').map(frame => frame.content.map(part => part.text).join('')).join('\\n')
    const app = globalThis.hejoVoice
    globalThis.hejoVoice = { receive(message) { toPage.push(message); app.receive(message) } }
    globalThis.answerAsPeer = async sdp => {
      const peer = globalThis.peer = new RTCPeerConnection()
      peer.addEventListener('track', event => { globalThis.micTrack = event.track })
      peer.addEventListener('datachannel', event => {
        const channel = globalThis.channel = event.channel
        channel.addEventListener('message', message => {
          const frame = JSON.parse(message.data)
          heard.push(frame)
          if (frame.type === 'session.close') channel.send(JSON.stringify({ type: 'session.closed' }))
        })
        const hello = () => channel.send(JSON.stringify({ type: 'session.started', session: { id: 's1' } }))
        channel.readyState === 'open' ? hello() : channel.addEventListener('open', hello)
      })
      await peer.setRemoteDescription({ type: 'offer', sdp })
      const out = new AudioContext().createMediaStreamDestination()
      out.stream.getTracks().forEach(track => peer.addTrack(track, out.stream))
      await peer.setLocalDescription(await peer.createAnswer())
      if (peer.iceGatheringState !== 'complete') await new Promise(done => {
        peer.addEventListener('icegatheringstatechange', () => { if (peer.iceGatheringState === 'complete') done() })
      })
      return peer.localDescription.sdp
    }
    """

    @Test("말하면 빠른 답을 읽고, 고급을 청하면 그 한 번만 고급이며, 끊으라고 말하면 마이크를 놓는다",
          .enabled(if: hasScreen, "켜진 화면이 없다"))
    func wholeCall() async throws {
        let server = FakeVoiceServer()
        let preferences = VoicePreferences(defaults: UserDefaults(suiteName: TestDefaults.name("voice-page"))!)
        preferences.greeting = true
        var engine: WebVoiceEngine?
        let model = VoiceCallModel(
            preferences: preferences,
            makeEngine: {
                let made = WebVoiceEngine(
                    access: VoiceTestEngine.allowed, limits: VoiceTestEngine.patient, makePanel: { ShownPanel(content: $0) },
                    configure: VoiceTestEngine.useMockDevices)
                engine = made
                return made
            },
            workspaceCenter: NotificationCenter(), lockCenter: NotificationCenter())
        server.answerSession = { sdp in
            let web = try #require(engine?.webView)
            _ = await web.value(Self.peer)
            let answer = try #require(await web.value("return await answerAsPeer(sdp)", ["sdp": sdp]) as? String)
            return VoiceSessionAnswer(sdp: answer, protocol: "frameless_bidi")
        }
        model.update(context: VoiceCallContext(
            connectionID: UUID(), serverKey: "MARK-server", head: VoiceBench.head, projectID: VoiceBench.project, server: server))

        model.start()
        try #require(await waitUntil(timeout: .seconds(60)) { model.phase == .listening })
        let web = try #require(engine?.webView)
        try #require(await web.reaches("spoken().length > 0"), "연결되면 인사한다")

        // 빠른 답
        _ = await web.value("say('오늘 일정 알려줘'); handOff('d1')")
        try #require(await waitUntil(timeout: .seconds(40)) { server.sent.count == 1 })
        #expect(server.sent.first?.voice.route == .fast && server.sent.first?.text.contains("오늘 일정 알려줘") == true)
        model.handle(VoiceBench.began("MARK-m1", delivery: "MARK-dlv-1"))
        model.handle(VoiceBench.completed("MARK-m1", delivery: "MARK-dlv-1", text: "오늘은 회의가 두 건 있어요."))
        try #require(await web.reaches("spoken().includes('회의가 두 건')"))

        // 고급은 청한 그 한 번만
        _ = await web.value("say('오늘은 회의가 두 건 있어요.', 'output')")
        try await Task.sleep(for: .seconds(2))
        _ = await web.value("say('고급 모델로 이번 주 계획을 분석해줘'); handOff('d2')")
        try #require(await waitUntil(timeout: .seconds(40)) { server.sent.count == 2 })
        #expect(server.sent.last?.voice.route == .deep)
        try #require(await waitUntil(timeout: .seconds(40)) { model.phase == .thinking(deep: true) })
        model.handle(VoiceBench.began("MARK-m2", delivery: "MARK-dlv-2"))
        model.handle(VoiceBench.completed("MARK-m2", delivery: "MARK-dlv-2", text: "이번 주는 수요일이 가장 비어 있어요."))
        try #require(await web.reaches("spoken().includes('수요일이 가장')"))
        _ = await web.value("say('이번 주는 수요일이 가장 비어 있어요.', 'output')")
        try await Task.sleep(for: .seconds(2))
        _ = await web.value("say('그럼 수요일 날씨는 어때'); handOff('d3')")
        try #require(await waitUntil(timeout: .seconds(40)) { server.sent.count == 3 })
        #expect(server.sent.last?.voice.route == .fast)

        // 서버의 번호와 이름은 웹 보기로 가지 않는다.
        let commands = try #require(await web.value("return JSON.stringify([toPage, heard])") as? String)
        #expect(!commands.contains("MARK"))

        // 음소거는 실제 마이크 트랙에 닿는다.
        model.toggleMute()
        try #require(await waitUntil(timeout: .seconds(40)) { model.muted })
        #expect(web.microphoneCaptureState != .none)
        model.toggleMute()
        try #require(await waitUntil(timeout: .seconds(40)) { !model.muted })

        _ = await web.value("say('이제 전화 끊어줘'); handOff('d4')")
        try #require(await waitUntil(timeout: .seconds(40)) { model.phase == .idle && engine?.webView == nil })
        #expect(model.lastEnded?.reason == .spoken)
        try #require(await waitUntil(timeout: .seconds(40)) { web.microphoneCaptureState == .none })
        #expect(server.sent.count == 3, "끊으라는 말은 헤드에게 보내지 않는다")
    }
}
