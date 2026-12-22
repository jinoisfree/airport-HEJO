// 통화 엔진: 숨은 웹 보기 하나에서 옮겨 온 Hermes 통화 코드를 돌린다(handoff.md 4.1절).
// 순서: 마이크 권한 → 화면 안의 1×1 패널 → 패널이 보이는지 확인 → `call.html` → `receive` 확인 → `start`.
import AppKit
import HejoCore
import WebKit

@MainActor
final class WebVoiceEngine: VoiceEngine {
    struct Limits {
        /// 권한을 얻은 뒤 `start`가 페이지에 닿기까지.
        var ready: Duration = .seconds(5)
        /// `start`가 닿은 뒤 마이크가 열리기까지.
        var microphone: Duration = .seconds(5)
        /// `end`를 보낸 뒤 페이지가 `ended`로 답하기까지.
        var end: Duration = .seconds(1)
        /// 마이크를 닫으라고 한 뒤 닫힌 것을 확인하기까지.
        var release: Duration = .seconds(1)
    }

    private enum Page { case loading, loaded, failed }

    /// `stop()`을 부른 뒤에는 더 부르지 않는다.
    var onMessage: ((VoiceEngineMessage) async -> VoiceEngineReply)?

    private(set) var webView: WKWebView?
    private(set) var panel: VoiceEnginePanel?

    private let access: VoiceMicrophoneAccess
    private let files: VoicePageFiles
    private let limits: Limits
    private let makePanel: (NSView) -> VoiceEnginePanel
    private let configure: (WKWebViewConfiguration) -> Void
    private let pageGuard = VoicePageGuard()

    private var used = false
    private var page = Page.loading
    private var startSent = false
    /// `ended`를 받았거나 스스로 알렸다(통화마다 한 번).
    private var ended = false
    private var microphoneOpened = false
    /// `start`가 닿기 전에 받은 명령. 순서대로 이어 보낸다.
    private var waiting: [VoiceEngineCommand] = []
    private var microphoneWatch: NSKeyValueObservation?
    private var microphoneDeadline: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var stopping: Bool { stopTask != nil }

    convenience init() { self.init(access: .system) }

    /// `configure`와 나머지 인자는 시험이 가짜 마이크·문서·짧은 제한을 넣는 자리다.
    init(
        access: VoiceMicrophoneAccess, files: VoicePageFiles = .bundled, limits: Limits = Limits(),
        makePanel: @escaping (NSView) -> VoiceEnginePanel = { VoiceEnginePanel(content: $0) },
        configure: @escaping (WKWebViewConfiguration) -> Void = { _ in }
    ) {
        self.access = access
        self.files = files
        self.limits = limits
        self.makePanel = makePanel
        self.configure = configure
        pageGuard.engine = self
    }

    /// 끊지 않고 버려도 마이크가 남지 않게 한다. AppKit이 화면에 뜬 패널을, 패널이 웹 보기를 붙들고 있다.
    deinit {
        guard let panel else { return }
        Task { @MainActor in panel.close() }
    }

    // MARK: 시작

    /// 시작 도중 `stop()`이 불리면 `loadFailed`로 끝난다. 통화가 이미 `ended`로 끝났으면 던지지 않는다(끝은 한 번만 알린다).
    func start(greeting: Bool, history: [VoiceHistoryItem]) async throws {
        guard !used, !stopping else { throw VoiceEngineError.loadFailed }
        used = true
        do {
            guard await access.isAllowed() else { throw VoiceEngineError.microphoneDenied }
            guard !stopping, !Task.isCancelled else { throw VoiceEngineError.loadFailed }
            try await open(.start(greeting: greeting, history: history))
        } catch {
            await stop()
            if !ended { throw error as? VoiceEngineError ?? .loadFailed }
        }
    }

