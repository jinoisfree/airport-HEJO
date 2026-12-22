// 통화 엔진 시험의 공용 도구: 시험용 통화 문서, 가짜 마이크, 받은 메시지 기록.
// WebKit 비공개 설정(가짜 장치, 프로세스 번호)은 이 시험 코드에만 둔다.
import AppKit
import HejoCore
import WebKit
@testable import HejoApp

@MainActor
enum VoiceTestPage {
    static let html = #"<!doctype html><meta charset="utf-8"><script type="module" src="bridge.js"></script>"#

    /// 받은 명령을 `seen`에 모으고, `end`를 받으면 `ended`로 답하는 가장 작은 문서.
    static let plain = """
    globalThis.post = message => window.webkit.messageHandlers.hejoVoice.postMessage(message)
    globalThis.seen = []
    globalThis.hejoVoice = { receive(message) {
      seen.push(message)
      if (message.type === 'end') post({ type: 'ended', reason: 'user' })
    } }
    """

    /// `end`에 답하지 않고 마이크도 놓지 않는 문서.
    static let deaf = """
    globalThis.seen = []
    globalThis.hejoVoice = { receive(message) {
      seen.push(message)
      if (message.type !== 'start') return
      navigator.mediaDevices.getUserMedia({ audio: true }).then(mic => { globalThis.mic = mic })
    } }
    """

    /// 제품이 쓰는 Hermes 통화 코드(`voice-live.js`)를 그대로 돌린다. 상대는 같은 문서의 루프백 연결 `answerAsPeer`가 맡는다.
    static let live = """
    import { VoiceLiveSession } from './hermes/voice-live.js'
    import { setSessionOpener } from './shim/client.js'
    globalThis.post = message => window.webkit.messageHandlers.hejoVoice.postMessage(message)
    globalThis.report = { violations: [], heard: [] }
    document.addEventListener('securitypolicyviolation', event => report.violations.push(event.effectiveDirective + ' ' + event.blockedURI))
    let history = []
    setSessionOpener(request => post({ type: 'session', sdp: request.sdp, history }))
    const session = globalThis.session = new VoiceLiveSession({
      onAuthFallback() {}, onDelegation() {}, onError() {},
      onMicStream(stream) { globalThis.mic = stream },
      onSpeakingChange(speaking) { if (speaking) report.voiceHeard = true },
      onTranscript() {},
      onClosed(reason) { post({ type: 'ended', reason: reason === 'close_requested' ? 'user' : 'error', ...(reason === 'close_requested' ? {} : { code: 'connection_lost' }) }) }
    })
    const level = stream => {
      const context = new AudioContext(), analyser = context.createAnalyser()
      context.resume()
      context.createMediaStreamSource(stream).connect(analyser)
      const samples = new Uint8Array(analyser.fftSize)
      return () => { analyser.getByteTimeDomainData(samples); return Math.max(...samples.map(value => Math.abs(value - 128))) }
    }
    globalThis.answerAsPeer = async sdp => {
      const peer = globalThis.peer = new RTCPeerConnection()
      peer.addEventListener('track', event => { globalThis.micLevel = level(new MediaStream([event.track])) })
      peer.addEventListener('datachannel', event => {
        event.channel.addEventListener('message', message => {
          const frame = JSON.parse(message.data)
          report.heard.push(frame.type)
          if (frame.type === 'session.close') event.channel.send(JSON.stringify({ type: 'session.closed' }))
        })
        const hello = () => event.channel.send(JSON.stringify({ type: 'session.started', session: { id: 's1' } }))
        event.channel.readyState === 'open' ? hello() : event.channel.addEventListener('open', hello)
      })
      await peer.setRemoteDescription({ type: 'offer', sdp })
      const context = new AudioContext(), tone = context.createOscillator(), out = context.createMediaStreamDestination()
      context.resume()
      tone.connect(out)
      tone.start()
      out.stream.getTracks().forEach(track => peer.addTrack(track, out.stream))
      await peer.setLocalDescription(await peer.createAnswer())
      if (peer.iceGatheringState !== 'complete') await new Promise(done => {
        peer.addEventListener('icegatheringstatechange', () => { if (peer.iceGatheringState === 'complete') done() })
      })
      return peer.localDescription.sdp
    }
    globalThis.hejoVoice = { receive(message) {
      if (message.type === 'start') {
        history = message.history
        session.start([]).catch(error => { report.error = String(error) })
      }
      if (message.type === 'mute') { session.setMuted(message.on); post({ type: 'muted', on: message.on }) }
      if (message.type === 'end') session.close()
    } }
    """

