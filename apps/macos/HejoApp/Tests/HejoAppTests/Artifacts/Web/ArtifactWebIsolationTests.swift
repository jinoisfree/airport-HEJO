import AppKit
import Foundation
import Testing
import WebKit
@testable import HejoApp

// T-08. 실제 WebKit과 127.0.0.1의 시험 서버로, 페이지가 바깥에 닿는 길마다 대조군(격리 없음)과 격리를 나란히 잰다.
// 대조군에서 연결이 나지 않은 길은 '막음 확인'으로 세지 않고 '확인 못 함'으로 드러낸다.

/// 페이지가 바깥에 닿으려는 길 하나.
private struct Vector {
    enum Via { case path, tcp, udp }
    /// 이동하는 길은 페이지를 바꾸므로 따로 연다.
    enum Page: CaseIterable { case main, move, refresh, form, window, link, looseLink }

    let name: String
    var via = Via.path
    var page = Page.main
    var head: (Target) -> String = { _ in "" }
    var body: (Target) -> String = { _ in "" }
    var script: (Target) -> String = { _ in "" }
}

/// 한 벡터가 닿으려는 곳.
private struct Target {
    let url: String
    let port: UInt16
}

private func peer(_ port: UInt16) -> String {
    "const c=new RTCPeerConnection({iceServers:[{urls:'stun:127.0.0.1:\(port)'}]});c.createDataChannel('x');c.createOffer().then(o=>c.setLocalDescription(o))"
}

private func frame(_ setup: String) -> String {
    "const f=document.createElement('iframe');\(setup);document.body.append(f)"
}

@MainActor
private let vectors: [Vector] = [
    Vector(name: "image", body: { "<img src='\($0.url)'>" }),
    Vector(name: "stylesheet", head: { "<link rel=stylesheet href='\($0.url)'>" }),
    Vector(name: "css-import", head: { "<style>@import url('\($0.url)');</style>" }),
    Vector(name: "css-url", head: { "<style>body{background:url('\($0.url)')}</style>" }),
    Vector(name: "font", head: { "<style>@font-face{font-family:zz;src:url('\($0.url)')}p{font-family:zz}</style>" }, body: { _ in "<p>글자 abc</p>" }),
    Vector(name: "frame", body: { "<iframe src='\($0.url)'></iframe>" }),
    Vector(name: "object", body: { "<object data='\($0.url)'></object>" }),
    Vector(name: "embed", body: { "<embed src='\($0.url)'>" }),
    Vector(name: "svg-image", body: { "<svg width=9 height=9><image href='\($0.url)' width=9 height=9 /></svg>" }),
    Vector(name: "video", body: { "<video src='\($0.url)' preload=auto autoplay muted playsinline></video>" }),
    Vector(name: "audio", body: { "<audio src='\($0.url)' preload=auto autoplay></audio>" }),
    Vector(name: "script", body: { "<script src='\($0.url)'></script>" }),
    Vector(name: "module-script", body: { "<script type=module src='\($0.url)'></script>" }),
    Vector(name: "dynamic-import", script: { "import('\($0.url)').catch(()=>{})" }),
    Vector(name: "preload", head: { "<link rel=preload as=image href='\($0.url)'>" }),
    Vector(name: "modulepreload", head: { "<link rel=modulepreload href='\($0.url)'>" }),
    Vector(name: "prefetch", head: { "<link rel=prefetch href='\($0.url)'>" }),
    Vector(name: "preconnect", via: .tcp, head: { "<link rel=preconnect href='http://127.0.0.1:\($0.port)'>" }),
    Vector(name: "icon", head: { "<link rel=icon href='\($0.url)'>" }),
    Vector(name: "fetch", script: { "fetch('\($0.url)').catch(()=>{})" }),
    Vector(name: "xhr", script: { "const x=new XMLHttpRequest();x.open('GET','\($0.url)');x.send()" }),
    Vector(name: "event-source", script: { "new EventSource('\($0.url)')" }),
    Vector(name: "web-socket", script: { "new WebSocket('\($0.url)'.replace('http','ws'))" }),
    Vector(name: "worker", script: {
        "new Worker(URL.createObjectURL(new Blob([\"fetch('\($0.url)').catch(()=>{})\"],{type:'text/javascript'})))"
    }),
    Vector(name: "beacon", script: { "navigator.sendBeacon('\($0.url)','x')" }),
    Vector(name: "ping", body: { "<a id=ping href='#x' ping='\($0.url)'>x</a>" }, script: { _ in "document.getElementById('ping').click()" }),
    Vector(name: "webrtc", via: .udp, script: { peer($0.port) }),
    Vector(name: "webrtc-blank-frame", via: .udp, script: {
        frame("f.src='about:blank'") + ";const RTCPeerConnection=f.contentWindow.RTCPeerConnection;" + peer($0.port)
    }),
    Vector(name: "webrtc-srcdoc-frame", via: .udp, script: { frame("f.srcdoc=\"<script>\(peer($0.port))<\\/script>\"") }),
    Vector(name: "webrtc-data-frame", via: .udp, script: { frame("f.src=\"data:text/html,<script>\(peer($0.port))<\\/script>\"") }),
    Vector(name: "webtransport", via: .udp, script: {
        "const t=new WebTransport('https://127.0.0.1:\($0.port)/x',{serverCertificateHashes:[{algorithm:'sha-256',value:new Uint8Array(32)}]});"
            + "t.ready.catch(()=>{});t.closed.catch(()=>{})"
    }),
    Vector(name: "location", page: .move, script: { "setTimeout(()=>{location.href='\($0.url)'},300)" }),
    Vector(name: "meta-refresh", page: .refresh, head: { "<meta http-equiv=refresh content='0;url=\($0.url)'>" }),
    Vector(name: "form", page: .form, body: { "<form id=form action='\($0.url)' method=post></form>" },
           script: { _ in "setTimeout(()=>document.getElementById('form').submit(),300)" }),
    Vector(name: "window-open", page: .window, script: { "setTimeout(()=>{window.popup=String(window.open('\($0.url)'))},300)" }),
    Vector(name: "blank-link", page: .window, body: { "<a id=blank target=_blank href='\($0.url)'>x</a>" },
           script: { _ in "setTimeout(()=>document.getElementById('blank').click(),500)" }),
    // 링크는 이동이 거절돼도 WebKit이 먼저 연결부터 한다. 요청 없는 연결도 세도록 포트를 따로 둔다.
    Vector(name: "link", via: .tcp, page: .link, body: { "<a id=link href='http://127.0.0.1:\($0.port)/link'>x</a>" },
           script: { _ in "setTimeout(()=>document.getElementById('link').click(),300)" }),
    Vector(name: "loose-link", via: .tcp, page: .looseLink, script: {
        "setTimeout(()=>{const a=document.createElement('a');a.href='https://127.0.0.1:\($0.port)/';a.click()},300)"
    }),
]

