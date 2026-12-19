import AppKit
import WebKit

private let fixture = URL(string: "hejo-test://example.com/hejo-document-fixture")!
private let away = URL(string: "hejo-test://example.com/away")!
private let markup = """
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; form-action 'none'">
<button type="button" id="hejo-test">test</button><input type="text" id="hejo-fixture">
<div id="cover"></div>
"""

@MainActor
private final class Page: NSObject, WKNavigationDelegate {
    let view: WKWebView
    private var finished: CheckedContinuation<Void, Never>?

    init(script: String, html: String = markup, isolated: WKUserScript? = nil) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(
            source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if let isolated { config.userContentController.addUserScript(isolated) }
        let handler = LocalHandler(html)
        config.setURLSchemeHandler(handler, forURLScheme: "hejo-test")
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 480), configuration: config)
        super.init()
        view.navigationDelegate = self
    }

    final class LocalHandler: NSObject, WKURLSchemeHandler {
        let data: Data

        init(_ html: String) { data = Data(html.utf8) }

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard let url = task.request.url, url == fixture || url == away else { exit(2) }
            task.didReceive(URLResponse(url: url, mimeType: "text/html",
                                        expectedContentLength: data.count, textEncodingName: "utf-8"))
            task.didReceive(data)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        decisionHandler(url == fixture || url == away ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished?.resume()
        finished = nil
    }

    func navigate(_ action: () -> WKNavigation?) async {
        await withCheckedContinuation { continuation in
            finished = continuation
            if action() == nil { exit(3) }
        }
    }

    func check(_ expression: String, world: WKContentWorld? = nil, line: Int = #line) async throws {
        let result: Any?
        if let world {
            result = try await view.callAsyncJavaScript("return (" + expression + ")", arguments: [:],
                                                       in: nil, contentWorld: world)
        } else {
            result = try await view.evaluateJavaScript(expression)
        }
        guard result as? Bool == true else {
            FileHandle.standardError.write(Data("DOM assertion failed at line \(line)\n".utf8))
            exit(4)
        }
    }

    func request(_ scenario: String) async throws -> Any {
        try await check("document.querySelector('button').click(); pending.type === 'check-fixture'")
        guard let message = try await view.evaluateJavaScript("JSON.stringify(pending)") as? String,
              message.utf8.count <= 128 else { exit(5) }
        print(scenario, message)
        fflush(stdout)
        guard let line = readLine(), line.utf8.count <= 1024 else { exit(5) }
        return try JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed)
    }

    func deliver(_ approval: Any) async throws {
        _ = try await view.callAsyncJavaScript(
            "globalThis.resolveFixture?.(approval); await Promise.resolve(); return true",
            arguments: ["approval": approval], in: nil, contentWorld: .page)
    }
}

@main
private struct Renderer {
    @MainActor static func main() async {
        do {
            try await run()
        } catch {
            FileHandle.standardError.write(Data("Renderer fixture failed\n".utf8))
            exit(9)
        }
    }

    @MainActor static func run() async throws {
        _ = NSApplication.shared
        if CommandLine.arguments == [CommandLine.arguments[0], "--payment-only"] {
            try await checkPayment()
            return
        }
        let content = try String(contentsOfFile: "../extension/fixture.js", encoding: .utf8)
        // Only the extension environment, synthetic click trust and offscreen
        // focus are simulated. Keep the native input setter and DOM identity.
        let script = """
        if (location.href === '\(fixture.absoluteString)') {
          globalThis.pending = null;
          globalThis.writes = 0;
          const descriptor = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
          Object.defineProperty(HTMLInputElement.prototype, 'value', {
            ...descriptor, set(value) { writes++; descriptor.set.call(this, value); }
          });
          const button = document.querySelector('button');
          button.addEventListener = (type, callback, options) =>
            EventTarget.prototype.addEventListener.call(button, type,
              () => callback({isTrusted: true}), options);
          Object.defineProperty(document, 'visibilityState', {value: 'visible'});
          document.hasFocus = () => true;
          const chrome = {runtime: {sendMessage(message) {
            pending = message;
            return new Promise(resolve => { globalThis.resolveFixture = resolve; });
          }}};
          ((location) => {
            \(content)
          })({get href() { return window.location.href.replace(/^hejo-test:/, 'https:'); }});
        }
        """
        let selected = Page(script: script)
        let other = Page(script: script)
        let empty = "writes === 0 && document.querySelector('input').value === ''"
        await other.navigate { other.view.load(URLRequest(url: fixture)) }
        for scenario in ["selected", "reload", "back", "replace", "field", "reinsert", "attribute", "history",
                         "covered", "refocus", "form"] {
            await selected.navigate { selected.view.load(URLRequest(url: fixture)) }
            try await selected.check(empty)
            try await other.check(empty)
            let reply = try await selected.request(scenario)
            let view = selected.view
            switch scenario {
            case "covered":
                try await selected.check("""
                    const overlay = document.getElementById('cover');
                    overlay.style.position = 'fixed';
                    overlay.style.inset = '0';
                    const rect = document.querySelector('input').getBoundingClientRect();
                    document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2) === overlay
                    """)
            case "refocus":
                try await selected.check("""
                    window.dispatchEvent(new Event('blur'));
                    window.dispatchEvent(new Event('focus'));
                    document.hasFocus()
                    """)
            case "form":
                try await selected.check("""
                    globalThis.submits = 0;
                    const form = document.createElement('form');
                    form.id = 'late-form';
                    form.addEventListener('submit', event => {
                      event.preventDefault();
                      globalThis.submits++;
                    });
                    document.body.append(form);
                    const field = document.querySelector('input');
                    field.setAttribute('form', form.id);
                    field.form === form
                    """)
            case "reload":
                try await selected.check("globalThis.beforeReload = true; beforeReload")
                await selected.navigate { view.reload() }
                try await selected.check("globalThis.beforeReload === undefined")
            case "back":
                await selected.navigate { view.load(URLRequest(url: away)) }
                guard view.url == away else { exit(6) }
                await selected.navigate { view.goBack() }
            case "replace":
                try await selected.check("""
                    const oldRoot = document.documentElement;
                    const html = oldRoot.outerHTML;
                    document.open(); document.write(html); document.close();
                    oldRoot !== document.documentElement
                    """)
            case "field":
                try await selected.check("""
                    const field = document.querySelector('input');
                    field.replaceWith(field.cloneNode()); !field.isConnected
                    """)
            case "reinsert":
                try await selected.check("""
                    const original = document.querySelector('input');
                    const clone = original.cloneNode();
                    original.replaceWith(clone);
                    clone.replaceWith(original);
                    document.querySelector('input') === original
                    """)
            case "attribute":
                try await selected.check("""
                    const original = document.querySelector('input');
                    original.readOnly = true;
                    original.readOnly = false;
                    !original.readOnly
                    """)
            case "history":
                try await selected.check("""
                    const original = location.href;
                    history.replaceState(null, '', '#changed');
                    const changed = location.href !== original;
                    history.replaceState(null, '', original);
                    changed && location.href === original
                    """)
            default: break
            }
            guard view.url == fixture, other.view.url == fixture else { exit(7) }
            try await selected.deliver(reply)
            if scenario == "selected" {
                try await selected.check("document.querySelector('button').click(); writes === 1 && document.querySelector('input').value === 'HEJO-FIXTURE'")
                // World globals are separate, but the input value is shared.
                try await selected.check("""
                    typeof globalThis.pending === 'undefined' &&
                    typeof globalThis.writes === 'undefined' &&
                    document.querySelector('input').value === 'HEJO-FIXTURE'
                    """, world: .defaultClient)
                try await other.check(empty)
                // The second worker request is denied. Inject the original
                // still-live response into the other DOM's pending callback.
                guard try await other.request("reuse") as? Bool == false else { exit(8) }
                try await other.deliver(reply)
            } else {
                try await selected.check(empty)
                if scenario == "form" {
                    try await selected.check("submits === 0 && document.querySelector('input').form !== null")
                }
                if scenario == "covered" || scenario == "refocus" {
                    try await selected.check("""
                        document.getElementById('cover').hidden = true;
                        document.querySelector('button').click();
                        document.hasFocus()
                        """)
                    try await selected.deliver(reply)
                    try await selected.check(empty)
                }
            }
            try await other.check(empty)
        }
    }

