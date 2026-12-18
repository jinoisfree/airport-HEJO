import AppKit
import WebKit
import WorkspaceProtocol

struct Origin: Equatable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ url: URL?) {
        guard let url, url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) }),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && host == "127.0.0.1" && url.port != nil),
              (1...65535).contains(url.port ?? 443) else { return nil }
        self.scheme = scheme
        self.host = host
        port = url.port ?? 443
    }

    var serialized: String {
        let standard = scheme == "https" ? 443 : 80
        return "\(scheme)://\(host)" + (port == standard ? "" : ":\(port)")
    }

    // Navigation delegates do not see the page's subresource requests.
    func rules() throws -> String {
        let filter = "^" + serialized.replacingOccurrences(of: ".", with: "\\.") + "/"
        let rules = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
            ["trigger": ["url-filter": filter], "action": ["type": "ignore-previous-rules"]]
        ]
        return String(decoding: try JSONEncoder().encode(rules), as: UTF8.self)
    }
}

private final class PassivePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class Controller: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var panel: PassivePanel?
    private var view: WKWebView?
    private var origin: Origin?
    private var app: String?
    private var opening: CheckedContinuation<Bool, Never>?
    private var ruleDirectory: URL?

    func close() {
        view?.stopLoading()
        panel?.close()
        if let ruleDirectory { try? FileManager.default.removeItem(at: ruleDirectory) }
    }

    private func open(_ url: URL, origin: Origin) async throws -> Bool {
        self.origin = origin
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        ruleDirectory = directory
        guard let store = WKContentRuleListStore(url: directory) else { return false }
        let rules = try await store.compileContentRuleList(forIdentifier: "origin", encodedContentRuleList: origin.rules())
        guard let rules else { return false }
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(rules)
        try FileManager.default.removeItem(at: directory)
        ruleDirectory = nil
        // Earlier WebKit releases have no public geolocation delegate on macOS.
        configuration.userContentController.addUserScript(WKUserScript(source: """
            Object.defineProperty(Navigator.prototype, 'geolocation', {value:undefined, configurable:false});
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let size = NSRect(x: 0, y: 0, width: 960, height: 540)
        let panel = PassivePanel(contentRect: size, styleMask: [.nonactivatingPanel, .titled],
                                 backing: .buffered, defer: false)
        self.panel = panel
        panel.isReleasedWhenClosed = false
        panel.title = "HEJO"
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isRestorable = false
        panel.animationBehavior = .none
        let view = WKWebView(frame: size, configuration: configuration)
        self.view = view
        view.navigationDelegate = self
        view.uiDelegate = self
        panel.contentView = view
        panel.center()
        panel.orderBack(nil)
        return await withCheckedContinuation { continuation in
            opening = continuation
            if view.load(URLRequest(url: url)) == nil { finish(false) }
        }
    }

    func run(_ request: WindowRequest) async throws -> WindowReply {
        let sequence = request.sequence
        let denied = WindowReply(sequence: sequence, ok: false, error: "denied")
        let payload = request.payload
        if sequence == 1 {
            guard request.op == "open", payload.count == 2,
                  let app = payload["app"], !app.isEmpty, let raw = payload["url"],
                  let url = URL(string: raw), let origin = Origin(url),
                  try await open(url, origin: origin) else { return denied }
            self.app = app
            return WindowReply(sequence: sequence, ok: true)
        }
        guard let view, let origin, Origin(view.url) == origin, !view.isLoading,
              panel?.isVisible == true else { return denied }
        if request.op == "frame" && payload.isEmpty {
            let image = try await view.takeSnapshot(configuration: nil)
            guard !view.isLoading, Origin(view.url) == origin,
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  cg.width <= 1920, cg.height <= 1080,
                  let data = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg,
                      properties: [.compressionFactor: 0.72]), data.count <= 1_048_576 else { return denied }
            return WindowReply(sequence: sequence, ok: true, jpeg: data.base64EncodedString())
        }
        guard let app, payload["app"] == app else { return denied }
        let element = payload["element"] ?? ""
        switch request.op {
        case "observe" where payload.count == 1: break
        case "click" where payload.count == 2 && !element.isEmpty: break
        case "type" where payload.count == 3 && !element.isEmpty && payload["text"] != nil: break
        default: return denied
        }
        let result = try await view.callAsyncJavaScript(Self.control, arguments: [
            "op": request.op, "element": element, "text": payload["text"] ?? "",
            "origin": origin.serialized, "deadline": request.deadline
        ], in: nil, contentWorld: .defaultClient)
        guard let output = result as? String else { return denied }
        return WindowReply(sequence: sequence, ok: true, output: output)
    }

    private static let control = """
        if (location.origin !== origin || Date.now() >= deadline * 1000) return null;
        const unique = new Map();
        for (const node of document.querySelectorAll('[id]')) {
            if (node.id) unique.set(node.id, unique.has(node.id) ? null : node);
        }
        function action(node) {
            if (!node || node.matches(':disabled') || node.closest('[inert],[hidden],[aria-disabled=true]') ||
                !node.checkVisibility({visibilityProperty:true, opacityProperty:true})) return null;
            if (node instanceof HTMLButtonElement) return 'click';
            if ((node instanceof HTMLTextAreaElement ||
                (node instanceof HTMLInputElement && ['text','search'].includes(node.type))) &&
                !node.readOnly && !/(password|one-time-code|cc-)/i.test(node.autocomplete) &&
                getComputedStyle(node).webkitTextSecurity === 'none') return 'type';
            return null;
        }
        if (op === 'observe') {
            let output = (document.body?.innerText ?? '').slice(0,4096);
            for (const [id, node] of unique) {
                if (output.length >= 4096) break;
                const kind = action(node);
                if (kind) output += '\\n' + kind + ' ' + id + (kind === 'type' ? ' ' + node.value : '');
            }
            return output.slice(0,4096);
        }
        const node = unique.get(element);
        if (action(node) !== op || Date.now() >= deadline * 1000) return null;
        if (op === 'click') node.click();
        else {
            node.value = text;
            node.dispatchEvent(new Event('input', {bubbles:true}));
            node.dispatchEvent(new Event('change', {bubbles:true}));
        }
        return 'ok';
        """

    private func finish(_ success: Bool) {
        opening?.resume(returning: success)
        opening = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true, !action.shouldPerformDownload,
              let origin, Origin(action.request.url) == origin else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame, response.canShowMIMEType, let origin,
              Origin(response.response.url) == origin,
              let http = response.response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.mimeType == "text/html",
              http.value(forHTTPHeaderField: "Content-Disposition") == nil else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(Origin(webView.url) == origin)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        completionHandler(nil)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    @available(macOS 27.0, *)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }
}
