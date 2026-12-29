import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 취소를 무시하고 늦게 돌아오는 응답도 시험할 수 있는 합성 그림 대역.
private actor MacFrames {
    private var frames: [MacPreview]
    private(set) var times: [ContinuousClock.Instant] = []
    private var held: CheckedContinuation<MacPreview, Never>?

    init(_ frames: [MacPreview] = []) { self.frames = frames }

    func read() async -> MacPreview {
        times.append(.now)
        if !frames.isEmpty { return frames.removeFirst() }
        return await withCheckedContinuation { held = $0 }
    }

    func release(_ frame: MacPreview) {
        held?.resume(returning: frame)
        held = nil
    }
}

private actor InterruptedPreview {
    let first, next: MacPreview
    let failure: HejoError
    private(set) var calls = 0

    init(_ first: MacPreview, _ next: MacPreview, failure: HejoError) {
        self.first = first
        self.next = next
        self.failure = failure
    }

    func read() throws -> MacPreview {
        calls += 1
        if calls == 1 { return first }
        if calls == 2 { throw failure }
        return next
    }
}

@MainActor
@Suite("서버 맥 미니 모니터 표시")
struct MacPreviewMonitorTests {
    private let target = MacPreviewMonitor.Target(connection: UUID(), topic: "t", delivery: "d")
    private let monitor = MacPreviewMonitor()

    private func frame(
        _ step: Int = 1, action: String = "click", point: String = #"{"x":0.75,"y":0.5}"#,
        width: Int = 8, shield: String = "clear", manual: Bool = false
    ) throws -> MacPreview {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 4, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.bitmapData?.initialize(repeating: 0x62, count: bitmap.bytesPerRow * 4)
        let data = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        let json = """
        {"state":"visible","frame":"\(data.base64EncodedString())","step":\(step),"motion":"\(action)",
        "pointer":\(point),"shield":"\(shield)","manual":\(manual)}
        """
        return try JSONDecoder().decode(MacPreview.self, from: Data(json.utf8))
    }