    @MainActor static func checkPayment() async throws {
        let world = WKContentWorld.world(name: "hejo-payment-fixture")
        let script = try String(contentsOfFile: "../flow/payment-dom.js", encoding: .utf8)
        let isolated = WKUserScript(source: """
            Object.defineProperty(document, 'visibilityState', {value: 'visible'});
            document.hasFocus = () => true;
            \(script)
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world)
        let page = Page(script: """
            globalThis.clicks = 0;
            document.addEventListener('click', () => { clicks++; }, true);
            """, html: """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; form-action 'none'">
            <button id="pay" type="button">Pay fixture</button><div id="cover"></div>
            """, isolated: isolated)
        let view = page.view
        for scenario in ["approved", "denied", "changed", "replaced", "reinserted", "disabled", "covered", "reload"] {
            await page.navigate { view.load(URLRequest(url: fixture)) }
            try await page.check("clicks === 0 && !globalThis.bindPayment && !globalThis.consumePayment")
            let binding = try await view.callAsyncJavaScript("return globalThis.bindPayment()",
                                                             arguments: [:], in: nil, contentWorld: world)
            guard let nonce = binding as? String, nonce.utf8.count == 32,
                  nonce.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { exit(10) }
            print("pay-\(scenario) {\"nonce\":\"\(nonce)\"}")
            fflush(stdout)
            guard let decision = readLine(), decision == "false" || decision.utf8.count == 32 else { exit(11) }
            switch scenario {
            case "replaced":
                try await page.check("""
                    const old = document.getElementById('pay');
                    old.replaceWith(old.cloneNode(true)); !old.isConnected
                    """)
            case "reinserted":
                try await page.check("""
                    const old = document.getElementById('pay');
                    const next = old.nextSibling;
                    old.remove(); document.body.insertBefore(old, next);
                    document.getElementById('pay') === old
                    """)
            case "disabled":
                try await page.check("document.getElementById('pay').disabled = true")
            case "covered":
                try await page.check("""
                    const overlay = document.getElementById('cover');
                    overlay.style.position = 'fixed';
                    overlay.style.inset = '0';
                    const rect = document.getElementById('pay').getBoundingClientRect();
                    document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2) === overlay
                    """)
            case "reload":
                await page.navigate { view.reload() }
            default: break
            }
            guard view.url == fixture else { exit(12) }
            let result = try await view.callAsyncJavaScript("""
                const clicked = globalThis.consumePayment(decision === 'false' ? null : decision);
                const retry = globalThis.consumePayment(nonce);
                return clicked === expected && retry === false;
                """, arguments: ["decision": decision, "nonce": nonce, "expected": scenario == "approved"],
                in: nil, contentWorld: world)
            guard result as? Bool == true else { exit(13) }
            let count = try await view.evaluateJavaScript("globalThis.clicks")
            guard let clicks = count as? Int, clicks == (scenario == "approved" ? 1 : 0) else { exit(14) }
            print("pay-result-\(scenario) {\"clicks\":\(clicks)}")
            fflush(stdout)
        }
    }
}