    private func open(_ start: VoiceEngineCommand) async throws {
        let deadline = ContinuousClock.now + limits.ready
        let web = makeWebView()
        let panel = makePanel(web)
        webView = web
        self.panel = panel
        panel.show()
        // 보이지 않는 창에서는 마이크 열기가 끝나지 않는다. 열기 전에 확인한다.
        guard await reached(deadline, { panel.isShowing }) else {
            throw stopping ? VoiceEngineError.loadFailed : .microphoneTimeout
        }
        web.load(URLRequest(url: VoicePage.document))
        guard await reached(deadline, { page != .loading }), page == .loaded,
              await receiverIsReady(web, deadline) else { throw VoiceEngineError.loadFailed }

        startSent = true
        let sent = deliver(start, to: web)
        waiting.forEach { deliver($0, to: web) }
        waiting = []
        microphoneDeadline = Task { [weak self, limits] in
            try? await Task.sleep(for: limits.microphone)
            guard !Task.isCancelled, let self, !self.microphoneOpened else { return }
            self.finish(code: "microphone_timeout")
        }
        guard await reached(ContinuousClock.now + limits.ready, { sent.value != nil }), sent.value == true else {
            throw VoiceEngineError.loadFailed
        }
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(VoiceSchemeHandler(files: files), forURLScheme: VoicePage.scheme)
        configuration.userContentController.addScriptMessageHandler(pageGuard, contentWorld: .page, name: VoicePageGuard.messageName)
        // 사용자가 페이지를 누를 수 없으므로 헤드 목소리는 누름 없이 재생돼야 한다.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.inactiveSchedulingPolicy = .none
        configure(configuration)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: VoiceEnginePanel.side, height: VoiceEnginePanel.side), configuration: configuration)
        web.isInspectable = false
        web.navigationDelegate = pageGuard
        web.uiDelegate = pageGuard
        microphoneWatch = web.observe(\.microphoneCaptureState, options: [.new]) { [weak self] web, _ in
            MainActor.assumeIsolated {
                if web.microphoneCaptureState != .none { self?.microphoneOpened = true }
            }
        }
        return web
    }

    /// `bridge.js`가 모듈을 다 읽고 `receive`를 두었는지 본다.
    private func receiverIsReady(_ web: WKWebView, _ deadline: ContinuousClock.Instant) async -> Bool {
        while true {
            let answer = run("return typeof globalThis.hejoVoice?.receive === 'function'", in: web)
            guard await reached(deadline, { answer.value != nil }) else { return false }
            if answer.value == true { return true }
            guard page == .loaded else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: 명령

    func send(_ command: VoiceEngineCommand) {
        guard !stopping, !ended else { return }
        guard startSent, let webView else { return waiting.append(command) }
        deliver(command, to: webView)
    }

    /// 자바스크립트 호출의 결과. 끝나기 전에는 `nil`, 던졌으면 `false`.
    private final class Answer { var value: Bool? }

    @discardableResult
    private func deliver(_ command: VoiceEngineCommand, to web: WKWebView) -> Answer {
        // 값은 인자로 넘긴다(문자열로 이어 붙이지 않는다). `receive`가 돌려주는 것은 기다리지 않는다.
        run("globalThis.hejoVoice.receive(message); return true", ["message": VoiceBridgeCodec.body(for: command)], in: web)
    }

    private func run(_ script: String, _ arguments: [String: Any] = [:], in web: WKWebView) -> Answer {
        let answer = Answer()
        web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
            answer.value = (try? result.get()) as? Bool ?? false
        }
        return answer
    }

    // MARK: 페이지의 소식(`VoicePageGuard`가 부른다)

    /// 끝나는 중에는 마이크를 새로 열어 주지 않는다.
    var acceptsMicrophone: Bool { startSent && !stopping && !ended }

    func pageLoaded(_ succeeded: Bool) {
        guard page == .loading else { return }
        page = succeeded ? .loaded : .failed
    }

    func pageCrashed() {
        page = .failed
        // `start` 전이면 `start()`가 실패로 끝낸다.
        if startSent { finish(code: "connection_lost") }
    }

    func receive(_ body: Any, reply: @escaping @MainActor ([String: Any]) -> Void) {
        guard !ended, let message = VoiceBridgeCodec.message(from: body) else { return reply(VoiceBridgeCodec.refusal(for: body)) }
        let isEnd = if case .ended = message { true } else { false }
        if isEnd { ended = true }
        // 끊는 중에 온 세션·위임 요청은 앱에 넘기지 않는다. 새 통화가 열리면 안 된다.
        guard !stopping else { return reply(VoiceBridgeCodec.refusal(for: body)) }
        let handler = onMessage
        Task { [weak self] in
            var answer = await handler?(message) ?? .none
            if !isEnd, self?.acceptsMicrophone != true { answer = .refused(code: "start_failed") }
            reply(VoiceBridgeCodec.body(for: answer, to: message))
        }
        if isEnd { beginStop() }
    }

    /// 페이지가 말해 주지 못하는 끝을 대신 한 번 알리고 모두 놓는다.
    private func finish(code: String) {
        guard !ended, !stopping else { return }
        ended = true
        let handler = onMessage
        Task { _ = await handler?(.ended(reason: .error, code: code)) }
        beginStop()
    }

    // MARK: 끝

    func stop() async {
        await beginStop().value
    }

    /// 놓기는 한 번만 하고, 여러 번 부른 쪽은 모두 같은 일이 끝나기를 기다린다.
    @discardableResult
    private func beginStop() -> Task<Void, Never> {
        if let stopTask { return stopTask }
        let task = Task { await close() }
        stopTask = task
        return task
    }

    private func close() async {
        microphoneDeadline?.cancel()
        waiting = []
        await closeMicrophone()
        release()
    }

    /// 페이지에 끝을 알리고, 페이지가 답하지 않아도 WebKit에 직접 마이크를 닫게 한다.
    /// 한계: 페이지의 자바스크립트가 끝없이 돌아 완전히 얼면 WebKit도 닫지 못한다. 웹 보기를 내려도 얼어 있는 동안은
    /// 웹 프로세스가 남아 마이크를 잡고 있고, 공개 API에는 그 프로세스를 끝낼 방법이 없다(macOS 27.2에서 확인).
    private func closeMicrophone() async {
        // 문서를 읽기 전이면 마이크를 허용한 적이 없고, 프로세스가 죽었으면 이미 닫혔다.
        guard let web = webView, page == .loaded else { return }
        if startSent, !ended {
            deliver(.end, to: web)
            _ = await Self.poll(ContinuousClock.now + limits.end) { ended || page == .failed }
        }
        let done = Answer()
        web.setMicrophoneCaptureState(.none) { done.value = true }
        _ = await Self.poll(ContinuousClock.now + limits.release) {
            page == .failed || (done.value == true && web.microphoneCaptureState == .none)
        }
    }

    private func release() {
        microphoneWatch?.invalidate()
        microphoneWatch = nil
        if let webView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.configuration.userContentController.removeAllScriptMessageHandlers()
        }
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        webView = nil
        onMessage = nil
    }

    // MARK: 기다리기

    /// 시작 쪽의 기다림. 그 사이 끊기거나 취소되면 그만둔다.
    private func reached(_ deadline: ContinuousClock.Instant, _ condition: () -> Bool) async -> Bool {
        let met = await Self.poll(deadline) { stopping || Task.isCancelled || condition() }
        return met && !stopping && !Task.isCancelled
    }

    private static func poll(_ deadline: ContinuousClock.Instant, _ condition: () -> Bool) async -> Bool {
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
