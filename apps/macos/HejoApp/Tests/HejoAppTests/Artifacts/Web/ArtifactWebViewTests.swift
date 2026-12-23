import AppKit
import SwiftUI
import Testing
import WebKit
@testable import HejoApp

@MainActor @Observable
private final class PageProps {
    var html: String
    var zoom = 100
    var isShown = true
    /// 화면을 다시 그리게 하는 값.
    var tick = 0

    init(_ html: String) { self.html = html }
}

private struct PageHost: View {
    let props: PageProps
    var rules: @MainActor () async -> WKContentRuleList? = ArtifactWebIsolation.rules

    var body: some View {
        VStack(spacing: 0) {
            Text("\(props.tick)")
            if props.isShown { ArtifactWebView(html: props.html, zoom: props.zoom, rules: rules) }
        }
    }
}

/// 실제 창에 띄운 아티팩트 웹페이지.
@MainActor
private final class PageRig {
    let props: PageProps
    let window: NSWindow

    init(_ html: String, rules: @escaping @MainActor () async -> WKContentRuleList? = ArtifactWebIsolation.rules) {
        props = PageProps(html)
        NSApplication.shared.finishLaunching()
        window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "hejo.test.web." + UUID().uuidString
        let root = PageHost(props: props, rules: rules).environment(\.palette, TerminalPalette.make(isDark: true))
        window.contentView = NSHostingView(rootView: root)
        window.orderFront(nil)
    }

    var webViews: [WKWebView] { WebProbe.webViews(in: window.contentView) }

    /// 스크립트까지 돈 웹 보기. 새 웹 보기의 첫 빈 문서도 '다 열림'이라고 답하므로 주소까지 본다.
    func loaded(_ ready: String = "location.host === 'artifact.invalid' && document.readyState === 'complete'") async -> WKWebView? {
        for _ in 0..<200 {
            if let web = webViews.first, await WebProbe.read(web, ready) == "1" { return web }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    func close() {
        window.contentView = nil
        window.orderOut(nil)
        window.close()
    }
}

@Suite("아티팩트 웹페이지 보기", .oneWindow)
@MainActor
struct ArtifactWebViewTests {
    @Test func 규칙을_만들지_못하면_웹_보기_없이_코드만_보인다() async throws {
        let html = "<!doctype html><script>window.ran = 1</script><p>본문</p>"
        let rig = PageRig(html, rules: { await ArtifactWebIsolation.compile("규칙이 아님") })
        defer { rig.close() }
        #expect(await waitUntil { !WebProbe.all(NSTextView.self, in: rig.window.contentView).isEmpty })
        #expect(rig.webViews.isEmpty)
        #expect(WebProbe.all(NSTextView.self, in: rig.window.contentView).map(\.string) == [html])
        #expect(StudioViewLabels.collect(rig.window).contains("안전하게 열 수 없어 코드만 보여요"))
    }

    @Test func 다시_그려져도_누른_상태가_남고_내용이_바뀌면_새로_연다() async throws {
        let rig = PageRig("<!doctype html><script>window.pressed = 0</script>첫째")
        defer { rig.close() }
        let first = try #require(await rig.loaded())
        #expect(rig.webViews.count == 1)
        _ = await WebProbe.read(first, "window.pressed = 7")

        rig.props.zoom = 150
        rig.props.tick += 1
        #expect(await waitUntil { first.pageZoom == 1.5 })
        #expect(rig.webViews.first === first)
        #expect(await WebProbe.read(first, "window.pressed") == "7")

        let firstProcess = WebProbe.processID(first)
        rig.props.html = "<!doctype html><script>window.second = true</script>둘째"
        let second = try #require(await rig.loaded("window.second === true"))
        #expect(second !== first)
        #expect(rig.webViews.count == 1)
        #expect(second.pageZoom == 1.5)
        #expect(await waitUntil { !WebProbe.isAlive(firstProcess) })
    }

    @Test func 한_페이지를_닫아도_다른_페이지는_그대로다() async throws {
        let left = PageRig("<!doctype html>왼쪽"), right = PageRig("<!doctype html>오른쪽")
        defer { left.close(); right.close() }
        let gone = try #require(await left.loaded()), stays = try #require(await right.loaded())
        let process = WebProbe.processID(gone)
        #expect(process > 0)
        #expect(process != WebProbe.processID(stays))
        left.props.isShown = false
        #expect(await waitUntil { left.webViews.isEmpty && !WebProbe.isAlive(process) })
        #expect(await WebProbe.read(stays, "document.body.innerText") == "오른쪽")
    }

    @Test func 웹_프로세스가_죽으면_다시_열기_단추로_새로_연다() async throws {
        let rig = PageRig("<!doctype html>본문")
        defer { rig.close() }
        let web = try #require(await rig.loaded())
        let process = WebProbe.processID(web)
        try #require(process > 0)
        kill(process, SIGKILL)
        #expect(await waitUntil { rig.webViews.isEmpty })
        var button: StudioViewLabels.Node?
        #expect(await waitUntil {
            button = StudioViewLabels.nodes(rig.window).first { $0.identifier == "artifact.web.reopen" }
            return button != nil
        })
        #expect(button?.label == "다시 열기")
        let target = try #require(button).element
        #expect(inNestedRunLoop { AXUIElementPerformAction(target, kAXPressAction as CFString) } == .success)
        let again = try #require(await rig.loaded())
        #expect(again !== web)
        #expect(await WebProbe.read(again, "document.body.innerText") == "본문")
    }

    @Test func 끝없이_도는_스크립트가_앱을_멈추지_않고_닫으면_사라진다() async throws {
        let rig = PageRig("<!doctype html>본문<script>setTimeout(() => { while (true) {} }, 200)</script>")
        defer { rig.close() }
        #expect(await waitUntil { !rig.webViews.isEmpty })
        let web = try #require(rig.webViews.first)
        #expect(await waitUntil { WebProbe.processID(web) > 0 })
        let process = WebProbe.processID(web)
        try await Task.sleep(for: .milliseconds(800))

        // 페이지가 도는 동안에도 앱은 답한다: 다시 그리고, 확대하고, 메인 스레드가 오래 막히지 않는다.
        var slowest = Duration.zero
        for step in 0..<20 {
            let start = ContinuousClock.now
            rig.props.zoom = 100 + step
            rig.props.tick += 1
            rig.window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            slowest = max(slowest, ContinuousClock.now - start)
        }
        #expect(slowest < .seconds(2))
        #expect(WebProbe.isAlive(process))

        rig.props.isShown = false
        #expect(await waitUntil { rig.webViews.isEmpty && !WebProbe.isAlive(process) })
    }
}
