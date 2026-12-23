import AppKit
import WebKit

/// 웹페이지 격리의 재료. 보기와 찍기가 `ArtifactWebPage`를 거쳐 같은 것을 쓴다(계약 6절 '웹페이지 격리').
@MainActor
enum ArtifactWebIsolation {
    /// 페이지가 놓이는 가짜 주소. `.invalid`는 실제로 있을 수 없는 이름이다.
    static let url = URL(string: "https://artifact.invalid/")!

    /// 페이지 안에 적힌 것과 `data:`만 허용한다. `sandbox`가 출처를 없애 저장소·쿠키·알림창·새 창도 막힌다.
    static let headers = [
        "Content-Type": "text/html; charset=utf-8",
        "X-DNS-Prefetch-Control": "off",
        "Content-Security-Policy": "sandbox allow-scripts; " + policy,
    ]

    private static let policy = [
        "default-src 'none'", "script-src 'unsafe-inline'", "style-src 'unsafe-inline'", "img-src data:", "font-src data:",
        "media-src data:", "connect-src 'none'", "frame-src 'none'", "form-action 'none'", "base-uri 'none'",
    ].joined(separator: "; ")

    /// 파일로 저장해 브라우저에서 열어도 그림·스크립트·`fetch`로 바깥에 닿지 못하게 규칙을 맨 앞에 적는다.
    /// 앱의 격리와 같지는 않다. 다른 주소로 옮겨 가는 것과 WebRTC는 파일에 적은 규칙으로 막히지 않아, 저장할 때 알린다.
    static func sealed(_ html: String) -> String {
        let html = html.hasPrefix("\u{FEFF}") ? String(html.dropFirst()) : html
        let type = html.prefixMatch(of: /\s*<!doctype[^>]*>/.ignoresCase()).map { String($0.output) } ?? "<!doctype html>"
        let rest = html.hasPrefix(type) ? html.dropFirst(type.count) : html[...]
        return type + #"<meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="\#(policy)">"# + rest
    }

