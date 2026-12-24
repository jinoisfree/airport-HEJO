import AppKit
import HejoCore
import Observation
import Testing
@testable import HejoApp

/// 시험용 화면 연결. 연 연결과 아직 닫히지 않은 연결 수를 센다(종료 알림은 아무 스레드에서 온다).
private final class StreamLog: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [AsyncThrowingStream<BrowserPreviewEvent, Error>.Continuation] = []
    private var openNow = 0
    private(set) var maxOpen = 0
    private(set) var opened: [(control: Bool, small: Bool)] = []

    var count: Int { lock.withLock { continuations.count } }
    var open: Int { lock.withLock { openNow } }
    var smalls: [Bool] { lock.withLock { opened.map(\.small) } }
    var controls: [Bool] { lock.withLock { opened.map(\.control) } }

    func make(_ control: BrowserPreviewControl?, _ small: Bool) -> AsyncThrowingStream<BrowserPreviewEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream<BrowserPreviewEvent, Error>.makeStream()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.openNow -= 1 }
        }
        lock.withLock {
            continuations.append(continuation)
            opened.append((control != nil, small))
            openNow += 1
            maxOpen = max(maxOpen, openNow)
        }
        return stream
    }

    @discardableResult
    func yield(_ index: Int, _ event: BrowserPreviewEvent) -> AsyncThrowingStream<BrowserPreviewEvent, Error>.Continuation.YieldResult {
        lock.withLock { continuations[index] }.yield(event)
    }

    func fail(_ index: Int, _ error: Error) { lock.withLock { continuations[index] }.finish(throwing: error) }
    func finish(_ index: Int) { lock.withLock { continuations[index] }.finish() }
}

/// 관측 변경 횟수(변경 알림은 아무 스레드에서 올 수 있다).
private final class ChangeCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}

@MainActor
@Suite("헤드 브라우저 미리보기 표시")
struct BrowserPreviewTests {
    @Test("연속 휠은 같은 위치·방향만 합치고 새 그림 전에 순차로 보낸다", arguments: ["apply", "rotate"])
    func continuousWheel(_ action: String) async throws {
        let preview = try await manualPreview()
        defer { preview.clear() }
        let proof = String(repeating: "c", count: 32)
        func show(_ id: String, _ seq: Int, rotate: Bool = false) async {
            await preview.refreshFrame {
                BrowserPreviewFrame(jpeg: try jpeg(), profile: "atlas", frameID: id, width: 1280, height: 720,
                                    scrollID: rotate ? String(repeating: "d", count: 32) : proof, scrollSeq: seq)
            }
        }
        await show("frm_a.3", 0)
        let point = CGPoint(x: 0.25, y: 0.75)
        var distances: [Int] = []
        var frames: [String] = []
        let gate = SecureInputGate()
        defer { gate.open() }
        func input(_ event: SecureInputCenter.ScreenInput) -> Bool {
            preview.enqueue(event, documentID: "frm_a", sendWheel: { id, seq, distance, location in
                distances.append(distance)
                #expect(id == proof && seq == distances.count && location == point)
                await gate.wait()
            }, send: { id, _ in frames.append(id) })
        }
        try #require(input(.wheel(20, point)))
        try #require(await waitUntil { distances == [20] })
        try #require(input(.wheel(30, point)))
        try #require(input(.wheel(40, point)))
        try #require(input(.wheel(-10, point)))
        try #require(input(.key("Enter")))
        // 스크롤이 반영된 입력 가능한 화면 전에는 클릭을 받지 않는다.
        #expect(!input(.click(point)))
        #expect(preview.actionsEnabled && preview.displayedImage != nil)
        if action == "rotate" { await show("frm_a.4", 0, rotate: true) }
        gate.open()
        if action == "rotate" {
            try #require(await waitUntil { !preview.draining })
            #expect(distances == [20] && frames.isEmpty)
            return
        }
        try #require(await waitUntil { distances == [20, 70, -10] })
        await show("frm_a.4", 2)
        #expect(frames.isEmpty)
        await show("frm_a.5", 3)
        try #require(await waitUntil { !preview.draining })
        #expect(frames == ["frm_a.5"])
        let accepted = preview.enqueue(.text("a"), documentID: "frm_a", send: { id, _ in frames.append(id) })
        #expect(accepted)
        await show("frm_a.6", 0, rotate: true)
        try #require(await waitUntil { !preview.draining })
        #expect(frames == ["frm_a.5", "frm_a.6"])
    }

    @Test("스크롤 반영 순번은 표시 전용 그림으로도 오지만 클릭·키는 입력 가능한 그림에서만 보낸다")
    func displayFramesCarryScrollButNotInput() async throws {
        let preview = try await manualPreview()
        defer { preview.clear() }
        let proof = String(repeating: "c", count: 32)
        await preview.refreshFrame {
            BrowserPreviewFrame(jpeg: try jpeg(), profile: "atlas", frameID: "frm_a.3", width: 1280, height: 720,
                                scrollID: proof, scrollSeq: 0)
        }
        let point = CGPoint(x: 0.5, y: 0.5)
        var wheels: [Int] = []
        var frames: [String] = []
        func input(_ event: SecureInputCenter.ScreenInput) -> Bool {
            preview.enqueue(event, documentID: "frm_a", sendWheel: { _, seq, _, _ in wheels.append(seq) },
                            send: { id, _ in frames.append(id) })
        }
        try #require(input(.wheel(20, point)))
        try #require(await waitUntil { wheels == [1] && !preview.draining })
        // 움직이는 동안의 표시 전용 그림: 순번 1이 반영돼도 입력 가능한 그림이 아니므로 클릭·키를 보내지 않는다.
        await preview.refreshFrame { BrowserPreviewFrame(display: try jpeg(), profile: "atlas", width: 1280, height: 720,
                                                         scrollID: proof, scrollSeq: 1) }
        #expect(preview.frameID == nil && !preview.verified && preview.actionsEnabled && preview.directTouch)
        #expect(!input(.click(point)))
        // 표시 전용 그림 중에도 휠은 이어서 보낸다.
        try #require(input(.wheel(10, point)))
        try #require(await waitUntil { wheels == [1, 2] })
        try #require(input(.key("Tab")))
        try await Task.sleep(for: .milliseconds(30))
        #expect(frames.isEmpty)
        await preview.refreshFrame {
            BrowserPreviewFrame(jpeg: try jpeg(), profile: "atlas", frameID: "frm_a.4", width: 1280, height: 720,
                                scrollID: proof, scrollSeq: 2)
        }
        try #require(await waitUntil { frames == ["frm_a.4"] && !preview.draining })
    }

    @Test("표시 전용 그림에서 누른 클릭은 다음 입력 가능한 그림의 식별자로 한 번만 보낸다")
    func clickOnDisplayWaitsForVerifiedFrame() async throws {
        let preview = try await manualPreview()
        defer { preview.clear() }
        await preview.refreshFrame { BrowserPreviewFrame(display: try jpeg(), profile: "atlas", width: 1280, height: 720) }
        #expect(preview.actionsEnabled && !preview.verified && preview.documentID == "frm_a")
        var sent: [String] = []
        let accepted = preview.enqueue(.click(CGPoint(x: 0.5, y: 0.5)), documentID: "frm_a",
                                       send: { id, _ in sent.append(id) })
        #expect(accepted)
        try await Task.sleep(for: .milliseconds(30))
        #expect(sent.isEmpty && preview.draining)
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.3") }
        try #require(await waitUntil { !preview.draining })
        #expect(sent == ["frm_a.3"])
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.4") }
        try await Task.sleep(for: .milliseconds(30))
        #expect(sent == ["frm_a.3"])
    }

