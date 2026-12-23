// 통화 엔진을 실제 WKWebView와 WebKit의 가짜 마이크로 돌린다(T-05). 실제 마이크·권한 창·외부 연결은 쓰지 않는다.
// 화면이 없으면 마이크가 열릴 수 없어 모두 건너뛰고, 건너뛴 시험이 결과에 하나씩 남는다.
import AppKit
import HejoCore
import Network
import Testing
import WebKit
@testable import HejoApp

@Suite("통화 엔진(실제 웹 보기)", .serialized, .oneWindow) @MainActor
struct WebVoiceEngineTests {
    /// 켜진 화면이 있고 잠겨 있지 않은가.
    nonisolated static let hasScreen = CGDisplayIsActive(CGMainDisplayID()) != 0
        && (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true

    // MARK: 연결

    // 규칙: 제품의 통화 코드가 이 웹 보기 안에서 마이크·WebRTC·소리 재생까지 연결되고, 끊으면 마이크와 패널을 모두 놓는다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func connectsAndReleases() async throws {
        let engine = VoiceTestEngine.make(VoiceTestPage.live)
        let log = VoiceMessageLog(engine)
        log.answer = { [weak engine] message in
            guard case .session(let sdp, _) = message,
                  let answer = await engine?.webView?.value("return await answerAsPeer(sdp)", ["sdp": sdp]) as? String else { return .none }
            return .session(sdp: answer, protocol: "frameless_bidi")
        }
        engine.send(.mute(false))
        let history = [VoiceHistoryItem(role: .user, text: "어제 일정"), VoiceHistoryItem(role: .assistant, text: "두 건이에요")]
        try await engine.start(greeting: true, history: history)
        let web = try #require(engine.webView), panel = try #require(engine.panel)

        #expect(panel.isShowing && !panel.isKeyWindow)
        #expect(!web.configuration.websiteDataStore.isPersistent)
        #expect(web.configuration.preferences.inactiveSchedulingPolicy == .none)
        #expect(!web.isInspectable)

        #expect(await web.reaches("session.connected || report.error"))
        #expect(await web.value("return report.error ?? ''") as? String == "")
        #expect(web.microphoneCaptureState == .active)
        // 시작 전에 보낸 명령도 버리지 않고 이어 보낸다.
        #expect(await waitUntil { log.all.contains(.muted(false)) })
        guard case .session(let sdp, let sent)? = log.all.first(where: { if case .session = $0 { true } else { false } }) else {
            Issue.record("세션 요청이 없다"); return
        }
        #expect(sdp.hasSuffix("\r\n") && sent == history)

        // 내 소리가 상대에게, 상대의 소리가 나에게 들린다.
        #expect(await web.reaches("micLevel && micLevel() > 2"))
        #expect(await web.reaches("report.voiceHeard && !session.audio.paused"))
        #expect(await web.value("return report.violations.join()") as? String == "")

        engine.send(.mute(true))
        #expect(await waitUntil { log.all.contains(.muted(true)) })
        #expect(await web.reaches("mic.getTracks().every(track => !track.enabled) && report.heard.includes('input_audio.pause')"))

        await engine.stop()
        #expect(web.microphoneCaptureState == .none)
        #expect(engine.webView == nil && engine.panel == nil && !panel.isVisible)
        #expect(await web.reaches("mic.getTracks().every(track => track.readyState === 'ended') && report.heard.includes('session.close')"))
        // `stop()`을 부른 쪽은 이미 끝을 안다. 페이지의 `ended`를 다시 알리지 않는다.
        #expect(log.ends.isEmpty)
    }

    // MARK: 가두기

    // 규칙: CSP가 외부 요청·외부 스크립트·인라인 스크립트·프레임·그림을 막고, 로컬 서버에 아무 연결도 오지 않는다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func policyBlocksTheOutside() async throws {
        let server = try await LoopbackCounter.start()
        defer { server.cancel() }
        // 서버가 연결을 센다는 것부터 확인한다.
        _ = try? await URLSession.shared.data(from: server.url)
        #expect(await waitUntil { server.connections > 0 })
        let before = server.connections