    /// 모든 주소를 막고 첫 문서만 연다. CSP가 다루지 않는 미리 연결과 DNS 미리 묻기는 이 규칙이 막는다.
    static let blockEverything = #"""
        [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^https://artifact\\.invalid/$","resource-type":["document"],"load-context":["top-frame"]},
          "action":{"type":"ignore-previous-rules"}}]
        """#

    /// WebRTC는 CSP와 콘텐츠 규칙을 거치지 않으므로 페이지의 스크립트보다 먼저 없앤다. 되살릴 수 없게 못박는다.
    static let removeDirectConnections = """
        for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'WebTransport'])
          try { Object.defineProperty(window, name, { value: undefined, configurable: false, writable: false }) } catch (e) {}
        """

    private static var compiled: WKContentRuleList?

    /// 막는 규칙. 규칙이나 저장소를 준비하지 못하면 `nil`이고, 그때는 페이지를 열지 않는다.
    static func rules() async -> WKContentRuleList? {
        guard store() != nil else { return nil }
        if compiled == nil { compiled = await compile(blockEverything) }
        return compiled
    }

    /// 디스크에 남기지 않고 미리 연결도 하지 않는 저장소.
    /// WebKit은 링크를 누르면 이동을 허락받기 전에 그 주소로 먼저 연결한다. CSP·콘텐츠 규칙·이동 거절 어느 것도 이를 막지 못하고
    /// 공개된 끄는 방법이 없어 비공개 설정을 쓴다. 이 설정이 없는 macOS에서는 `nil`이다(열지 않고 코드만 보인다).
    static func store() -> WKWebsiteDataStore? {
        let configuration = NSSelectorFromString("_configuration"), create = NSSelectorFromString("_initWithConfiguration:")
        let plain = WKWebsiteDataStore.nonPersistent()
        guard plain.responds(to: configuration), plain.responds(to: create),
              let quiet = plain.value(forKey: "_configuration") as? NSObject,
              quiet.responds(to: NSSelectorFromString("setAllowsServerPreconnect:")),
              quiet.responds(to: NSSelectorFromString("allowsServerPreconnect")) else { return nil }
        quiet.setValue(false, forKey: "allowsServerPreconnect")
        guard let blank = (WKWebsiteDataStore.self as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let store = blank.perform(create, with: quiet)?.takeRetainedValue() as? WKWebsiteDataStore,
              !store.isPersistent, !preconnects(store) else { return nil }
        return store
    }

    /// 저장소가 미리 연결하는가. 알 수 없으면 한다고 본다.
    static func preconnects(_ store: WKWebsiteDataStore) -> Bool {
        (store.value(forKey: "_configuration") as? NSObject)?.value(forKey: "allowsServerPreconnect") as? Bool ?? true
    }

    static func compile(_ source: String) async -> WKContentRuleList? {
        guard let store = WKContentRuleListStore.default() else { return nil }
        return await withCheckedContinuation { done in
            store.compileContentRuleList(forIdentifier: "hejo.artifact.block-everything", encodedContentRuleList: source) { list, _ in
                done.resume(returning: list)
            }
        }
    }
}

/// 격리된 웹 보기 하나. 페이지 하나만 열고 다시 쓰지 않는다. 다 쓰면 반드시 `close()`를 부른다.
@MainActor
final class ArtifactWebPage: NSObject {
    let webView: WKWebView
    /// 웹 프로세스가 죽었다.
    var onCrash: (() -> Void)?

    private enum Loading { case waiting, finished, closed }
    private var loading = Loading.waiting
    private var loadWaiters: [CheckedContinuation<Bool, Never>] = []
    /// 첫 문서를 이미 열었다. 그 뒤의 이동은 모두 거절한다.
    private var opened: Bool
    private var crashed = false

    init(rules: WKContentRuleList, size: CGSize = .zero) {
        let configuration = WKWebViewConfiguration()
        let store = ArtifactWebIsolation.store()
        configuration.websiteDataStore = store ?? .nonPersistent()
        // `rules()`가 먼저 확인하므로 없을 일이 없지만, 없으면 첫 문서도 열지 않는다.
        opened = store == nil
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(rules)
        configuration.userContentController.addUserScript(WKUserScript(
            source: ArtifactWebIsolation.removeDirectConnections, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        webView = IsolatedWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        super.init()
        webView.isInspectable = false
        webView.allowsLinkPreview = false
        // 끌어 놓은 파일이 페이지로 들어가지 않게 한다.
        webView.unregisterDraggedTypes()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    func load(_ html: String) {
        let response = HTTPURLResponse(
            url: ArtifactWebIsolation.url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ArtifactWebIsolation.headers)!
        webView.loadSimulatedRequest(
            URLRequest(url: ArtifactWebIsolation.url), response: response, responseData: Data(html.utf8))
    }

    /// 첫 로딩이 끝나기를 기다린다. 닫히거나 죽으면 `false`. 멈춘 페이지는 끝나지 않으므로 부르는 쪽이 시간을 정한다.
    func finishLoading() async -> Bool {
        switch loading {
        case .finished: true
        case .closed: false
        case .waiting: await withCheckedContinuation { loadWaiters.append($0) }
        }
    }

    /// 멈추고 놓는다.
    func close() {
        guard loading != .closed else { return }
        settle(.closed)
        onCrash = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        // 끝없이 도는 스크립트는 웹 보기를 놓아도 남아 CPU를 쓴다. 공개된 방법이 없어 있을 때만 부른다.
        let end = NSSelectorFromString("_killWebContentProcessAndResetState")
        if !crashed, webView.responds(to: end) { webView.perform(end) }
    }

    private func settle(_ state: Loading) {
        loading = state
        let waiters = loadWaiters
        loadWaiters = []
        waiters.forEach { $0.resume(returning: state == .finished) }
    }
}

extension ArtifactWebPage: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard !opened, navigationAction.targetFrame?.isMainFrame == true,
              navigationAction.request.url == ArtifactWebIsolation.url else { return decisionHandler(.cancel) }
        opened = true
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        // 내려받기(`.download`)는 어디에서도 고르지 않는다.
        let first = loading == .waiting && navigationResponse.isForMainFrame
            && navigationResponse.response.url == ArtifactWebIsolation.url
        decisionHandler(first ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if loading == .waiting { settle(.finished) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let report = onCrash
        crashed = true
        close()
        report?()
    }
}

/// 새 창, 파일 고르기, 권한은 모두 거절하고 알림창은 보이지 않은 채 닫는다.
extension ArtifactWebPage: WKUIDelegate {
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? { nil }

    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) { completionHandler() }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) { completionHandler(false) }

    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void
    ) { completionHandler(nil) }

    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) { completionHandler(nil) }

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) { decisionHandler(.deny) }
}

/// 오른쪽 클릭 메뉴에서 바깥으로 나가는 항목(웹에서 검색, 번역, 내려받기, 새 창, 공유 등)을 뺀 웹 보기.
private final class IsolatedWebView: WKWebView {
    private static let kept: Set<String> = [
        "WKMenuItemIdentifierCopy", "WKMenuItemIdentifierCopyImage", "WKMenuItemIdentifierCopyLink", "WKMenuItemIdentifierPaste",
    ]

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menu.items = menu.items.filter { Self.kept.contains($0.identifier?.rawValue ?? "") }
    }
}