    private func status(_ state: String, _ more: String = "") throws -> MacPreview {
        try JSONDecoder().decode(MacPreview.self, from: Data(#"{"state":"\#(state)","frame":null\#(more)}"#.utf8))
    }

    private func until(within limit: Duration = .seconds(4), _ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + limit
        while !(await condition()) {
            try #require(ContinuousClock.now < end)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("보이는 일반 채팅은 창이 앞에 있는지와 관계없이 가려짐을 관측한다")
    func visibleBehindOtherWindows() throws {
        // 실제 창을 띄우지 않고 개발실과 짝이 없는 채팅에 관측 뷰가 들어가는지 확인한다.
        let card = DevFlipCard(flip: DevFlipModel(), active: false) { Color.clear.frame(height: 80) }
        let host = ViewProbe.host(card, width: 400)
        func observesVisibility(_ view: NSView) -> Bool {
            if view is DevFlipAnchorView { return true }
            return view.subviews.contains { observesVisibility($0) }
        }
        #expect(observesVisibility(host))
        let source = try SourceFiles.terminalView("MacPreviewView.swift")
        #expect(!source.contains(#"\.appearsActive"#), "활성 창 여부로 미니 모니터를 끄지 않는다")
    }

    @Test("촬영 실패를 보호나 시스템 차단으로 단정하지 않는다")
    func unknownCaptureReason() throws {
        let source = try SourceFiles.terminalView("MacPreviewView.swift")
        #expect(!source.contains("보호된 화면을 가렸어요"))
        #expect(source.contains("macOS가 화면 촬영을 차단했어요"))
    }

    @Test("그림 없는 보호 확인도 1.5초 뒤 만료되며 수동 가리기는 해제할 수 있다")
    func expiredShieldWithoutImage() async throws {
        let blocked = try JSONDecoder().decode(
            MacPreview.self, from: Data(#"{"state":"blocked","frame":null,"shield":"protected","manual":true}"#.utf8))
        let feed = MacFrames([blocked])
        monitor.watch(target, active: true) { await feed.read() }
        defer { monitor.clear() }
        try await until { monitor.shield == .protected }
        try await Task.sleep(for: .milliseconds(1750))
        #expect(monitor.shield == .limited)
        #expect(monitor.image == nil && monitor.manual && monitor.showing)
        await monitor.toggleShield { enabled in
            #expect(!enabled)
            return false
        }
        #expect(!monitor.manual)
        await feed.release(blocked)
    }

    @Test("읽기 시간 초과 때 이전 화면과 차단 표시를 지우고 같은 호출에서 조회만 재시도한다")
    func recoversAfterTimeout() async throws {
        let original = try frame(shield: "protected", manual: true)
        let recovered = try frame(2, action: "watch", point: "null", shield: "limited", manual: true)
        let feed = InterruptedPreview(original, recovered, failure: .connectionFailed(.timeout))
        monitor.watch(target, active: true) { try await feed.read() }
        defer { monitor.clear() }
        try await until { monitor.image != nil }
        try await until { monitor.image == nil }
        #expect(monitor.manual && monitor.showing && monitor.shield != .protected)
        try await Task.sleep(for: .milliseconds(1600))
        #expect(monitor.motion == .watch && monitor.image != nil)
        #expect(await feed.calls >= 3)
    }

    @Test("접근 거절을 일시적 끊김으로 처리하지 않는다")
    func noRetryAfterRefusal() async throws {
        let picture = try frame()
        let feed = InterruptedPreview(picture, picture, failure: .forbidden(ServerMessage(code: "forbidden")))
        monitor.watch(target, active: true) { try await feed.read() }
        defer { monitor.clear() }
        try await until { await feed.calls == 2 }
        try await Task.sleep(for: .milliseconds(1200))
        #expect(await feed.calls == 2)
        #expect(monitor.image == nil && monitor.pointer == nil)
    }

    @Test("공개 도구의 시작과 종료를 구분한다")
    func tool() {
        var action = HejoCore.Activity(id: "a", kind: .tool, name: "computer_use", label: "", state: .running, startedAt: "")
        #expect(MacPreviewMonitor.activeTool(in: [action]) == "a")
        action.name = "terminal"
        #expect(MacPreviewMonitor.activeTool(in: [action]) == "a")
        action.state = .done
        #expect(MacPreviewMonitor.activeTool(in: [action]) == nil)
        action.state = .running
        action.name = "browser_click"
        #expect(MacPreviewMonitor.activeTool(in: [action]) == nil)
    }

    @Test("클릭의 출발점·도착점과 물결, 끌기 시작점, 동작 줄이기, 위치 미확인")
    func motion() throws {
        let previous = CGPoint(x: 0.25, y: 0)
        let time = Date(timeIntervalSince1970: 0)
        let snapshot = try frame()
        let click = try #require(MacPointerMotion(snapshot: snapshot, previous: previous, began: time))
        #expect(click.sample(at: time, reduceMotion: false).point == previous)
        let mid = click.sample(at: time.addingTimeInterval(0.115), reduceMotion: false)
        #expect(abs(mid.point.x - 0.5) < 0.00001 && mid.ripple == nil)
        let after = click.sample(at: time.addingTimeInterval(0.4), reduceMotion: false)
        #expect(after.point == CGPoint(x: 0.75, y: 0.5) && after.ripple != nil)
        #expect(click.sample(at: time.addingTimeInterval(1), reduceMotion: false).ripple == nil)
        let still = click.sample(at: time, reduceMotion: true)
        #expect(still.point == click.end && still.ripple == nil)
        let drag = try frame(action: "drag", point: #"{"x":1,"y":1,"from_x":0,"from_y":0.5}"#)
        let trail = try #require(MacPointerMotion(snapshot: drag, previous: previous, began: time))
        #expect(trail.drag && trail.start == CGPoint(x: 0, y: 0.5))
        #expect(trail.sample(at: time.addingTimeInterval(0.4), reduceMotion: false).ripple == nil)
        let unknown = try frame(point: "null")
        #expect(MacPointerMotion(snapshot: unknown, previous: previous, began: time) == nil)
    }

    @Test("같은 클릭은 한 번만 재생하고 macOS 차단 때 확대 화면까지 지운다")
    func repeatedStepAndBlocked() async throws {
        let click = try frame()
        let blocked = try JSONDecoder().decode(
            MacPreview.self, from: Data(#"{"state":"blocked","frame":null,"shield":"protected","manual":true}"#.utf8))
        let feed = MacFrames([click, click, blocked])
        monitor.watch(target, active: true) { await feed.read() }
        defer { monitor.clear() }
        try await until { monitor.image != nil }
        monitor.enlarged = true
        let start = try #require(monitor.pointer?.began)
        try await until { await feed.times.count == 2 }
        #expect(monitor.pointer?.began == start)
        try await until { monitor.state == .blocked }
        #expect(!monitor.enlarged && monitor.pointer == nil && monitor.image == nil)
        #expect(monitor.manual && monitor.shield == .protected)
        let times = await feed.times
        #expect(times[1] - times[0] >= .milliseconds(330))
        monitor.stopReading()
        #expect(monitor.showing && monitor.manual)
        await monitor.toggleShield { enabled in
            #expect(!enabled)
            return false
        }
        #expect(!monitor.manual && !monitor.showing)
    }

    @Test("수동 보호 요청의 성공은 AI 차단 증거가 아니다. 도구 시작 전에는 초당 한 번만 조회한다")
    func pending() async throws {
        let click = try frame()
        let automatic = try frame(2, action: "type", point: "null", shield: "protected", manual: true)
        let feed = MacFrames([click, automatic])
        monitor.watch(target, active: false) { await feed.read() }
        defer { monitor.clear() }
        try await until { monitor.image != nil }
        await monitor.toggleShield { enabled in
            #expect(enabled && monitor.shield == .pending)
            return true
        }
        #expect(monitor.shield == .pending && monitor.manual)
        try await until { monitor.shield == .protected }
        #expect(monitor.motion == .type && monitor.pointer == nil && monitor.image != nil)
        let times = await feed.times
        #expect(times[1] - times[0] >= .milliseconds(995))
        await monitor.toggleShield { _ in throw CancellationError() }
        #expect(monitor.shield == .limited && monitor.shieldFailed && monitor.manual)
    }

    @Test("호출 종료와 화면 확인을 건너도 같은 답의 마지막 점부터 이동하고, 미확인 클릭 뒤에는 잊는다")
    func betweenTools() async throws {
        let first = try frame()
        let idle = try JSONDecoder().decode(MacPreview.self, from: Data(#"{"state":"idle","frame":null}"#.utf8))
        let watch = try frame(2, action: "watch", point: "null")
        let next = try frame(3, point: #"{"x":0.15,"y":0.5}"#)
        let unknown = try frame(4, point: "null")
        let final = try frame(5)
        monitor.watch(target, active: true) { first }
        defer { monitor.clear() }
        try await until { monitor.pointer != nil }
        let feed = MacFrames([idle, watch, next, unknown, final])
        monitor.watch(target, active: true) { await feed.read() }
        #expect(monitor.image == nil && monitor.pointer == nil)
        try await until { monitor.pointer?.step == 3 }
        #expect(monitor.pointer?.start == CGPoint(x: 0.75, y: 0.5))
        try await until { monitor.pointer?.step == 5 }
        #expect(monitor.pointer?.start == monitor.pointer?.end)
    }

    @Test("화면을 떠나거나 보호된 화면을 받으면 위치를 남기지 않는다")
    func protectedOrAway() async throws {
        let first = try frame()
        let protected = try frame(2, shield: "protected")
        let next = try frame(3, point: #"{"x":0.15,"y":0.5}"#)
        let feed = MacFrames([first, protected, next])
        monitor.watch(target, active: true) { await feed.read() }
        defer { monitor.clear() }
        try await until { monitor.shield == .protected }
        #expect(monitor.image != nil && monitor.pointer == nil)
        try await until { monitor.pointer?.step == 3 }
        #expect(monitor.pointer?.start == monitor.pointer?.end)
        monitor.stopReading(for: target)
        let final = try frame(4)
        monitor.watch(target, active: true) { final }
        try await until { monitor.pointer?.step == 4 }
        #expect(monitor.pointer?.start == monitor.pointer?.end)
    }

    @Test("다른 연결로 바뀌면 이전 응답을 버리고 960픽셀보다 큰 그림은 표시하지 않는다")
    func replaced() async throws {
        let click = try frame()
        let old = MacFrames()
        monitor.watch(target, active: true) { await old.read() }
        defer { monitor.clear() }
        try await until { await old.times.count == 1 }
        let other = MacPreviewMonitor.Target(connection: UUID(), topic: "t", delivery: "d")
        let large = try frame(width: 961)
        let feed = MacFrames([large])
        monitor.watch(other, active: true) { await feed.read() }
        await old.release(click)
        try await until { await feed.times.count == 1 }
        try await Task.sleep(for: .milliseconds(60))
        #expect(!monitor.showing && monitor.image == nil && monitor.pointer == nil)
    }

    @Test("바로 끄면 진행 중 요청을 나중에 받아도 화면이 다시 열리지 않는다")
    func turnOff() async throws {
        let click = try frame()
        let feed = MacFrames([click])
        monitor.watch(target, active: true) { await feed.read() }
        defer { monitor.clear() }
        try await until { await feed.times.count == 2 }
        #expect(monitor.image != nil)
        monitor.turnOff()
        #expect(monitor.image == nil && monitor.pointer == nil)
        await feed.release(click)
        monitor.watch(target, active: true) { await feed.read() }
        try await Task.sleep(for: .milliseconds(380))
        #expect(await feed.times.count == 2)
        #expect(monitor.image == nil && monitor.pointer == nil)
        monitor.allowAfterSettingChange()
        monitor.watch(target, active: true) { click }
        try await until { monitor.image != nil }
    }

    @Test("자동으로 막힌 답도 이어서 하기로 풀고, 풀린 뒤에는 표시를 지운다")
    func automaticRelease() async throws {
        let feed = MacFrames([try status("idle", #","manual":false,"auto":true,"shield":"protected""#)])
        monitor.watch(target, active: false) { await feed.read() }
        defer { monitor.clear() }
        try await until { monitor.auto }
        #expect(monitor.held && !monitor.manual && monitor.showing && monitor.shield == .protected)
        await monitor.toggleShield { enabled in
            #expect(!enabled)
            return false
        }
        #expect(!monitor.held && !monitor.showing)
        await feed.release(try status("idle"))
    }

    @Test("도우미가 없으면 경고 없이 그 답에서는 다시 읽지 않는다")
    func unavailable() async throws {
        let feed = MacFrames([try status("idle", #","available":false"#)])
        monitor.watch(target, active: true) { await feed.read() }
        defer { monitor.clear() }
        try await until { monitor.target == nil }
        monitor.watch(target, active: false) { await feed.read() }
        monitor.watch(target, active: true) { await feed.read() }
        try await Task.sleep(for: .milliseconds(1200))
        #expect(await feed.times.count == 1)
        #expect(!monitor.showing && monitor.shield == .clear)
        let next = MacPreviewMonitor.Target(connection: target.connection, topic: "t", delivery: "next")
        monitor.watch(next, active: true) { await feed.read() }
        try await until { await feed.times.count == 2 }
        await feed.release(try status("idle"))
    }

    @Test("꺼 둔 동안에도 남은 보호를 풀 단추를 보이고 5초에 한 번만 확인한다")
    func releaseWhileOff() async throws {
        let feed = MacFrames([try status("off", #","manual":true,"shield":"limited""#), try status("off")])
        monitor.watch(target, active: true) { await feed.read() }
        defer { monitor.clear() }
        try await until { monitor.manual }
        #expect(monitor.state == .off && monitor.showing && monitor.image == nil)
        monitor.watch(target, active: false) { await feed.read() }
        #expect(monitor.held && monitor.showing, "도구가 바뀌어도 단추는 남는다")
        try await until(within: .seconds(15)) { !monitor.held }
        #expect(!monitor.showing)
        let times = await feed.times
        #expect(times[1] - times[0] >= .milliseconds(4990))
    }

    @Test("바로 끄기 뒤에도 풀 단추는 남고, 저장이 확인된 때만 상태를 다시 읽는다", arguments: [false, true])
    func turnOffKeepsRelease(saved: Bool) async throws {
        let feed = MacFrames([try frame(shield: "protected", manual: true), try status("off", #","manual":true,"shield":"limited""#)])
        monitor.watch(target, active: true) { await feed.read() }
        defer { monitor.clear() }
        try await until { monitor.image != nil }
        monitor.turnOff()
        #expect(monitor.image == nil && monitor.held && monitor.showing)
        monitor.watch(target, active: false) { await feed.read() }
        if saved { monitor.confirmOff(for: target) }
        #expect(monitor.image == nil && monitor.held && monitor.showing)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(await feed.times.count == 1)
        await monitor.toggleShield { enabled in
            #expect(!enabled)
            return false
        }
        #expect(!monitor.held && !monitor.showing)
        guard saved else { return }
        try await until(within: .seconds(15)) { monitor.state == .off && monitor.manual }
        let times = await feed.times
        #expect(times[1] - times[0] >= .milliseconds(4990))
    }

    @Test("도구 호출 사이의 빈틈에는 확대를 유지하되 그림은 지우고, 화면을 떠나면 닫는다")
    func zoomAcrossGap() async throws {
        let first = try frame(), idle = try status("idle"), next = try frame(2), last = try frame(3)
        monitor.watch(target, active: true) { first }
        defer { monitor.clear() }
        try await until { monitor.image != nil }
        monitor.enlarged = true
        let feed = MacFrames([idle, next, idle])
        monitor.watch(target, active: true) { await feed.read() }
        #expect(monitor.image == nil && monitor.pointer == nil && monitor.enlarged)
        try await until { monitor.image != nil }
        #expect(monitor.enlarged)
        monitor.stopReading(for: target)
        #expect(!monitor.enlarged)
        monitor.watch(target, active: false) { last }
        try await until { monitor.image != nil }
        monitor.enlarged = true
        monitor.turnOff()
        #expect(!monitor.enlarged && monitor.image == nil)
    }

    @Test("다음 화면이 5초 동안 없으면 확대를 닫는다")
    func zoomGapExpires() async throws {
        let first = try frame(), idle = try status("idle")
        monitor.watch(target, active: true) { first }
        defer { monitor.clear() }
        try await until { monitor.image != nil }
        monitor.enlarged = true
        let start = ContinuousClock.now
        monitor.watch(target, active: false) { idle }
        try await until(within: .seconds(15)) { !monitor.enlarged }
        #expect(ContinuousClock.now - start >= .milliseconds(4990))
        #expect(!monitor.showing)
    }
}