    @Test func enlargedReadersCloseBeforeControlChanges() async throws {
        let preview = BrowserPreview()
        #expect(preview.takeUnavailableReason != nil)
        let log = StreamLog()
        func watch() async {
            await preview.watch(enlarged: true) { log.make($0, $1) }
        }
        let read = Task { await watch() }
        defer { read.cancel() }
        try #require(await waitUntil { log.count == 1 })
        log.yield(0, .frame(try interactiveFrame(id: "frm_a.1")))
        try #require(await waitUntil { preview.frameID == "frm_a.1" })
        #expect(preview.takeUnavailableReason == nil)
        preview.paused = true
        #expect(preview.takeUnavailableReason != nil)
        await read.value
        preview.paused = false
        let reread = Task { await watch() }
        defer { reread.cancel() }
        try #require(await waitUntil { log.count == 2 })
        log.yield(1, .frame(try interactiveFrame(id: "frm_a.1")))
        try #require(await waitUntil { preview.takeUnavailableReason == nil })
        var takes = 0
        let proof = BrowserPreviewControl(topicID: "top_1", deliveryID: "dlv_1")
        await preview.takeControl(proof) { id, _ in
            guard case .terminated = log.yield(1, .alive) else {
                Issue.record("권한 인계 전에 이전 연결이 열려 있음")
                return
            }
            takes += 1
            #expect(id == "frm_a.1")
        }
        await reread.value
        let manual = Task { await watch() }
        defer { manual.cancel() }
        try #require(await waitUntil { log.count == 3 })
        log.yield(2, .frame(try interactiveFrame(id: "frm_a.2")))
        try #require(await waitUntil { preview.directTouch })
        await preview.takeControl(proof) { _, _ in takes += 1 }
        #expect(takes == 1)
        log.yield(2, .frame(try interactiveFrame(id: "frm_a.3")))
        try #require(await waitUntil { preview.frameID == "frm_a.3" })
        await preview.releaseControl { _ in
            guard case .terminated = log.yield(2, .alive) else {
                Issue.record("권한 반환 전에 조작 연결이 열려 있음")
                return
            }
        }
        await manual.value
        #expect(log.controls == [false, false, true])
        #expect(log.smalls == [false, false, false])
        #expect(preview.control == nil && !preview.actionsEnabled)
        #expect(log.maxOpen == 1)
    }

    // AC-08b: 작은 화면 ↔ 확대 전환 때 같은 (주제, 전달)의 연결은 동시에 하나 이하이고 마지막 그림을 유지한다.
    @Test("확대 전환은 이전 연결을 닫고 새로 열며 그동안 마지막 그림을 유지한다", arguments: [true, false])
    func sizeSwitchKeepsOneStream(_ cancelFirst: Bool) async throws {
        let preview = BrowserPreview()
        let log = StreamLog()
        preview.wait = { _ in try await Task.sleep(for: .seconds(3600)) }
        let small = Task { await preview.watch(enlarged: false) { log.make($0, $1) } }
        try #require(await waitUntil { log.count == 1 })
        log.yield(0, .frame(try interactiveFrame(id: "frm_a.1")))
        try #require(await waitUntil { preview.frameID == "frm_a.1" })
        let image = try #require(preview.displayedImage)
        // SwiftUI의 `.task(id:)`가 하는 일: 이전 작업을 취소하고 새 작업을 시작한다(순서는 정해져 있지 않다).
        if cancelFirst { small.cancel() }
        let large = Task { await preview.watch(enlarged: true) { log.make($0, $1) } }
        if !cancelFirst { small.cancel() }
        try #require(await waitUntil { log.count == 2 })
        #expect(log.maxOpen == 1)
        #expect(log.smalls == [true, false])
        #expect(preview.displayedImage === image && preview.hasImage)
        log.yield(1, .frame(try interactiveFrame(id: "frm_a.2")))
        try #require(await waitUntil { preview.frameID == "frm_a.2" })
        large.cancel()
        await large.value
        await small.value
        try #require(await waitUntil { log.open == 0 })
        #expect(log.maxOpen == 1)
    }

    // AC-08c: 접기·일시정지하면 화면을 떠나지 않아도 연결을 바로 닫는다.
    @Test("접기·일시정지하면 화면 연결을 닫고 일시정지 중에는 마지막 그림만 보인다", arguments: ["collapse", "pause"])
    func collapseAndPauseCloseStream(_ action: String) async throws {
        let preview = BrowserPreview()
        let log = StreamLog()
        let watch = Task { await preview.watch(enlarged: false) { log.make($0, $1) } }
        defer { watch.cancel() }
        try #require(await waitUntil { log.count == 1 })
        log.yield(0, .frame(try interactiveFrame(id: "frm_a.1")))
        try #require(await waitUntil { preview.hasImage })
        let started = ContinuousClock.now
        if action == "collapse" { preview.toggleCollapse() } else { preview.paused = true }
        try #require(await waitUntil { log.open == 0 })
        #expect(ContinuousClock.now - started < .seconds(1))
        await watch.value
        #expect(!preview.streaming)
        #expect(log.count == 1)
        if action == "pause" {
            #expect(preview.hasImage && !preview.actionsEnabled)
        } else {
            #expect(!preview.hasImage)
        }
    }

    @Test func queuedInputWaitsForUnusedFrameAndReleaseWaitsForInFlightInput() async throws {
        let preview = try await manualPreview()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        var events: [String] = []
        let send: @MainActor (String, SecureInputCenter.ScreenInput) async throws -> Void = { id, event in
            switch event {
            case .key(let key): events.append(key + id)
            case .text(let text):
                events.append(text + id)
                for await _ in gate.stream { break }
                events.append("sent")
            default: Issue.record("다른 입력이 전달됨")
            }
        }
        let tab = preview.enqueue(.key("Tab"), documentID: "frm_a", send: send)
        let text = preview.enqueue(.text("test"), documentID: "frm_a", send: send)
        #expect(tab && text)
        try #require(await waitUntil { !events.isEmpty })
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.2") }
        #expect(events == ["Tabfrm_a.2"])
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.3") }
        try #require(await waitUntil { events.count == 2 })
        let release = Task { await preview.releaseControl { _ in events.append("released") } }
        try #require(await waitUntil { preview.busy || events.contains("released") })
        #expect(events == ["Tabfrm_a.2", "testfrm_a.3"])
        gate.continuation.finish()
        await release.value
        #expect(events == ["Tabfrm_a.2", "testfrm_a.3", "sent", "released"])
    }