        let engine = VoiceTestEngine.make(VoiceTestPage.plain)
        try await engine.start(greeting: false, history: [])
        let web = try #require(engine.webView)
        _ = await web.value("""
        globalThis.blocked = []
        document.addEventListener('securitypolicyviolation', event => blocked.push(event.effectiveDirective))
        const add = (name, fields) => document.documentElement.append(Object.assign(document.createElement(name), fields))
        fetch(outside).catch(() => { globalThis.fetchFailed = true })
        import(outside + 'x.js').catch(() => { globalThis.importFailed = true })
        add('script', { src: outside + 'y.js' })
        add('script', { textContent: 'globalThis.inlineRan = true' })
        add('img', { src: outside + 'z.png' })
        add('iframe', { src: outside })
        try { new WebSocket(outside.replace('http', 'ws')) } catch {}
        """, ["outside": server.url.absoluteString])
        #expect(await web.reaches("fetchFailed && importFailed"))
        for directive in ["connect-src", "script-src", "img-src", "frame-src"] {
            #expect(await web.reaches("blocked.some(name => name.startsWith('\(directive)'))"), "\(directive)")
        }
        #expect(await web.value("return globalThis.inlineRan === undefined") as? Bool == true)
        #expect(server.connections == before)
        // 스킴 안에서도 목록 밖의 파일은 없다.
        #expect(await web.value("try { await import('hejo-voice://app/hermes/missing.js'); return 'read' } catch { return 'refused' }") as? String == "refused")
        #expect(await web.value("try { await import('hejo-voice://other/hermes/live-pcm.js'); return 'read' } catch { return 'refused' }") as? String == "refused")
        #expect(await web.value("try { await import('hejo-voice://app/hermes/live-pcm.js'); return 'read' } catch { return 'refused' }") as? String == "read")
        await engine.stop()
    }

    // 규칙: 다른 주소 이동·새로 고침·새 창·내려받기·대화상자·카메라를 거절하고 문서는 그대로 남는다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func pageCannotLeaveOrAskForMore() async throws {
        let engine = VoiceTestEngine.make(VoiceTestPage.plain)
        let log = VoiceMessageLog(engine)
        try await engine.start(greeting: false, history: [])
        let web = try #require(engine.webView)
        _ = await web.value("globalThis.mark = 'same'")
        for script in [
            "location.href = 'https://example.com/'", "location.href = 'about:blank'", "location.href = 'hejo-voice://app/bridge.js'", "location.reload()",
            "const link = Object.assign(document.createElement('a'), { href: 'hejo-voice://app/bridge.js', download: 'x.js' }); document.documentElement.append(link); link.click()",
        ] {
            _ = await web.value(script)
            // 이동 판정이 앱을 다녀올 틈을 준다: 메시지 왕복 한 번 뒤에도 같은 문서여야 한다.
            _ = await web.value("await post({ type: 'muted', on: true })")
            #expect(await web.reaches("globalThis.mark === 'same'", timeout: .seconds(5)), "\(script)")
        }
        #expect(web.url == VoicePage.document)
        #expect(await web.value("return window.open('hejo-voice://app/call.html') === null") as? Bool == true)
        #expect(await web.value("return confirm('?')") as? Bool == false)
        #expect(await web.value("return prompt('?') === null") as? Bool == true)
        for request in ["{ video: true }", "{ audio: true, video: true }"] {
            let name = await web.value("try { await navigator.mediaDevices.getUserMedia(\(request)); return 'opened' } catch (error) { return error.name }")
            #expect(name as? String == "NotAllowedError", "\(request)")
        }
        #expect(web.cameraCaptureState == .none)
        #expect(log.ends.isEmpty)
        await engine.stop()
    }

    // 규칙: 모르는 메시지는 앱에 닿지 않고 안전한 답을 받는다. 끝은 한 번만 전하고 그 뒤에는 모두 놓는다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func strangeMessagesGetSafeAnswers() async throws {
        let engine = VoiceTestEngine.make(VoiceTestPage.plain)
        let log = VoiceMessageLog(engine)
        log.answer = { message in if case .delegate = message { .turn(id: "t1") } else { .none } }
        try await engine.start(greeting: false, history: [])
        let web = try #require(engine.webView)
        let answers = await web.value("""
        const all = []
        for (const message of [{ type: 'open' }, 'text', null, { type: 'session', sdp: 1 }, { type: 'delegate' }, { type: 'phase', name: 'listening', deep: 1 },
          { type: 'delegate', prompt: '가', context: '', route: 'fast', action: 'new' }]) all.push(await post(message))
        return JSON.stringify(all)
        """)
        let expected = #"[{},{},{},{"code":"start_failed","ok":false},{"error":"invalid_request"},{},{"turnId":"t1"}]"#
        let sorted = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: Data((answers as? String ?? "[]").utf8)), options: .sortedKeys)
        #expect(String(decoding: sorted, as: UTF8.self) == expected)
        #expect(log.all.count == 1)

        _ = await web.value("post({ type: 'ended', reason: 'voice' }); post({ type: 'ended', reason: 'user' }); post({ type: 'muted', on: true })")
        #expect(await waitUntil { engine.webView == nil && log.ends.count == 1 })
        await engine.stop()
        #expect(log.all.count == 2 && log.ends == [.ended(reason: .voice, code: nil)])
    }

    // 규칙: 다른 출처의 문서와 하위 프레임에서 온 메시지는 읽지 않는다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func foreignFramesAreRejected() async throws {
        let engine = VoiceTestEngine.make(nil), pageGuard = VoicePageGuard()
        let log = VoiceMessageLog(engine)
        pageGuard.engine = engine
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(OpenFrames(), forURLScheme: VoicePage.scheme)
        configuration.userContentController.addScriptMessageHandler(pageGuard, contentWorld: .page, name: VoicePageGuard.messageName)
        let web = WKWebView(frame: .zero, configuration: configuration)
        let post = "window.webkit.messageHandlers.hejoVoice.postMessage({ type: 'muted', on: true }).then(() => 'read', error => 'refused')"

        web.loadHTMLString("<!doctype html><p>", baseURL: URL(string: "https://example.com/"))
        #expect(await web.reaches("location.host === 'example.com'"))
        #expect(await web.value("return await " + post) as? String == "refused")

        web.load(URLRequest(url: VoicePage.document))
        #expect(await web.reaches("globalThis.child"))
        #expect(await web.value("return child") as? String == "refused")
        #expect(log.all.isEmpty)
        // 같은 문서의 주 프레임이면 읽는다(거절이 다른 이유 때문이 아님을 확인).
        #expect(await web.value("return await " + post) as? String == "read")
        #expect(log.all == [.muted(true)])
    }

    // MARK: 시작 실패

    // 규칙: 마이크가 거부되면 웹 보기를 만들지 않는다.
    @Test func deniedMicrophoneOpensNothing() async {
        let engine = VoiceTestEngine.make(VoiceTestPage.plain, access: VoiceMicrophoneAccess(status: { .denied }, request: { true }))
        await #expect(throws: VoiceEngineError.microphoneDenied) { try await engine.start(greeting: false, history: []) }
        #expect(engine.webView == nil && engine.panel == nil)
    }

    // 규칙: 패널이 보이지 않으면 마이크를 열러 가지 않고 정해진 시간 뒤 끝낸다.
    @Test func hiddenPanelTimesOut() async {
        var limits = VoiceTestEngine.patient
        limits.ready = .milliseconds(300)
        var panel: VoiceEnginePanel?
        let engine = VoiceTestEngine.make(VoiceTestPage.plain, limits: limits, makePanel: {
            let made = ShownPanel(content: $0, screenFrames: { [] })
            panel = made
            return made
        })
        await #expect(throws: VoiceEngineError.microphoneTimeout) { try await engine.start(greeting: false, history: []) }
        #expect(engine.webView == nil && engine.panel == nil && panel?.isVisible == false)
    }

    // 규칙: 문서가 없거나 `receive`가 생기지 않으면 정해진 시간 안에 실패로 끝내고 모두 놓는다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func brokenPageFailsToLoad() async {
        #expect(WebVoiceEngine.Limits().ready == .seconds(5) && WebVoiceEngine.Limits().microphone == .seconds(5))
        let missing = VoiceTestEngine.make(nil, html: nil)
        await #expect(throws: VoiceEngineError.loadFailed) { try await missing.start(greeting: false, history: []) }
        #expect(missing.webView == nil && missing.panel == nil)

        var limits = VoiceTestEngine.patient
        limits.ready = .seconds(2)
        let silent = VoiceTestEngine.make("globalThis.other = 1", limits: limits)
        let log = VoiceMessageLog(silent)
        await #expect(throws: VoiceEngineError.loadFailed) { try await silent.start(greeting: false, history: []) }
        #expect(silent.webView == nil && silent.panel == nil && log.all.isEmpty)
    }

    // 규칙: `start` 뒤 마이크가 제한 시간 안에 열리지 않으면 한 번 알리고 모두 놓는다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func unopenedMicrophoneEndsTheCall() async throws {
        var limits = VoiceTestEngine.patient
        limits.microphone = .milliseconds(200)
        let engine = VoiceTestEngine.make(VoiceTestPage.plain, limits: limits)
        let log = VoiceMessageLog(engine)
        try await engine.start(greeting: false, history: [])
        #expect(await waitUntil { engine.webView == nil && !log.all.isEmpty })
        await engine.stop()
        #expect(engine.panel == nil && log.all == [.ended(reason: .error, code: "microphone_timeout")])
    }

    // MARK: 끝

    // 규칙: 페이지가 `end`에 답하지 않아도 정해진 시간 뒤 마이크를 닫는다. 동시에 여러 번 불러도 된다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func stopsAnUnresponsivePage() async throws {
        var limits = VoiceTestEngine.patient
        limits.end = .milliseconds(200)
        let engine = VoiceTestEngine.make(VoiceTestPage.deaf, limits: limits)
        try await engine.start(greeting: false, history: [])
        let web = try #require(engine.webView)
        #expect(await waitUntil(timeout: .seconds(40)) { web.microphoneCaptureState == .active })
        async let first: Void = engine.stop()
        async let second: Void = engine.stop()
        _ = await (first, second)
        #expect(web.microphoneCaptureState == .none && engine.webView == nil && engine.panel == nil)
        #expect(await web.reaches("mic.getTracks().every(track => track.readyState === 'ended') && seen.at(-1).type === 'end'"))
        await engine.stop()
        engine.send(.mute(true))
        await #expect(throws: VoiceEngineError.loadFailed) { try await engine.start(greeting: false, history: []) }
    }

    // 규칙: 페이지가 완전히 얼어 아무 답도 못 해도 `stop()`이 정해진 시간 안에 돌아오고 웹 보기와 패널을 놓는다.
    // 얼어 있는 웹 프로세스가 마이크를 놓는 것까지는 보장하지 못한다(`closeMicrophone()`의 한계). 이 시험이 직접 끝낸다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func dropsAFrozenPage() async throws {
        var limits = VoiceTestEngine.patient
        limits.end = .milliseconds(200)
        limits.release = .seconds(1)
        let engine = VoiceTestEngine.make(VoiceTestPage.deaf, limits: limits)
        try await engine.start(greeting: false, history: [])
        weak let web = engine.webView
        #expect(await waitUntil(timeout: .seconds(40)) { web?.microphoneCaptureState == .active })
        let process = try #require(web.map(VoiceTestEngine.processID))
        try #require(process > 0)
        defer { kill(process, SIGKILL) }
        web?.callAsyncJavaScript("for (;;) {}", in: nil, in: .page)
        await engine.stop()
        #expect(engine.webView == nil && engine.panel == nil)
        #expect(await waitUntil { web == nil })
    }

    // 규칙: 시작 도중 끊으면 어느 단계에서든 시작이 실패로 끝나고 남는 것이 없다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func stopDuringStart() async {
        // 권한 창이 떠 있는 동안: 끊기는 기다리지 않고 돌아오고, 뒤늦게 허용해도 아무것도 열지 않는다.
        var allow: CheckedContinuation<Bool, Never>?
        let asking = VoiceTestEngine.make(VoiceTestPage.plain, access: VoiceMicrophoneAccess(
            status: { .notDetermined }, request: { await withCheckedContinuation { allow = $0 } }))
        let first = Task { try await asking.start(greeting: false, history: []) }
        #expect(await waitUntil { allow != nil })
        await asking.stop()
        allow?.resume(returning: true)
        await #expect(throws: VoiceEngineError.loadFailed) { try await first.value }
        #expect(asking.webView == nil && asking.panel == nil)

        // 문서를 읽는 동안: `receive`가 끝내 생기지 않는 문서에서 끊는다.
        let loading = VoiceTestEngine.make("globalThis.other = 1")
        let log = VoiceMessageLog(loading)
        let second = Task { try await loading.start(greeting: false, history: []) }
        #expect(await waitUntil { loading.webView?.url != nil })
        let panel = loading.panel
        await loading.stop()
        await #expect(throws: VoiceEngineError.loadFailed) { try await second.value }
        #expect(loading.webView == nil && panel?.isVisible == false && log.all.isEmpty)

        // 시작을 맡은 작업이 취소돼도 같다.
        let cancelled = VoiceTestEngine.make("globalThis.other = 1")
        let third = Task { try await cancelled.start(greeting: false, history: []) }
        #expect(await waitUntil { cancelled.webView != nil })
        third.cancel()
        await #expect(throws: VoiceEngineError.loadFailed) { try await third.value }
        #expect(cancelled.webView == nil && cancelled.panel == nil)
    }

    // 규칙: 끊는 중에 온 세션 답은 페이지에 넘기지 않는다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func lateSessionAnswerIsWithheld() async throws {
        let engine = VoiceTestEngine.make(VoiceTestPage.plain)
        let log = VoiceMessageLog(engine)
        var answer: CheckedContinuation<VoiceEngineReply, Never>?
        log.answer = { _ in await withCheckedContinuation { answer = $0 } }
        try await engine.start(greeting: false, history: [])
        let web = try #require(engine.webView)
        _ = await web.value("post({ type: 'session', sdp: 'v=0', history: [] }).then(reply => { globalThis.reply = reply })")
        #expect(await waitUntil { answer != nil })
        await engine.stop()
        answer?.resume(returning: .session(sdp: "answer", protocol: "frameless_bidi"))
        #expect(await web.reaches("globalThis.reply"))
        #expect(await web.value("return reply.ok === false && reply.transport === undefined") as? Bool == true)
    }

    // 규칙: 웹 콘텐츠 프로세스가 죽으면 끊김을 한 번 알리고 모두 놓는다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func crashIsReportedOnce() async throws {
        let engine = VoiceTestEngine.make(VoiceTestPage.deaf)
        let log = VoiceMessageLog(engine)
        try await engine.start(greeting: false, history: [])
        let web = try #require(engine.webView)
        #expect(await waitUntil(timeout: .seconds(40)) { web.microphoneCaptureState == .active })
        #expect(kill(VoiceTestEngine.processID(web), SIGKILL) == 0)
        #expect(await waitUntil(timeout: .seconds(40)) { engine.webView == nil && !log.all.isEmpty })
        await engine.stop()
        #expect(log.all == [.ended(reason: .error, code: "connection_lost")])
        #expect(engine.panel == nil && web.microphoneCaptureState == .none)
    }

    // 규칙: 끊지 않고 버린 엔진도 웹 보기와 패널을 붙들지 않는다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func droppedEngineLeavesNothing() async throws {
        weak var web: WKWebView?
        weak var panel: VoiceEnginePanel?
        do {
            let engine = VoiceTestEngine.make(VoiceTestPage.deaf)
            try await engine.start(greeting: false, history: [])
            web = engine.webView
            panel = engine.panel
            #expect(web != nil && panel != nil)
        }
        #expect(await waitUntil { web == nil && panel == nil })
    }

    // MARK: 화면 배치

    // 규칙: 모니터가 빠져 패널이 화면 밖에 남으면 보이는 화면 안으로 돌아온다.
    @Test(.enabled(if: hasScreen, "켜진 화면이 없다")) func panelReturnsWhenScreensChange() async {
        let center = NotificationCenter()
        let panel = ShownPanel(content: NSView(), center: center)
        defer { panel.close() }
        panel.show()
        #expect(await waitUntil { panel.isShowing })
        panel.setFrameOrigin(CGPoint(x: -50_000, y: -50_000))
        #expect(!panel.isShowing)
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(await waitUntil { panel.isShowing })
    }
}