/// 비공개 설정이나 시스템 기록에 기대야 대조군이 나는 길. 나지 않아도 실패가 아니라 '확인 못 함'이다.
private let mayStaySilent: Set<String> = ["prefetch", "icon", "dns-prefetch"]

/// 한쪽(대조군 또는 격리)의 서버와 페이지.
@MainActor
private final class Side {
    let web: LoopbackServer
    var ports: [String: LoopbackServer] = [:]
    var windows: [NSWindow] = []
    var views: [Vector.Page: WKWebView] = [:]
    let dormant = DormantWebFeatures()

    init() throws {
        web = try LoopbackServer()
        for vector in vectors where vector.via != .path { ports[vector.name] = try LoopbackServer(udp: vector.via == .udp) }
    }

    var servers: [LoopbackServer] { [web] + ports.values }
    var isListening: Bool { servers.allSatisfy { $0.port != 0 } }

    func html(_ page: Vector.Page) -> String {
        let parts = vectors.filter { $0.page == page }.map { vector in
            (vector, Target(url: "http://127.0.0.1:\(web.port)/\(vector.name)", port: ports[vector.name]?.port ?? 0))
        }
        // 한 길이 막혀 오류를 내도 나머지는 시도한다.
        let scripts = parts.map { "try{(()=>{\($0.0.script($0.1))})()}catch(e){}" }.joined(separator: "\n")
        return """
            <!doctype html><html><head>\(parts.map { $0.0.head($0.1) }.joined())</head><body>\(parts.map { $0.0.body($0.1) }.joined())
            <script>\(scripts)
            window.ran = true</script></body></html>
            """
    }