    // AC-12: 연결이 끊기거나 레코드가 잘리면 그림·대기 입력을 버리고 같은 증명으로 조회만 다시 한다. 입력 재전송 0건.
    @Test("연결 오류 뒤 같은 증명으로 다시 연결하고 대기 입력은 다시 보내지 않는다", arguments: ["lost", "truncated"])
    func reconnectKeepsProofAndDropsPendingInput(_ failure: String) async throws {
        let preview = try await manualPreview()
        let log = StreamLog()
        var waits: [Duration] = []
        preview.wait = { waits.append($0) }
        let watcher = Task { await preview.watch(enlarged: true) { log.make($0, $1) } }
        defer { watcher.cancel() }
        try #require(await waitUntil { log.count == 1 })
        log.yield(0, .frame(try interactiveFrame(id: "frm_a.3")))
        try #require(await waitUntil { preview.frameID == "frm_a.3" })
        var sends = 0
        let send: @MainActor (String, SecureInputCenter.ScreenInput) async throws -> Void = { _, _ in sends += 1 }
        let first = preview.enqueue(.key("Tab"), documentID: "frm_a", send: send)
        let second = preview.enqueue(.text("test"), documentID: "frm_a", send: send)
        #expect(first && second)
        try #require(await waitUntil { sends > 0 })
        log.fail(0, failure == "lost" ? URLError(.networkConnectionLost) : HejoError.decoding("화면 응답이 도중에 끊겼다"))
        try #require(await waitUntil { !preview.draining && !preview.directTouch })
        try #require(await waitUntil { log.count == 2 })
        if failure == "truncated" { #expect(!preview.hasImage) }
        log.yield(1, .frame(try interactiveFrame(id: "frm_a.4")))
        try #require(await waitUntil { preview.frameID == "frm_a.4" })
        try await Task.sleep(for: .milliseconds(30))
        #expect(log.controls == [true, true] && sends == 1 && preview.directTouch && preview.control != nil)
        #expect(waits == [failure == "lost" ? .milliseconds(300) : .milliseconds(1500)])
        watcher.cancel()
        await watcher.value
    }

    private func manualPreview() async throws -> BrowserPreview {
        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.1") }
        #expect(!preview.directTouch)
        let proof = BrowserPreviewControl(topicID: "top_1", deliveryID: "dlv_1")
        await preview.takeControl(proof) { id, _ in
            #expect(id == "frm_a.1")
            #expect(!preview.actionsEnabled && preview.control == nil)
        }
        #expect(preview.control != nil && !preview.directTouch && preview.frame == nil)
        #expect(preview.displayedImage != nil && preview.frameID == nil && !preview.actionsEnabled)
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.2") }
        #expect(preview.directTouch && preview.actionsEnabled)
        return preview
    }

    @Test func controlIsExplicitAndManualFramesAreNeverArchived() async throws {
        let preview = try await manualPreview()
        var releases = 0
        await preview.releaseControl { _ in
            #expect(!preview.directTouch && preview.frame == nil)
            releases += 1
        }
        await preview.releaseControl { _ in releases += 1 }
        #expect(releases == 1)
        #expect(preview.control == nil && !preview.actionsEnabled)
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.3") }
        #expect(!preview.directTouch)
        #expect(preview.finish() == nil)
    }

    @Test func controlSurvivesTemporaryReadErrorsButNotStaleProof() async throws {
        let preview = try await manualPreview()
        await preview.refreshFrame { throw URLError(.timedOut) }
        #expect(preview.control != nil && !preview.actionsEnabled && preview.polling)
        await preview.refreshFrame { nil }
        #expect(preview.control != nil && !preview.directTouch)
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.3") }
        #expect(preview.directTouch && preview.actionsEnabled)
        await preview.refreshFrame {
            throw HejoError.conflict(.other, ServerMessage(code: "preview_stale", message: "m"))
        }
        #expect(preview.control == nil && !preview.directTouch && preview.frame == nil)
        #expect(preview.finish() == nil)
    }

    @Test func failedInputIsNotReplayedAfterReconnecting() async throws {
        let preview = try await manualPreview()
        var sends = 0
        let send: @MainActor (String, SecureInputCenter.ScreenInput) async throws -> Void = { _, _ in
            sends += 1
            throw URLError(.timedOut)
        }
        let first = preview.enqueue(.key("Tab"), documentID: "frm_a", send: send)
        let second = preview.enqueue(.text("test"), documentID: "frm_a", send: send)
        #expect(first && second)
        while preview.draining { await Task.yield() }
        #expect(preview.control != nil && !preview.actionsEnabled)
        #expect(preview.displayedImage != nil && preview.frameID == nil)
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.3") }
        #expect(sends == 1 && preview.control != nil && preview.directTouch)
        #expect(preview.notice != nil)
    }

    @Test func transientReadFreezesOnlyUntilNextRead() async throws {
        let preview = BrowserPreview()
        let idle = preview.pollDelay(enlarged: false)
        await preview.refreshFrame { try interactiveFrame() }
        let first = try #require(preview.frame)
        let active = preview.pollDelay(enlarged: false)
        #expect(preview.pollDelay(enlarged: true) < active && active < idle)
        preview.paused = true
        #expect(preview.pollDelay(enlarged: true) == idle)
        preview.paused = false
        await preview.refreshFrame { throw HejoError.connectionFailed(.timeout) }
        #expect(preview.displayedImage === first && preview.reconnecting)
        #expect(preview.frameID == nil && preview.viewport == nil && !preview.actionsEnabled)
        #expect(preview.pollDelay(enlarged: false) < active)
        await preview.refreshFrame { try interactiveFrame(id: "frm_2") }
        #expect(!preview.reconnecting && preview.actionsEnabled && preview.frameID == "frm_2")
        for _ in 0..<2 { await preview.refreshFrame { throw URLError(.timedOut) } }
        #expect(preview.displayedImage == nil && preview.pollDelay(enlarged: true) == idle)
    }

    @Test func frozenImageIsDiscardedOnEmptyStaleOrForbiddenRead() async throws {
        let preview = try await manualPreview()
        await preview.refreshFrame { throw URLError(.timedOut) }
        #expect(preview.reconnecting && !preview.directTouch)
        await preview.refreshFrame { nil }
        #expect(preview.displayedImage == nil)
        await preview.refreshFrame { try interactiveFrame() }
        await preview.refreshFrame { throw URLError(.networkConnectionLost) }
        await preview.refreshFrame {
            throw HejoError.conflict(.other, ServerMessage(code: "preview_stale"))
        }
        #expect(preview.displayedImage == nil && preview.control == nil)
        await preview.refreshFrame { try interactiveFrame() }
        await preview.refreshFrame { throw URLError(.timedOut) }
        await preview.refreshFrame { throw HejoError.forbidden(ServerMessage()) }
        #expect(preview.displayedImage == nil && !preview.polling)
    }

    @Test func closingDuringTakeOrReadCannotRestoreControl() async throws {
        let preview = try await manualPreview()
        await preview.refreshFrame {
            preview.endInteraction()
            return try interactiveFrame(id: "frm_a.3")
        }
        #expect(preview.control == nil && preview.frame == nil)
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.4") }
        await preview.takeControl(BrowserPreviewControl(topicID: "top_1", deliveryID: "dlv_1")) { _, _ in
            preview.endInteraction()
        }
        #expect(preview.control == nil && !preview.directTouch)
    }

    @Test func queuedInputCannotFollowANewDocument() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.1") }
        preview.directTouch = true
        var sent: [String] = []
        let send: @MainActor (String, SecureInputCenter.ScreenInput) async throws -> Void = { id, _ in
            sent.append(id)
        }
        let tabQueued = preview.enqueue(.key("Tab"), documentID: "frm_a", send: send)
        #expect(tabQueued)
        let textQueued = preview.enqueue(.text("test"), documentID: "frm_a", send: send)
        #expect(textQueued)
        try #require(await waitUntil { sent.count == 1 })
        await preview.refreshFrame { try interactiveFrame(id: "frm_b.2") }
        while preview.draining { await Task.yield() }
        #expect(sent == ["frm_a.1"])
        let staleRejected = !preview.enqueue(.key("Tab"), documentID: "frm_a", send: send)
        #expect(staleRejected)
        #expect(preview.finish() == nil)
    }