/// CSP 없이 하위 프레임을 둔 문서(메시지의 프레임 검사용). 하위 프레임이 보낸 결과를 주 프레임의 `child`에 둔다.
private final class OpenFrames: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url!
        let html = url.path == "/call.html" ? #"<!doctype html><iframe src="hejo-voice://app/child.html"></iframe>"# : """
        <!doctype html><script>
        window.webkit.messageHandlers.hejoVoice.postMessage({ type: 'muted', on: true })
          .then(() => { parent.child = 'read' }, () => { parent.child = 'refused' })
        </script>
        """
        task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: html.utf8.count, textEncodingName: "utf-8"))
        task.didReceive(Data(html.utf8))
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// 들어온 연결 수만 세는 루프백 서버.
@MainActor
private final class LoopbackCounter {
    private(set) var connections = 0
    private let listener: NWListener
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")! }

    private init(_ listener: NWListener) { self.listener = listener }

    static func start() async throws -> LoopbackCounter {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let counter = LoopbackCounter(try NWListener(using: parameters))
        counter.listener.newConnectionHandler = { [weak counter] connection in
            MainActor.assumeIsolated { counter?.connections += 1 }
            connection.cancel()
        }
        counter.listener.start(queue: .main)
        guard await waitUntil({ counter.listener.port.map { $0.rawValue != 0 } ?? false }) else { throw URLError(.cannotConnectToHost) }
        return counter
    }

    func cancel() { listener.cancel() }
}