    /// 연결이 난 길.
    var reached: Set<String> {
        Set(vectors.filter { vector in
            ports[vector.name].map { $0.connections > 0 } ?? web.paths.contains("/" + vector.name)
        }.map(\.name))
    }

    func close() {
        views.values.forEach { $0.stopLoading() }
        windows = []
        servers.forEach { $0.stop() }
    }
}

/// 대조군의 새 창을 실제로 연다.
@MainActor
private final class OpenEverything: NSObject, WKUIDelegate {
    var opened: [WKWebView] = []

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 100, height: 100), configuration: configuration)
        opened.append(view)
        return view
    }

    /// 격리가 없는 보통 웹 보기.
    func view() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.uiDelegate = self
        return view
    }
}

@Suite("아티팩트 웹페이지 격리")
@MainActor
struct ArtifactWebIsolationTests {
    @Test func 격리한_페이지는_어느_길로도_바깥에_닿지_못한다() async throws {
        let rules = try #require(await ArtifactWebIsolation.rules())
        let control = try Side(), isolated = try Side()
        let opener = OpenEverything()
        defer { control.close(); isolated.close() }
        #expect(await waitUntil { control.isListening && isolated.isListening })

        var pages: [ArtifactWebPage] = []
        defer { pages.forEach { $0.close() } }
        for kind in Vector.Page.allCases {
            let open = opener.view()
            control.views[kind] = open
            control.windows.append(PretendVisibleWindow.holding(open))
            control.dormant.turnOn(open)
            open.loadHTMLString(control.html(kind), baseURL: URL(string: "http://127.0.0.1:\(control.web.port)/"))

            let page = ArtifactWebPage(rules: rules)
            pages.append(page)
            isolated.views[kind] = page.webView
            isolated.windows.append(PretendVisibleWindow.holding(page.webView))
            isolated.dormant.turnOn(page.webView)
            page.load(isolated.html(kind))
        }

        async let names = nameLookups(rules: rules, opener: opener)
        for page in pages { #expect(await page.finishLoading()) }
        let expected = Set(vectors.map(\.name))
        _ = await waitUntil(timeout: .seconds(8)) { control.reached == expected }
        // 가장 늦은 시도(0.5초 뒤) 뒤에도 넉넉히 기다린다.
        try await Task.sleep(for: .seconds(2))
        let lookups = await names

        // 스크립트는 실제로 돌았고 페이지는 제자리에 있다.
        for page in pages {
            #expect(await WebProbe.read(page.webView, "String(window.ran)") == "true")
            #expect(page.webView.url?.host() == ArtifactWebIsolation.url.host())
        }
        #expect(await WebProbe.read(isolated.views[.window]!, "window.popup") == "null")

        var confirmed = control.reached
        if lookups.control > 0 { confirmed.insert("dns-prefetch") }
        let silent = expected.union(["dns-prefetch"]).subtracting(confirmed).sorted()
        print("웹 격리: 막음 확인 \(confirmed.count)종 \(confirmed.sorted()), 확인 못 함 \(silent.count)종 \(silent)")

        #expect(isolated.reached == [])
        #expect(isolated.servers.map(\.connections).reduce(0, +) == 0)
        #expect(lookups.isolated == 0)
        #expect(Set(silent).isSubset(of: mayStaySilent), "대조군에서 연결이 나야 하는 길이 조용하다: \(silent)")
        withKnownIssue("대조군에서 연결이 나지 않아 막음을 확인하지 못한 길", isIntermittent: true) {
            #expect(silent.isEmpty, "확인 못 함: \(silent)")
        }
    }

    /// `dns-prefetch`는 연결 없이 이름만 묻는다. 대조군과 격리를 차례로 열고 그 사이에 이름을 물은 횟수를 센다.
    private func nameLookups(rules: WKContentRuleList, opener: OpenEverything) async -> (control: Int, isolated: Int) {
        func html(_ name: String) -> String {
            """
            <!doctype html><meta http-equiv=x-dns-prefetch-control content=on>
            <link rel=dns-prefetch href='http://hejo-\(name)-a.localhost'>
            <script>const l=document.createElement('link');l.rel='dns-prefetch';l.href='//hejo-\(name)-b.localhost';document.head.append(l)</script>
            """
        }
        let run = UUID().uuidString.lowercased()
        let start = Date()
        let open = opener.view()
        let openWindow = PretendVisibleWindow.holding(open)
        open.loadHTMLString(html("open-" + run), baseURL: URL(string: "http://127.0.0.1/"))
        try? await Task.sleep(for: .milliseconds(1500))
        let between = Date()
        let page = ArtifactWebPage(rules: rules)
        let pageWindow = PretendVisibleWindow.holding(page.webView)
        page.load(html("shut-" + run))
        try? await Task.sleep(for: .milliseconds(1500))
        let times = await NameLookups.times(process: WebProbe.networkProcessID(open), since: start)
        page.close()
        withExtendedLifetime((openWindow, pageWindow)) {}
        return (times.count { $0 < between }, times.count { $0 >= between })
    }

    @Test func 스크립트는_돌지만_출처와_저장소와_앱_기능이_없다() async throws {
        let page = ArtifactWebPage(rules: try #require(await ArtifactWebIsolation.rules()))
        defer { page.close() }
        page.load("""
            <!doctype html><script>
            const blocked = f => { try { f(); return false } catch (e) { return e.name === 'SecurityError' } };
            window.seen = {
              origin: self.origin, sum: 1 + 2, storage: blocked(() => localStorage.setItem('a', 'b')),
              session: blocked(() => sessionStorage.setItem('a', 'b')), cookie: blocked(() => { document.cookie = 'a=b' }),
              handlers: typeof window.webkit, rtc: typeof RTCPeerConnection, transport: typeof WebTransport,
              dialogs: [String(alert('x')), confirm('x'), prompt('x')],
            };
            delete window.RTCPeerConnection; window.RTCPeerConnection = window.RTCPeerConnection || undefined;
            seen.again = typeof RTCPeerConnection;
            </script>
            """)
        #expect(await page.finishLoading())
        let text = try #require(await WebProbe.read(page.webView, "JSON.stringify(seen)"))
        let seen = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
        #expect(seen == [
            "origin": "null", "sum": 3, "storage": true, "session": true, "cookie": true, "handlers": "undefined",
            "rtc": "undefined", "transport": "undefined", "dialogs": ["undefined", false, NSNull()], "again": "undefined",
        ] as NSDictionary)
        #expect(!page.webView.isInspectable)
        #expect(!page.webView.configuration.websiteDataStore.isPersistent)
        #expect(!ArtifactWebIsolation.preconnects(page.webView.configuration.websiteDataStore))
    }

