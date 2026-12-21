// 채팅 목록 스크롤 측정(작업 449b53df 인계서 5.1절 T-1).
// 메시지 100개를 실제 창에 띄우고 40pt씩 위로 300걸음, 아래로 300걸음 옮기며 걸음마다 메인 스레드가 일한 시간을 잰다.
// 시간은 기기 부하에 흔들리므로 단정문으로 막지 않고 `SCROLL-PERF` 줄로 출력한다(기준 커밋과 변경본을 번갈아 재서 비교).
// 이동 거리·걸음 수 같은 측정 유효성만 단정문으로 막는다.
import AppKit
import QuartzCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite(.serialized) @MainActor struct ChatScrollPerformanceTests {
    static let stepsPerDirection = 300
    static let stepDistance: CGFloat = 40

    /// 직원 답(짝수 순번)은 제목·문단·목록·인용·번호 목록을 담고, 4번째마다 코드, 6번째마다 표가 든다.
    static func body(_ seq: Int) -> String {
        if seq % 2 == 1 { return "질문 \(seq): 이 부분을 어떻게 고치면 좋을지 자세히 알려 줘. `config.yaml`도 봐 줘." }
        var text = "## 답 \(seq) 요약\\n\\n먼저 **핵심**부터 말하면 `render()` 경로가 두 번 불립니다. 자세한 설명은 아래와 같습니다. 문단이 충분히 길어야 줄바꿈 계산이 실제와 비슷해지므로 문장을 몇 개 더 붙입니다. 한국어와 English가 섞인 문장도 넣습니다.\\n\\n"
        text += "- 첫째 항목: 설정 파일을 확인합니다\\n- 둘째 항목: **굵은 글**과 *기울임*과 `코드`\\n  - 안쪽 항목 하나\\n  - 안쪽 항목 둘\\n- 셋째 항목: [링크](https://example.com/a)\\n\\n"
        if seq % 4 == 0 { text += "```swift\\nfunc render(_ items: [Item]) -> some View {\\n    ForEach(items) { item in\\n        Row(item: item)\\n    }\\n}\\n```\\n\\n" }
        if seq % 6 == 0 { text += "| 항목 | 전 | 후 |\\n| --- | --- | --- |\\n| 해석 | 12 | 3 |\\n| 배치 | 40 | 11 |\\n| 그리기 | 7 | 7 |\\n\\n" }
        text += "> 참고: 이 값은 시험용입니다.\\n\\n1. 순서 하나\\n2. 순서 둘\\n3. 순서 셋\\n\\n마지막 문단입니다. 여기까지 읽었다면 다음 단계로 넘어가도 됩니다."
        return text
    }

    static func install(_ server: MockHejoServer) {
        let page = Fixture.page((1...100).map { Fixture.message("m\($0)", topic: "topic_b", seq: $0, user: $0 % 2 == 1, text: body($0)) })
        server.plugin("GET", "/topics/topic_b/messages") { _ in .ok(page) }
    }

    static func messageScrollView(_ view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 1000 { return scroll }
        for child in view.subviews { if let found = messageScrollView(child) { return found } }
        return nil
    }

    /// 메인 실행 루프가 깨어 있던 시간의 누적(깨어남부터 다시 잠듦까지). 잠들 때 한 번에 더해진다.
    final class AwakeClock {
        private(set) var total: CFTimeInterval = 0
        private var wokeAt: CFTimeInterval?
        private var observer: CFRunLoopObserver?

        init() {
            let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
            observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [unowned self] _, activity in
                let now = CACurrentMediaTime()
                if activity == .afterWaiting {
                    wokeAt = now
                } else if let woke = wokeAt {
                    total += now - woke
                    wokeAt = nil
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }

        func stop() {
            if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            observer = nil
        }
    }

    @Test func scrollStepTimes() async throws {
        let h = await TerminalHarness.make { Self.install($0) }
        defer { h.cleanup() }
        NSApplication.shared.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1280, height: 768), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TerminalRootView(model: h.model))
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try? await Task.sleep(for: .milliseconds(300))
        await h.model.perform(.selectTopic("topic_b"))
        let model = h.model
        try #require(await waitUntil { model.messages.hasLoadedInitialPage && model.messages.items.count == 100 })
        try #require(await waitUntil(timeout: .seconds(10)) { Self.messageScrollView(window.contentView) != nil }, "메시지 목록 스크롤 뷰를 찾지 못했다")
        let scroll = try #require(Self.messageScrollView(window.contentView))
        let document = try #require(scroll.documentView)
        // 맨 아래 정착과 게으른 목록의 높이 보정이 끝나기를 기다린다.
        func room() -> CGFloat { document.frame.height - scroll.contentView.bounds.height }
        func offset() -> CGFloat { scroll.contentView.bounds.origin.y }
        try #require(await waitUntil(timeout: .seconds(10)) { room() > 0 && offset() / room() > 0.98 }, "목록이 맨 아래에 정착하지 않았다")
        try? await Task.sleep(for: .milliseconds(1500))

        let travel = CGFloat(Self.stepsPerDirection) * Self.stepDistance
        try #require(room() >= travel, "문서가 짧아 \(travel)pt를 움직일 수 없다(여유 \(room()))")

        let clock = AwakeClock()
        defer { clock.stop() }
        var times: [Double] = []           // 걸음 시간(ms), 위 300 + 아래 300
        var moved: [CGFloat] = []          // 걸음마다 실제 이동(pt, 부호 포함)
        var readings: [CFTimeInterval] = []
        for direction in [CGFloat(-1), 1] {
            for _ in 0..<Self.stepsPerDirection {
                readings.append(clock.total)            // 걸음 시작 읽기
                let before = offset()
                scroll.contentView.scroll(to: CGPoint(x: scroll.contentView.bounds.origin.x, y: before + direction * Self.stepDistance))
                scroll.reflectScrolledClipView(scroll.contentView)
                window.displayIfNeeded()
                moved.append(offset() - before)
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
        // 마지막 걸음을 닫는다: 한 번 더 쉬고 읽는다.
        try? await Task.sleep(for: .milliseconds(12))
        readings.append(clock.total)
        for index in 0..<(readings.count - 1) { times.append((readings[index + 1] - readings[index]) * 1000) }

        // 측정 유효성.
        let steps = Self.stepsPerDirection
        try #require(times.count == steps * 2 && moved.count == steps * 2)
        let up = moved[..<steps], down = moved[steps...]
        #expect(up.allSatisfy { abs($0 + Self.stepDistance) < 0.5 }, "위로 걸음이 40pt씩 움직이지 않았다")
        #expect(down.allSatisfy { abs($0 - Self.stepDistance) < 0.5 }, "아래로 걸음이 40pt씩 움직이지 않았다")
        #expect(abs(up.reduce(0, +) + travel) < 1 && abs(down.reduce(0, +) - travel) < 1, "방향별 이동 합이 \(travel)pt가 아니다")
        #expect(times.allSatisfy { $0 >= 0 })

        let total = times.reduce(0, +)
        let maximum = times.max() ?? 0
        let over = times.filter { $0 > 16.6 }.count
        let upTotal = times[..<steps].reduce(0, +), downTotal = times[steps...].reduce(0, +)
        print(String(
            format: "SCROLL-PERF total=%.1fms max=%.1fms over16.6=%d steps=%d up=%.1fms down=%.1fms mean=%.2fms",
            total, maximum, over, times.count, upTotal, downTotal, total / Double(times.count)))
    }
}