    @Test func blurDiscardsQueuedPreviewKeys() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame() }
        preview.directTouch = true
        let queued = preview.enqueue(.text("test"), documentID: "frm_1", send: { _, _ in
            Issue.record("초점 이탈 후 입력")
        })
        #expect(queued)
        preview.discardKeys()
        while preview.draining { await Task.yield() }
    }

    private func jpeg(width: Int = 4, height: Int = 2) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .jpeg, properties: [:]))
    }

    private func displayFrame(_ data: Data? = nil) throws -> BrowserPreviewFrame {
        BrowserPreviewFrame(display: try data ?? jpeg(), profile: "atlas", width: 1280, height: 720)
    }

    @Test("화면 없음·풀 수 없는 입력 가능 그림·조회 실패는 마지막 화면을 지운다")
    func missingInvalidOrFailedFrameClearsLastScreen() async throws {
        let preview = BrowserPreview()
        for replacement in [nil, Data([0xff, 0xd8, 0xff, 0xd9])] {
            await preview.refreshFrame { try interactiveFrame() }
            #expect(preview.frame?.width == 4)
            await preview.refreshFrame {
                replacement.map { BrowserPreviewFrame(jpeg: $0, frameID: "frm_9", width: 1280, height: 720) }
            }
            #expect(preview.frame == nil)
        }
        await preview.refreshFrame { try interactiveFrame() }
        await preview.refreshFrame { throw URLError(.timedOut) }
        #expect(preview.frame == nil)
    }

    @Test("표시 전용 그림은 레이어 파이프라인이 풀고, 풀 수 없는 한 장은 버린 채 이전 그림을 두되 입력에는 쓰지 않는다")
    func displayFrameDecodesInPipeline() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try displayFrame() }
        try #require(await waitUntil { preview.frame?.width == 4 })
        #expect(preview.hasShownFrame && preview.imageSize == CGSize(width: 4, height: 2) && !preview.canInteract)
        let first = try #require(preview.frame)
        await preview.refreshFrame { try displayFrame(Data([0xff, 0xd8, 0xff, 0xd9])) }
        try #require(await waitUntil { preview.pipeline.stats.decodeFailed == 1 })
        #expect(preview.frame === first && preview.frameID == nil && !preview.canInteract)
        await preview.refreshFrame { try displayFrame(try jpeg(width: 8, height: 4)) }
        try #require(await waitUntil { preview.imageSize == CGSize(width: 8, height: 4) })
    }

    @Test("일시정지는 연결 없이 마지막 그림만 보이고, 화면이 없어지면 그림을 지우고 일시정지를 푼다")
    func pauseFreezesDisplayUntilFrameIsUnavailable() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame() }
        let first = try #require(preview.frame)
        preview.paused = true
        #expect(!preview.streaming)
        await preview.refreshFrame { try interactiveFrame(id: "frm_2") }
        #expect(preview.frame === first)
        await preview.refreshFrame { nil }
        #expect(preview.frame == nil)
        #expect(!preview.paused)
    }

    @Test func lateResponseCannotRestoreScreenAfterDisappearance() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame() }
        let request = Task {
            await preview.refreshFrame {
                preview.clear()
                withUnsafeCurrentTask { $0?.cancel() }
                return try interactiveFrame(id: "frm_2")
            }
        }
        await request.value
        #expect(preview.frame == nil)
    }

    @Test func collapseDropsScreenAndStopsFetchingUntilReopened() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame() }
        preview.paused = true
        preview.toggleCollapse()
        #expect(preview.frame == nil)
        await preview.refreshFrame {
            Issue.record("접힌 동안 화면 요청이 발생함")
            return try interactiveFrame()
        }
        preview.toggleCollapse()
        await preview.refreshFrame { try interactiveFrame() }
        #expect(preview.frame?.width == 4)
    }

    // MARK: 73차 직접 누르기·숫자 입력

    private func interactiveFrame(id: String = "frm_1") throws -> BrowserPreviewFrame {
        BrowserPreviewFrame(jpeg: try jpeg(), profile: "atlas", frameID: id, width: 1280, height: 720)
    }

    @Test("비율 계산: 좌우 여백이 있는 aspect fit")
    func fractionWithSideMargins() throws {
        // 850×480 안에 2:1 이미지 → 높이 맞춤 960×480은 넘으므로 폭 맞춤 850×425, 위아래 여백 27.5
        let container = CGSize(width: 850, height: 480)
        let image = CGSize(width: 1700, height: 850)
        let center = try #require(BrowserPreview.fraction(of: CGPoint(x: 425, y: 240), in: container, imageSize: image))
        #expect(center == CGPoint(x: 0.5, y: 0.5))
        let corner = try #require(BrowserPreview.fraction(of: CGPoint(x: 850, y: 27.5 + 425), in: container, imageSize: image))
        #expect(corner == CGPoint(x: 1, y: 1))
        let quarter = try #require(BrowserPreview.fraction(of: CGPoint(x: 212.5, y: 27.5 + 106.25), in: container, imageSize: image))
        #expect(abs(quarter.x - 0.25) < 1e-9 && abs(quarter.y - 0.25) < 1e-9)
        // 위 여백을 누르면 보내지 않는다.
        #expect(BrowserPreview.fraction(of: CGPoint(x: 425, y: 10), in: container, imageSize: image) == nil)
        #expect(BrowserPreview.fraction(of: CGPoint(x: 425, y: 470), in: container, imageSize: image) == nil)

        // 세로로 긴 이미지(1:1) → 480×480, 좌우 여백 185
        let square = CGSize(width: 720, height: 720)
        #expect(BrowserPreview.fraction(of: CGPoint(x: 100, y: 240), in: container, imageSize: square) == nil)
        let left = try #require(BrowserPreview.fraction(of: CGPoint(x: 185, y: 0), in: container, imageSize: square))
        #expect(left == CGPoint(x: 0, y: 0))
        let mid = try #require(BrowserPreview.fraction(of: CGPoint(x: 185 + 360, y: 120), in: container, imageSize: square))
        #expect(mid == CGPoint(x: 0.75, y: 0.25))
    }

    @Test("비율 계산: 경계 바로 밖 소수점 오차는 0·1로 자른다")
    func fractionClampsEdges() throws {
        let container = CGSize(width: 400, height: 200)
        let image = CGSize(width: 400, height: 200)
        let low = try #require(BrowserPreview.fraction(of: CGPoint(x: -0.3, y: -0.2), in: container, imageSize: image))
        #expect(low == CGPoint(x: 0, y: 0))
        let high = try #require(BrowserPreview.fraction(of: CGPoint(x: 400.4, y: 200.3), in: container, imageSize: image))
        #expect(high == CGPoint(x: 1, y: 1))
        #expect(BrowserPreview.fraction(of: CGPoint(x: 402, y: 100), in: container, imageSize: image) == nil)
        #expect(BrowserPreview.fraction(of: CGPoint(x: 10, y: 10), in: .zero, imageSize: image) == nil)
        #expect(BrowserPreview.fraction(of: CGPoint(x: 10, y: 10), in: container, imageSize: .zero) == nil)
    }

    @Test("frame_id·width·height가 없는 화면(구 서버)이면 누르기·숫자 입력을 숨긴다")
    func hidesInteractionWithoutFields() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { BrowserPreviewFrame(jpeg: try jpeg()) }
        try #require(await waitUntil { preview.frame != nil })
        #expect(!preview.canInteract && !preview.actionsEnabled)
        let partial = BrowserPreviewFrame(jpeg: try jpeg(), frameID: "frm_1", width: 1280)
        await preview.refreshFrame { partial }
        #expect(!preview.canInteract)
        await preview.refreshFrame { try interactiveFrame() }
        #expect(preview.canInteract && preview.actionsEnabled)
        #expect(preview.frameID == "frm_1" && preview.viewport == CGSize(width: 1280, height: 720))
        await preview.refreshFrame { nil }
        #expect(!preview.canInteract && preview.frameID == nil && preview.viewport == nil)
    }

    @Test("누르기는 보이는 화면의 frame_id와 비율을 보내고, 409 preview_stale이면 화면 바뀜 안내")
    func pressSendsFrameAndReportsStale() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame(id: "frm_7") }
        var sent: [(String, Double, Double)] = []
        await preview.press(at: CGPoint(x: 0.25, y: 1)) { sent.append(($0, $1, $2)) }
        #expect(sent.count == 1 && sent[0].0 == "frm_7" && sent[0].1 == 0.25 && sent[0].2 == 1)
        #expect(preview.notice == nil && !preview.busy)

        await preview.press(at: CGPoint(x: 0.5, y: 0.5)) { _, _, _ in
            throw HejoError.conflict(.other, ServerMessage(code: "preview_stale", message: "m"))
        }
        #expect(preview.notice == BrowserPreview.staleNotice)

        // 일시정지 중에는 보이는 화면이 마지막 화면이 아니므로 보내지 않는다.
        preview.paused = true
        await preview.press(at: CGPoint(x: 0.5, y: 0.5)) { _, _, _ in Issue.record("일시정지 중 누르기 요청") }
    }

    @Test("숫자 입력: 숫자만 12자, 성공·실패 뒤 입력값을 지우고 keypad_not_found면 직접 누르기 안내")
    func digitsAreClearedAfterSubmit() async throws {
        #expect(BrowserPreview.sanitizedDigits("0a0 0-0٠0") == "00000")
        #expect(BrowserPreview.sanitizedDigits(String(repeating: "0", count: 20)).count == 12)

        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame() }
        preview.digits = "000000"
        var received: [String] = []
        await preview.enterDigits { frameID, digits in
            #expect(frameID == "frm_1")
            #expect(preview.digits.isEmpty, "보내는 동안에도 칸에 남지 않는다")
            received.append(digits)
            return 6
        }
        #expect(received == ["000000"])
        #expect(preview.digits.isEmpty && preview.notice == BrowserPreview.pressedNotice)

        preview.digits = "000000"
        await preview.enterDigits { _, _ in
            throw HejoError.conflict(.other, ServerMessage(code: "keypad_not_found", message: "m"))
        }
        #expect(preview.digits.isEmpty)
        #expect(preview.notice == BrowserPreview.keypadNotFoundNotice)
        #expect(preview.directTouch)

        preview.digits = "000000"
        await preview.enterDigits { _, _ in throw URLError(.timedOut) }
        #expect(preview.digits.isEmpty && preview.notice == BrowserPreview.failedNotice)

        // 닫거나 화면이 사라지면 입력값·직접 누르기·안내를 지운다.
        preview.digits = "000"
        preview.endInteraction()
        #expect(preview.digits.isEmpty && !preview.directTouch && preview.notice == nil)
        preview.digits = "000"
        await preview.refreshFrame { nil }
        #expect(preview.digits.isEmpty)
    }

    @Test("구 서버 화면에서는 숫자를 보내지 않고 입력값만 지운다")
    func digitsNotSentWithoutFrameID() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { BrowserPreviewFrame(jpeg: try jpeg()) }
        preview.digits = "000000"
        await preview.enterDigits { _, _ in
            Issue.record("frame_id 없이 숫자 입력 요청")
            return 0
        }
        #expect(preview.digits.isEmpty)
    }

    // MARK: 74차 끄기 전까지 유지

    @Test("닫은 미리보기는 주제마다 여러 전달을 기억하고, 아주 많아지면 오래된 것부터 잊는다")
    func dismissalsRememberSeveralDeliveries() {
        let dismissals = BrowserPreviewDismissals()
        dismissals.dismiss(topicID: "top_1", deliveryID: "dlv_1")
        dismissals.dismiss(topicID: "top_1", deliveryID: "dlv_2")
        dismissals.dismiss(topicID: "top_2", deliveryID: "dlv_3")
        #expect(dismissals.isDismissed(topicID: "top_1", deliveryID: "dlv_1"))
        #expect(dismissals.isDismissed(topicID: "top_1", deliveryID: "dlv_2"))
        #expect(!dismissals.isDismissed(topicID: "top_1", deliveryID: "dlv_3"))
        #expect(!dismissals.isDismissed(topicID: "top_2", deliveryID: "dlv_1"))
        for index in 0..<1000 { dismissals.dismiss(topicID: "top_3", deliveryID: "dlv_\(index)") }
        #expect(!dismissals.isDismissed(topicID: "top_1", deliveryID: "dlv_1"))
        #expect(dismissals.isDismissed(topicID: "top_3", deliveryID: "dlv_999"))
    }

    // MARK: 사이트 이름·붙여넣기·한마디

    private func siteFrame(_ id: String, origin: String?) throws -> BrowserPreviewFrame {
        BrowserPreviewFrame(jpeg: try jpeg(), profile: "atlas", frameID: id, width: 1280, height: 720, origin: origin)
    }

    @Test("사이트 이름은 호스트만 보이고, 같은 문서에서는 남고, 새 출처를 모르는 문서에서는 사라진다")
    func siteFollowsDocument() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try siteFrame("frm_a.1", origin: "https://shop.example.com:8443") }
        #expect(preview.site == "shop.example.com")
        await preview.refreshFrame { try displayFrame() }
        #expect(preview.site == "shop.example.com")
        await preview.refreshFrame { try siteFrame("frm_a.2", origin: nil) }
        #expect(preview.site == "shop.example.com")
        // 연결을 다시 확인하는 동안은 옛 그림과 함께 남지만, 문서를 모르는 새 그림에는 붙이지 않는다.
        await preview.refreshFrame { throw URLError(.timedOut) }
        #expect(preview.reconnecting && preview.site == "shop.example.com")
        await preview.refreshFrame { try displayFrame() }
        #expect(preview.site == nil)

        await preview.refreshFrame { try siteFrame("frm_b.1", origin: "https://example.com") }
        #expect(preview.site == "example.com")
        await preview.refreshFrame { try siteFrame("frm_c.1", origin: nil) }
        #expect(preview.site == nil)
        await preview.refreshFrame { try siteFrame("frm_d.1", origin: "https://example.com") }
        await preview.refreshFrame { nil }
        #expect(preview.site == nil)
    }

    @Test("보낼 수 없는 글은 하나도 보내지 않고 이유를 남긴다", arguments: ["long", "control"])
    func refusedTextIsNotSent(_ kind: String) async throws {
        let preview = try await manualPreview()
        defer { preview.clear() }
        let text = kind == "long" ? String(repeating: "가", count: 2001) : "a\u{1B}b"
        let reason = try #require(SecureInputCenter.screenTextNotice(text))
        var sent: [String] = []
        func input(_ event: SecureInputCenter.ScreenInput) -> Bool {
            preview.enqueue(event, documentID: "frm_a", send: { _, event in
                switch event {
                case .text(let text): sent.append(text)
                case .key(let key): sent.append(key)
                default: Issue.record("다른 입력이 전달됨")
                }
            })
        }
        // 먼저 기다리던 입력이 나가도 이유는 남는다.
        #expect(input(.key("Tab")))
        #expect(!input(.text(text)))
        #expect(preview.notice == reason)
        try #require(await waitUntil { !preview.draining })
        #expect(sent == ["Tab"] && preview.notice == reason)

        await preview.refreshFrame { try interactiveFrame(id: "frm_a.3") }
        let long = String(repeating: "나", count: 1999)
        #expect(input(.text("\n" + long)))
        #expect(preview.notice == nil)
        try #require(await waitUntil { !preview.draining })
        #expect(sent == ["Tab", "\n" + long])
    }

    @Test("기다리는 글은 합쳐서 2000자까지만 한 번에 보낸다")
    func queuedTextMergesWithinLimit() async throws {
        let preview = try await manualPreview()
        defer { preview.clear() }
        var sent: [Int] = []
        let send: @MainActor (String, SecureInputCenter.ScreenInput) async throws -> Void = { _, event in
            if case .text(let text) = event { sent.append(text.count) }
        }
        for count in [1500, 500, 1] {
            #expect(preview.enqueue(.text(String(repeating: "a", count: count)), documentID: "frm_a", send: send))
        }
        try #require(await waitUntil { sent == [2000] })
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.3") }
        try #require(await waitUntil { !preview.draining })
        #expect(sent == [2000, 1])
    }

    @Test("확인하지 않은 권한을 버리면 한 번 돌려주고, 반환이 확인됐거나 서버가 끝냈으면 다시 돌려주지 않는다")
    func droppedControlIsReturnedOnce() async throws {
        var returned = 0
        let closed = try await manualPreview()
        closed.returnControl = { _ in returned += 1 }
        closed.clear()
        closed.endInteraction()
        #expect(returned == 1)

        let released = try await manualPreview()
        released.returnControl = { _ in returned += 1 }
        let confirmed = await released.releaseControl { _ in }
        released.clear()
        #expect(confirmed && returned == 1)

        let stale = try await manualPreview()
        stale.returnControl = { _ in returned += 1 }
        await stale.refreshFrame { throw HejoError.conflict(.other, ServerMessage(code: "preview_stale")) }
        #expect(stale.control == nil && returned == 1)

        // 가져오는 도중에 창을 닫았는데 서버가 권한을 준 경우.
        let late = BrowserPreview()
        await late.refreshFrame { try interactiveFrame() }
        late.returnControl = { _ in returned += 1 }
        await late.takeControl(BrowserPreviewControl(topicID: "top_1", deliveryID: "dlv_1")) { _, _ in late.endInteraction() }
        #expect(late.control == nil && returned == 2)
    }

    @Test("표시는 조작 중이 아니고 그림이 있을 때만 되고, 마지막 화면에서도 되며, 누른 순간의 그림을 쓴다")
    func markupNeedsPictureWithoutControl() async throws {
        let preview = BrowserPreview()
        let draft = BrowserPreviewDraft(preview: preview)
        #expect(!draft.canMark)
        draft.beginMarkup()
        #expect(draft.markup == nil && !preview.drafting)

        await preview.refreshFrame { try interactiveFrame(id: "frm_a.1") }
        let shown = try #require(preview.displayedImage)
        #expect(draft.canMark)
        draft.beginMarkup()
        #expect(draft.markup === shown && preview.drafting)
        preview.enlarged = true
        #expect(preview.holding)
        await preview.refreshFrame { try interactiveFrame(id: "frm_b.1") }
        #expect(preview.displayedImage !== shown && draft.markup === shown)
        draft.cancelMarkup()
        #expect(draft.markup == nil && !preview.drafting && !preview.holding)

        let manual = try await manualPreview()
        let manualDraft = BrowserPreviewDraft(preview: manual)
        #expect(!manualDraft.canMark)
        manualDraft.beginMarkup()
        #expect(manualDraft.markup == nil)
        manual.clear()

        _ = preview.finish()
        #expect(!draft.canMark)
        preview.toggleCollapse()
        #expect(preview.finished && draft.canMark)
        draft.beginMarkup()
        #expect(draft.markup != nil)
    }

    @Test("한마디는 반환이 확인된 뒤에만 보내고, 반환이 실패하면 글과 이유를 남긴다")
    func noteWaitsForConfirmedRelease() async throws {
        let preview = try await manualPreview()
        let draft = BrowserPreviewDraft(preview: preview)
        var sent: [String] = []
        let send: @MainActor (String) async -> String? = { text in
            #expect(preview.control == nil)
            sent.append(text)
            return nil
        }
        draft.note = " 로그인했어요\n"
        #expect(preview.drafting)
        await draft.handOff(release: { await preview.releaseControl { _ in throw URLError(.timedOut) } }, send: send)
        #expect(sent.isEmpty && draft.note == " 로그인했어요\n" && draft.failure == BrowserPreviewDraft.releaseFailure)
        #expect(preview.control != nil && preview.drafting && !draft.sending)

        await preview.refreshFrame { try interactiveFrame(id: "frm_a.3") }
        await draft.handOff(release: { await preview.releaseControl { _ in } }, send: send)
        #expect(sent == ["로그인했어요"] && draft.note.isEmpty && draft.failure == nil)
        #expect(preview.control == nil && !preview.drafting)
    }

    @Test("한마디 전송이 실패하면 글과 이유를 남기고, 다시 보낼 때는 반환을 되풀이하지 않는다")
    func failedNoteRetriesWithoutSecondRelease() async throws {
        let preview = try await manualPreview()
        preview.enlarged = true
        let draft = BrowserPreviewDraft(preview: preview)
        var releases = 0, sends = 0
        let gate = SecureInputGate()
        let release: @MainActor () async -> Bool = { await preview.releaseControl { _ in releases += 1 } }
        draft.note = "이어서 해 주세요"
        await draft.handOff(release: release) { _ in sends += 1; return "보내지 못했습니다." }
        #expect(releases == 1 && sends == 1)
        #expect(draft.note == "이어서 해 주세요" && draft.failure == "보내지 못했습니다.")
        #expect(preview.control == nil && preview.holding)

        // 보내는 중에 또 눌러도 한 번만 보낸다.
        let retry = Task { await draft.handOff(release: release) { _ in sends += 1; await gate.wait(); return nil } }
        try #require(await waitUntil { sends == 2 })
        await draft.handOff(release: release) { _ in sends += 1; return nil }
        #expect(draft.sending)
        gate.open()
        await retry.value
        #expect(releases == 1 && sends == 2)
        #expect(draft.note.isEmpty && draft.failure == nil && !preview.holding)
    }

    @Test("한마디가 비었으면 권한만 넘긴다", arguments: ["", " \n "])
    func blankNoteOnlyReleases(_ note: String) async throws {
        let preview = try await manualPreview()
        let draft = BrowserPreviewDraft(preview: preview)
        draft.note = note
        #expect(!preview.drafting)
        await draft.handOff(release: { await preview.releaseControl { _ in } }) { _ in
            Issue.record("빈 한마디를 보냄")
            return nil
        }
        #expect(preview.control == nil && draft.failure == nil)
    }

    @Test("한마디는 메시지 한도까지 되고, 넘으면 권한도 넘기지 않는다")
    func noteLimitMatchesMessages() async throws {
        let preview = try await manualPreview()
        defer { preview.clear() }
        let draft = BrowserPreviewDraft(preview: preview)
        draft.note = String(repeating: "가", count: 20_000)
        #expect(!draft.tooLong)
        draft.note += "가"
        #expect(draft.tooLong)
        await draft.handOff(release: { Issue.record("한도를 넘겼는데 권한을 넘김"); return true }) { _ in
            Issue.record("한도를 넘긴 글을 보냄")
            return nil
        }
        #expect(preview.control != nil && draft.note.count == 20_001)
    }

    @Test("창을 닫은 뒤에는 넘기던 한마디를 보내지 않고 쓰는 중 표시도 남기지 않는다")
    func closedDraftSendsNothing() async throws {
        let preview = try await manualPreview()
        let draft = BrowserPreviewDraft(preview: preview)
        draft.note = "남길 말"
        await draft.handOff(release: { draft.close(); return true }) { _ in
            Issue.record("닫힌 창의 한마디를 보냄")
            return nil
        }
        #expect(!preview.drafting && draft.note.isEmpty)
        preview.clear()
    }

    @Test("한 번 화면을 받은 뒤에는 화면이 사라져도 상자를 남길 표시가 유지된다")
    func boxStaysAfterFirstFrame() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { nil }
        #expect(!preview.hasShownFrame)
        await preview.refreshFrame { try displayFrame() }
        #expect(preview.hasShownFrame)
        await preview.refreshFrame { nil }
        #expect(preview.frame == nil && preview.hasShownFrame)
        // 직접 누르기·숫자 입력은 화면이 다시 오면 그대로 쓸 수 있다.
        await preview.refreshFrame { try interactiveFrame() }
        #expect(preview.actionsEnabled)
    }

    @Test func reopeningRejectsFrameRequestedBeforeCollapse() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame {
            preview.toggleCollapse()
            preview.toggleCollapse()
            return try interactiveFrame()
        }
        #expect(preview.frame == nil)
    }

    @Test func newestRequestWinsEvenIfEarlierResponseArrivesLast() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame {
            await preview.refreshFrame { try interactiveFrame() }
            return nil
        }
        #expect(preview.frame?.width == 4)
    }

    @Test func archivedScreenRetainsOwnerButCannotSendInput() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame() }
        preview.digits = "000"
        preview.directTouch = true
        _ = preview.finish()
        preview.toggleCollapse()
        #expect(preview.profile == "atlas" && preview.frame?.width == 4)
        #expect(preview.frameID == nil && preview.viewport == nil && !preview.canInteract)
        #expect(preview.digits.isEmpty && !preview.directTouch)
        await preview.press(at: .zero) { _, _, _ in Issue.record("보관한 화면 누르기") }
        preview.digits = "000"
        await preview.enterDigits { _, _ in Issue.record("보관한 화면에 숫자 입력"); return 0 }
        preview.resume()
        #expect(preview.polling && preview.frame == nil && !preview.actionsEnabled)
        _ = preview.finish()
        preview.toggleCollapse()
        #expect(preview.frame?.width == 4)
        preview.discard()
        #expect(!preview.hasShownFrame && preview.frame == nil)
        #expect(preview.finish() == nil)
    }

    @Test("표시 전용 그림은 실제로 그려진 뒤 보관 후보가 되고 조작 중 화면은 보관하지 않는다")
    func displayFramesAreArchivedAfterDrawing() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try displayFrame(try jpeg(width: 6, height: 3)) }
        try #require(await waitUntil { preview.frame?.width == 6 })
        let cost = try #require(preview.finish())
        #expect(cost > 0)
        preview.toggleCollapse()
        #expect(preview.frame?.width == 6 && preview.profile == "atlas")
        let manual = try await manualPreview()
        await manual.refreshFrame { try displayFrame() }
        try await Task.sleep(for: .milliseconds(30))
        #expect(manual.finish() == nil)
    }

    @Test func previousInteractionCannotAlterResumedFrame() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame() }
        preview.onAccessLost = { _ in Issue.record("지난 화면의 오류가 새 화면에 전달됨") }
        await preview.press(at: .zero) { _, _, _ in
            _ = preview.finish()
            preview.resume()
            await preview.refreshFrame { try interactiveFrame() }
            throw HejoError.forbidden(ServerMessage())
        }
        #expect(preview.actionsEnabled && preview.notice == nil)
        preview.digits = "000"
        await preview.enterDigits { _, _ in
            _ = preview.finish()
            throw HejoError.conflict(.other, ServerMessage(code: "keypad_not_found", message: "m"))
        }
        #expect(preview.notice == nil && !preview.directTouch)
    }

    // REQ-04.AC-01
    @Test func decodingRunsOffMainThreadAndFillsFrame() async throws {
        let (threads, report) = AsyncStream.makeStream(of: Bool.self)
        let preview = BrowserPreview { data in
            report.yield(Thread.isMainThread)
            return BrowserFramePipeline.decodeImage(data)
        }
        await preview.refreshFrame { try interactiveFrame() }
        await preview.refreshFrame { try displayFrame() }
        try #require(await waitUntil { preview.pipeline.stats.decoded == 1 })
        report.finish()
        var recorded: [Bool] = []
        for await onMain in threads { recorded.append(onMain) }
        #expect(recorded == [false, false])
        #expect(preview.frame?.width == 4)
    }

    // REQ-04.AC-02
    @Test func clearDuringDecodingKeepsFrameEmpty() async throws {
        let (started, signalStart) = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let preview = BrowserPreview { data in
            signalStart.yield()
            release.wait()
            return BrowserFramePipeline.decodeImage(data)
        }
        let frame = try interactiveFrame()
        let request = Task { await preview.refreshFrame { frame } }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        preview.clear()
        release.signal()
        await request.value
        #expect(preview.frame == nil)
        // 같은 풀기 함수로 다음 요청은 정상 표시돼, 비어 있는 이유가 풀기 실패가 아님을 확인한다.
        release.signal()
        await preview.refreshFrame { try interactiveFrame(id: "frm_2") }
        #expect(preview.frame?.width == 4)
    }

    // MARK: 관측 분리(AC-03b)

    /// 작은 화면·확대 창의 도구줄·조작줄·본문이 읽는 관측 속성.
    private func readToolbarState(_ preview: BrowserPreview) {
        _ = (preview.collapsed, preview.finished, preview.hasShownFrame, preview.control != nil, preview.imageSize,
             preview.profile, preview.site, preview.directTouch, preview.reconnecting, preview.paused, preview.busy,
             preview.takeUnavailableReason, preview.notice, preview.documentID, preview.actionsEnabled,
             preview.readVersion, preview.streaming, preview.verified)
    }

    @Test("같은 문서·같은 크기의 그림 120장은 도구줄·조작줄이 읽는 관측 속성을 바꾸지 않는다", arguments: [false, true])
    func framesDoNotTouchObservedState(_ manual: Bool) async throws {
        let preview = manual ? try await manualPreview() : BrowserPreview()
        let proof = String(repeating: "c", count: 32)
        let pictures = try (0..<4).map { index -> Data in
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2, bitsPerSample: 8,
                samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.setColor(NSColor(red: Double(index) / 4, green: 0.5, blue: 0.2, alpha: 1), atX: 0, y: 0)
            return try #require(bitmap.representation(using: .jpeg, properties: [:]))
        }
        func frame(_ index: Int) -> BrowserPreviewFrame {
            manual
                ? BrowserPreviewFrame(jpeg: pictures[index % 4], profile: "atlas", frameID: "frm_a.\(index + 10)",
                                      width: 1280, height: 720, scrollID: proof, scrollSeq: 0)
                : BrowserPreviewFrame(display: pictures[index % 4], profile: "atlas", width: 1280, height: 720)
        }
        await preview.refreshFrame { frame(0) }
        try #require(await waitUntil { preview.hasImage && preview.pipeline.stats.decoded + preview.pipeline.stats.displayed >= 1 })
        try await Task.sleep(for: .milliseconds(30))
        let changes = ChangeCount()
        withObservationTracking { readToolbarState(preview) } onChange: { changes.add() }
        let shown = preview.pipeline.stats.displayed
        for index in 1...120 {
            await preview.refreshFrame { frame(index) }
            if index % 10 == 0 { try await Task.sleep(for: .milliseconds(2)) }
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(changes.count == 0)
        #expect(preview.pipeline.stats.displayed > shown)
        #expect(preview.hasImage)
        if manual { #expect(preview.frameID == "frm_a.130" && preview.directTouch) }
        preview.clear()
    }

    // MARK: AI 포인터(AC-09 표시, AC-10)

    @Test("AI 포인터는 사용자가 권한을 가져오는 순간 숨기고 권한을 가진 동안에는 무시한다")
    func pointerHiddenDuringControl() async throws {
        let preview = BrowserPreview()
        preview.pointerWait = { _ in try await Task.sleep(for: .seconds(3600)) }
        preview.wait = { _ in try await Task.sleep(for: .seconds(3600)) }
        let log = StreamLog()
        let read = Task { await preview.watch(enlarged: true) { log.make($0, $1) } }
        defer { read.cancel() }
        try #require(await waitUntil { log.count == 1 })
        log.yield(0, .frame(try interactiveFrame(id: "frm_a.1")))
        log.yield(0, .pointer(try #require(ScreenPointer(kind: .move, x: 0.25, y: 0.5))))
        try #require(await waitUntil { preview.pipeline.pointer != nil })
        #expect(preview.pipeline.pointer == BrowserPointerMark(kind: .move, x: 0.25, y: 0.5))
        await preview.takeControl(BrowserPreviewControl(topicID: "top_1", deliveryID: "dlv_1")) { _, _ in
            #expect(preview.pipeline.pointer == nil)
        }
        await read.value
        let manual = Task { await preview.watch(enlarged: true) { log.make($0, $1) } }
        defer { manual.cancel() }
        try #require(await waitUntil { log.count == 2 })
        log.yield(1, .frame(try interactiveFrame(id: "frm_a.2")))
        log.yield(1, .pointer(try #require(ScreenPointer(kind: .click, x: 0.5, y: 0.5))))
        log.yield(1, .frame(try interactiveFrame(id: "frm_a.3")))
        try #require(await waitUntil { preview.frameID == "frm_a.3" })
        #expect(preview.pipeline.pointer == nil && preview.control != nil)
    }

    @Test("AI 포인터는 새 이벤트가 3초 없으면 숨기고, 주인이 바뀌거나 화면이 없어지거나 연결이 끝나면 바로 숨긴다")
    func pointerHidesWhenQuietOrChanged() async throws {
        let preview = BrowserPreview()
        let gate = SecureInputGate()
        var waits: [Duration] = []
        preview.pointerWait = { duration in
            waits.append(duration)
            await gate.wait()
            try Task.checkCancellation()
        }
        preview.wait = { _ in try await Task.sleep(for: .seconds(3600)) }
        let log = StreamLog()
        let read = Task { await preview.watch(enlarged: false) { log.make($0, $1) } }
        defer { read.cancel(); gate.open() }
        try #require(await waitUntil { log.count == 1 })
        let point = try #require(ScreenPointer(kind: .move, x: 0.1, y: 0.2))
        log.yield(0, .frame(try interactiveFrame(id: "frm_a.1")))
        log.yield(0, .pointer(point))
        log.yield(0, .pointer(try #require(ScreenPointer(kind: .click, x: 0.3, y: 0.4))))
        try #require(await waitUntil { preview.pipeline.pointer?.kind == .click && waits.count == 2 })
        #expect(waits == [BrowserPreview.pointerLifetime, BrowserPreview.pointerLifetime])
        #expect(BrowserPreview.pointerLifetime == .seconds(3))
        gate.open()
        try #require(await waitUntil { preview.pipeline.pointer == nil })
        // 주인 변경·화면 없음·연결 종료는 시간을 기다리지 않는다.
        preview.pointerWait = { _ in try await Task.sleep(for: .seconds(3600)) }
        log.yield(0, .pointer(point))
        try #require(await waitUntil { preview.pipeline.pointer != nil })
        log.yield(0, .frame(BrowserPreviewFrame(jpeg: try jpeg(), profile: "nova", frameID: "frm_b.1",
                                                width: 1280, height: 720)))
        try #require(await waitUntil { preview.profile == "nova" })
        #expect(preview.pipeline.pointer == nil)
        log.yield(0, .pointer(point))
        try #require(await waitUntil { preview.pipeline.pointer != nil })
        log.yield(0, .frame(nil))
        try #require(await waitUntil { preview.pipeline.pointer == nil && !preview.hasImage })
        log.yield(0, .frame(try interactiveFrame(id: "frm_a.2")))
        log.yield(0, .pointer(point))
        try #require(await waitUntil { preview.pipeline.pointer != nil })
        log.finish(0)
        try #require(await waitUntil { preview.pipeline.pointer == nil })
    }

    // MARK: 구 서버 호환(AC-11b)

    @Test("단건 JSON만 주는 서버에서는 한 장마다 기존 간격으로 다시 조회한다", arguments: [false, true])
    func singleResponseServerReopensAtPreviousIntervals(_ enlarged: Bool) async throws {
        let server = MockHejoServer()
        let path = "/topics/top_1/deliveries/dlv_1/browser-preview"
        let frame = try jpeg().base64EncodedString()
        server.plugin("GET", path, .jsonWithHeaders(200,
            #"{"frame":"\#(frame)","profile":"atlas","frame_id":"frm_a.1","width":1280,"height":720}"#,
            ["Cache-Control": "no-store"]))
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let preview = BrowserPreview()
        var waits: [Duration] = []
        preview.wait = { duration in
            waits.append(duration)
            if waits.count >= 2 { try await Task.sleep(for: .seconds(3600)) }
        }
        let watch = Task {
            await preview.watch(enlarged: enlarged) { proof, small in
                try await client.browserPreviewEvents(topicID: "top_1", deliveryID: "dlv_1", control: proof, small: small)
            }
        }
        defer { watch.cancel() }
        try #require(await waitUntil { server.sent("GET", path).count == 2 && waits.count == 2 })
        #expect(waits == Array(repeating: enlarged ? .milliseconds(300) : .milliseconds(650), count: 2))
        #expect(preview.frameID == "frm_a.1" && preview.canInteract && !preview.reconnecting)
    }

    @Test("스크롤 증명이 없는 화면(구 서버)에서는 휠도 화면 식별자로 한 번씩 보낸다")
    func wheelWithoutScrollProofUsesFrameInput() async throws {
        let preview = try await manualPreview()
        defer { preview.clear() }
        var frames: [String] = []
        let accepted = preview.enqueue(.wheel(40, CGPoint(x: 0.5, y: 0.5)), documentID: "frm_a", sendWheel: { _, _, _, _ in
            Issue.record("스크롤 증명 없는 휠 연속 전송")
        }, send: { id, event in
            if case .wheel(40, _) = event { frames.append(id) }
        })
        #expect(accepted)
        try #require(await waitUntil { frames == ["frm_a.2"] })
        let queued = preview.enqueue(.wheel(20, CGPoint(x: 0.5, y: 0.5)), documentID: "frm_a",
                                     send: { id, _ in frames.append(id) })
        #expect(queued)
        try await Task.sleep(for: .milliseconds(30))
        #expect(frames == ["frm_a.2"])
        await preview.refreshFrame { try interactiveFrame(id: "frm_a.3") }
        try #require(await waitUntil { frames == ["frm_a.2", "frm_a.3"] })
    }

    // MARK: 그림 방향(VIEW 산출물 확인, 메모리 안에서만)

    @Test("레이어 뷰는 뒤집힌 좌표에서도 그림의 위쪽을 위에 그린다")
    func layerDrawsImageUpright() throws {
        _ = NSApplication.shared
        // 데이터의 첫 줄이 그림의 위쪽이다: 위쪽 절반 빨강, 아래쪽 절반 파랑.
        let width = 8, height = 8
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let offset = (row * width + column) * 4
                let top = row < height / 2
                bytes[offset] = top ? 255 : 0
                bytes[offset + 1] = 0
                bytes[offset + 2] = top ? 0 : 255
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let view = BrowserFrameNSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        #expect(view.isFlipped)
        view.present(image)
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        // NSBitmapImageRep의 y=0은 위쪽 줄이다.
        let top = try #require(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 8)?.usingColorSpace(.sRGB))
        let bottom = try #require(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh * 7 / 8)?.usingColorSpace(.sRGB))
        #expect(top.redComponent > 0.8 && top.blueComponent < 0.2, "위쪽이 빨강이어야 한다")
        #expect(bottom.blueComponent > 0.8 && bottom.redComponent < 0.2, "아래쪽이 파랑이어야 한다")
    }
}