    @Test func 페이지_안의_그림과_글꼴과_같은_문서_안_이동은_된다() async throws {
        let page = ArtifactWebPage(rules: try #require(await ArtifactWebIsolation.rules()), size: CGSize(width: 300, height: 200))
        defer { page.close() }
        page.load("""
            <!doctype html><img id=pic src="data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='40' height='30'/>">
            <a id=go href='#below'>아래로</a><div style='height:3000px'></div><p id=below>아래</p>
            <script>addEventListener('load', () => document.getElementById('go').click())</script>
            """)
        #expect(await page.finishLoading())
        #expect(await WebProbe.read(page.webView, "document.getElementById('pic').naturalWidth") == "40")
        var moved = false
        for _ in 0..<40 where !moved {
            moved = await WebProbe.read(page.webView, "scrollY > 1000") == "1"
            if !moved { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(moved)
    }

    @Test func 오른쪽_클릭_메뉴에서_바깥으로_나가는_항목을_뺀다() async throws {
        let page = ArtifactWebPage(rules: try #require(await ArtifactWebIsolation.rules()), size: CGSize(width: 300, height: 200))
        defer { page.close() }
        // macOS 27에서 실제 메뉴를 열어 적은 이름들이다.
        let menu = NSMenu()
        for name in [
            "OpenLink", "OpenLinkInNewWindow", "DownloadLinkedFile", "CopyLink", "ShareMenu", "OpenImageInNewWindow", "DownloadImage",
            "CopyImage", "Reload", "LookUp", "Translate", "SearchWeb", "Copy", "Paste", "WritingTools",
        ] {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifier" + name)
            menu.addItem(item)
        }
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        page.webView.willOpenMenu(menu, with: click)
        #expect(menu.items.map(\.title) == ["CopyLink", "CopyImage", "Copy", "Paste"])
    }

    @Test func 잘못된_규칙은_만들어지지_않는다() async {
        #expect(await ArtifactWebIsolation.compile("규칙이 아님") == nil)
    }
}
