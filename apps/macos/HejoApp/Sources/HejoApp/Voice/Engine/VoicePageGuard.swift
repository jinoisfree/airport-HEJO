// 통화 페이지의 문지기: 주소 이동·새 창·내려받기·장치 요청을 가르고, 믿을 수 있는 메시지만 엔진에 넘긴다.
// 웹 보기 설정이 이 객체를 붙들므로 엔진은 약하게 잡는다.
import WebKit

final class VoicePageGuard: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    static let messageName = "hejoVoice"

    weak var engine: WebVoiceEngine?
    /// 시작 문서는 한 번만 연다(새로 고침도 거절한다).
    private var documentOpened = false

    static func isVoicePage(_ origin: WKSecurityOrigin) -> Bool {
        origin.protocol == VoicePage.scheme && origin.host == VoicePage.host
    }

    // MARK: 이동

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard !documentOpened, !action.shouldPerformDownload, action.targetFrame?.isMainFrame == true,
              action.request.url == VoicePage.document else { return decisionHandler(.cancel) }
        documentOpened = true
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        decisionHandler(response.isForMainFrame && response.canShowMIMEType && response.response.url == VoicePage.document ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { engine?.pageLoaded(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { engine?.pageLoaded(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        engine?.pageLoaded(false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { engine?.pageCrashed() }

    // MARK: 새 창·대화상자·장치

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? { nil }

    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) { completionHandler() }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) { completionHandler(false) }

    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) { completionHandler(nil) }

    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) { completionHandler(nil) }

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType, decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        let allowed = type == .microphone && frame.isMainFrame && Self.isVoicePage(origin) && engine?.acceptsMicrophone == true
        decisionHandler(allowed ? .grant : .deny)
    }

    // MARK: 메시지

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard message.name == Self.messageName, message.frameInfo.isMainFrame, Self.isVoicePage(message.frameInfo.securityOrigin),
              let engine else { return replyHandler(nil, "rejected") }
        engine.receive(message.body) { replyHandler($0, nil) }
    }
}