    /// `bridge.js` 자리에 시험 스크립트를 넣는다. 나머지 파일은 제품 리소스에서 읽는다.
    static func files(_ script: String?, html: String? = html) -> VoicePageFiles {
        VoicePageFiles { path in
            switch path {
            case "call.html": html.map { Data($0.utf8) }
            case "bridge.js": script.map { Data($0.utf8) }
            default: VoicePageFiles.bundled.read(path)
            }
        }
    }
}

@MainActor
enum VoiceTestEngine {
    /// 부하가 걸린 전체 시험에서도 흔들리지 않게 넉넉히 둔다. 제한 자체를 보는 시험만 짧게 준다.
    static let patient = WebVoiceEngine.Limits(ready: .seconds(40), microphone: .seconds(40), end: .seconds(20), release: .seconds(20))
    static let allowed = VoiceMicrophoneAccess(status: { .authorized }, request: { false })

    static func make(
        _ script: String?, html: String? = VoiceTestPage.html, limits: WebVoiceEngine.Limits = patient,
        access: VoiceMicrophoneAccess = allowed, makePanel: @escaping (NSView) -> VoiceEnginePanel = { ShownPanel(content: $0) }
    ) -> WebVoiceEngine {
        WebVoiceEngine(
            access: access, files: VoiceTestPage.files(script, html: html), limits: limits, makePanel: makePanel, configure: useMockDevices)
    }

    /// 실제 마이크와 권한 창 대신 WebKit의 가짜 장치를 쓴다(비공개, 시험 전용).
    static func useMockDevices(_ configuration: WKWebViewConfiguration) {
        for name in ["_setMockCaptureDevicesEnabled:", "_setMediaDevicesEnabled:"] {
            let selector = NSSelectorFromString(name)
            precondition(configuration.preferences.responds(to: selector), "이 macOS의 WebKit에 \(name)이 없다")
            typealias Setter = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
            unsafeBitCast(configuration.preferences.method(for: selector), to: Setter.self)(configuration.preferences, selector, true)
        }
    }

    /// 웹 콘텐츠 프로세스 번호(비공개, 시험 전용).
    static func processID(_ web: WKWebView) -> pid_t {
        let selector = NSSelectorFromString("_webProcessIdentifier")
        precondition(web.responds(to: selector))
        typealias Getter = @convention(c) (AnyObject, Selector) -> pid_t
        return unsafeBitCast(web.method(for: selector), to: Getter.self)(web, selector)
    }
}

/// 시험 프로세스는 `NSApp.run()`을 돌리지 않아 창이 가려지지 않았다는 소식이 오지 않는다. 화면에 띄운 동안 보인다고 답한다.
/// 시험에서 `nextEvent`로 소식을 직접 꺼내면 안 된다. 바깥 실행 고리가 멈춰 시험 전체가 종료 코드 0으로 끝난다.
final class ShownPanel: VoiceEnginePanel {
    override var occlusionState: NSWindow.OcclusionState { isVisible ? .visible : [] }
}

/// 엔진이 앱에 넘긴 메시지와 앱의 답.
@MainActor
final class VoiceMessageLog {
    private(set) var all: [VoiceEngineMessage] = []
    var answer: (VoiceEngineMessage) async -> VoiceEngineReply = { _ in .none }

    init(_ engine: WebVoiceEngine) {
        engine.onMessage = { [weak self] message in
            self?.all.append(message)
            return await self?.answer(message) ?? .none
        }
    }

    var ends: [VoiceEngineMessage] { all.filter { if case .ended = $0 { true } else { false } } }
}

@MainActor
extension WKWebView {
    /// 페이지의 값 하나를 읽는다. 부르다 실패하면 `nil`.
    func value(_ script: String, _ arguments: [String: Any] = [:]) async -> Any? {
        await withCheckedContinuation { (done: CheckedContinuation<UncheckedValue, Never>) in
            callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { done.resume(returning: UncheckedValue(value: try? $0.get())) }
        }.value
    }

    /// 페이지의 조건이 참이 될 때까지 기다린다.
    func reaches(_ condition: String, timeout: Duration = .seconds(40)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while await value("return Boolean(\(condition))") as? Bool != true {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}

private struct UncheckedValue: @unchecked Sendable { var value: Any? }
