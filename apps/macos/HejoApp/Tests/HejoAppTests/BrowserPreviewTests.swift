import AppKit
import HejoCore
import Testing
@testable import HejoApp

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
            preview.enqueue(event, frameID: "frm_a.3", sendWheel: { id, seq, distance, location in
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
        let accepted = preview.enqueue(.text("a"), frameID: "frm_a.5", send: { id, _ in frames.append(id) })
        #expect(accepted)
        await show("frm_a.6", 0, rotate: true)
        try #require(await waitUntil { !preview.draining })
        #expect(frames == ["frm_a.5", "frm_a.6"])
    }

    @Test func enlargedReadersCloseBeforeControlChangesAndNeverPoll() async throws {
        let preview = BrowserPreview()
        #expect(preview.takeUnavailableReason != nil)
        let first = AsyncThrowingStream<BrowserPreviewFrame?, Error>.makeStream()
        let second = AsyncThrowingStream<BrowserPreviewFrame?, Error>.makeStream()
        var connections: [Bool] = []
        func watch() async {
            await preview.watch(enlarged: true) {
                Issue.record("확대 창에서 단건 조회")
                return nil
            } open: { proof in
                connections.append(proof != nil)
                return proof == nil ? first.stream : second.stream
            }
        }
        let read = Task { await watch() }
        defer { read.cancel() }
        first.continuation.yield(try interactiveFrame(id: "frm_a.1"))
        try #require(await waitUntil { preview.frameID == "frm_a.1" })
        #expect(preview.takeUnavailableReason == nil)
        preview.paused = true
        #expect(preview.takeUnavailableReason != nil)
        preview.paused = false
        var takes = 0
        let proof = BrowserPreviewControl(topicID: "top_1", deliveryID: "dlv_1")
        await preview.takeControl(proof) { id, _ in
            guard case .terminated = first.continuation.yield(nil) else {
                Issue.record("권한 인계 전에 이전 연결이 열려 있음")
                return
            }
            takes += 1
            #expect(id == "frm_a.1")
        }
        await read.value
        let manual = Task { await watch() }
        defer { manual.cancel() }
        second.continuation.yield(try interactiveFrame(id: "frm_a.2"))
        try #require(await waitUntil { preview.directTouch })
        await preview.takeControl(proof) { _, _ in takes += 1 }
        #expect(takes == 1)
        second.continuation.yield(try interactiveFrame(id: "frm_a.3"))
        try #require(await waitUntil { preview.frameID == "frm_a.3" })
        await preview.releaseControl { _ in
            guard case .terminated = second.continuation.yield(nil) else {
                Issue.record("권한 반환 전에 조작 연결이 열려 있음")
                return
            }
        }
        await manual.value
        #expect(connections == [false, true])
        #expect(preview.control == nil && !preview.actionsEnabled)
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
        let tab = preview.enqueue(.key("Tab"), frameID: "frm_a.2", send: send)
        let text = preview.enqueue(.text("test"), frameID: "frm_a.2", send: send)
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

    @Test func reconnectKeepsProofAndDropsPendingInput() async throws {
        let preview = try await manualPreview()
        let initial = AsyncThrowingStream<BrowserPreviewFrame?, Error>.makeStream()
        let retry = AsyncThrowingStream<BrowserPreviewFrame?, Error>.makeStream()
        var attempts = 0
        let watcher = Task {
            await preview.watch(enlarged: true) {
                Issue.record("재연결 중 단건 조회")
                return nil
            } open: { proof in
                #expect(proof != nil)
                attempts += 1
                return attempts == 1 ? initial.stream : retry.stream
            }
        }
        defer { watcher.cancel() }
        initial.continuation.yield(try interactiveFrame(id: "frm_a.3"))
        try #require(await waitUntil { preview.frameID == "frm_a.3" })
        var sends = 0
        let send: @MainActor (String, SecureInputCenter.ScreenInput) async throws -> Void = { _, _ in sends += 1 }
        let first = preview.enqueue(.key("Tab"), frameID: "frm_a.3", send: send)
        let second = preview.enqueue(.text("test"), frameID: "frm_a.3", send: send)
        #expect(first && second)
        try #require(await waitUntil { sends > 0 })
        initial.continuation.finish(throwing: URLError(.networkConnectionLost))
        try #require(await waitUntil { !preview.draining && !preview.directTouch })
        retry.continuation.yield(try interactiveFrame(id: "frm_a.4"))
        try #require(await waitUntil { preview.frameID == "frm_a.4" })
        #expect(attempts == 2 && sends == 1 && preview.directTouch)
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
        let first = preview.enqueue(.key("Tab"), frameID: "frm_a.2", send: send)
        let second = preview.enqueue(.text("test"), frameID: "frm_a.2", send: send)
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
        let tabQueued = preview.enqueue(.key("Tab"), frameID: "frm_a.1", send: send)
        #expect(tabQueued)
        let textQueued = preview.enqueue(.text("test"), frameID: "frm_a.1", send: send)
        #expect(textQueued)
        try #require(await waitUntil { sent.count == 1 })
        await preview.refreshFrame { try interactiveFrame(id: "frm_b.2") }
        while preview.draining { await Task.yield() }
        #expect(sent == ["frm_a.1"])
        let staleRejected = !preview.enqueue(.key("Tab"), frameID: "frm_a.1", send: send)
        #expect(staleRejected)
        #expect(preview.finish() == nil)
    }

    @Test func blurDiscardsQueuedPreviewKeys() async throws {
        let preview = BrowserPreview()
        await preview.refreshFrame { try interactiveFrame() }
        preview.directTouch = true
        let queued = preview.enqueue(.text("test"), frameID: "frm_1", send: { _, _ in
            Issue.record("초점 이탈 후 입력")
        })
        #expect(queued)
        preview.discardKeys()
        while preview.draining { await Task.yield() }
    }

    private func jpeg() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .jpeg, properties: [:]))
    }

    @Test func missingInvalidOrFailedFrameClearsLastScreen() async throws {
        let preview = BrowserPreview()
        let image = try jpeg()
        for replacement in [nil, Data([0xff, 0xd8, 0xff, 0xd9])] {
            await preview.refresh { image }
            #expect(preview.frame?.width == 4)
            await preview.refresh { replacement }
            #expect(preview.frame == nil)
        }
        await preview.refresh { image }
        await preview.refresh { throw URLError(.timedOut) }
        #expect(preview.frame == nil)
    }

    @Test func pauseFreezesDisplayUntilFrameIsUnavailable() async throws {
        let preview = BrowserPreview()
        await preview.refresh { try jpeg() }
        let first = try #require(preview.frame)
        preview.paused = true
        await preview.refresh { try jpeg() }
        #expect(preview.frame === first)
        await preview.refresh { nil }
        #expect(preview.frame == nil)
        #expect(!preview.paused)
    }

    @Test func lateResponseCannotRestoreScreenAfterDisappearance() async throws {
        let preview = BrowserPreview()
        let image = try jpeg()
        await preview.refresh { image }
        let request = Task {
            await preview.refresh {
                preview.clear()
                withUnsafeCurrentTask { $0?.cancel() }
                return image
            }
        }
        await request.value
        #expect(preview.frame == nil)
    }

    @Test func collapseDropsScreenAndStopsFetchingUntilReopened() async throws {
        let preview = BrowserPreview()
        let image = try jpeg()
        await preview.refresh { image }
        preview.paused = true
        preview.toggleCollapse()
        #expect(preview.frame == nil)
        await preview.refresh {
            Issue.record("접힌 동안 화면 요청이 발생함")
            return image
        }
        preview.toggleCollapse()
        await preview.refresh { image }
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
        await preview.refresh { try jpeg() }
        #expect(preview.frame != nil && !preview.canInteract && !preview.actionsEnabled)
        let partial = BrowserPreviewFrame(jpeg: try jpeg(), frameID: "frm_1", width: 1280)
        await preview.refreshFrame { partial }
        #expect(!preview.canInteract)
        await preview.refreshFrame { try interactiveFrame() }
        #expect(preview.canInteract && preview.actionsEnabled)
        #expect(preview.frameID == "frm_1" && preview.viewport == CGSize(width: 1280, height: 720))
        await preview.refresh { nil }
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
        await preview.refresh { nil }
        #expect(preview.digits.isEmpty)
    }

    @Test("구 서버 화면에서는 숫자를 보내지 않고 입력값만 지운다")
    func digitsNotSentWithoutFrameID() async throws {
        let preview = BrowserPreview()
        await preview.refresh { try jpeg() }
        preview.digits = "000000"
        await preview.enterDigits { _, _ in
            Issue.record("frame_id 없이 숫자 입력 요청")
            return 0
        }
        #expect(preview.digits.isEmpty)
    }

    // MARK: 74차 끄기 전까지 유지

    private func reply(_ seq: Int, profile: String, delivery: String?, state: MessageState = .completed, topic: String = "top_1") -> Message {
        Message(id: "msg_\(seq)", topicID: topic, seq: seq, authorKind: .agent, authorProfile: profile,
                deliveryID: delivery, text: "답", state: state, createdAt: "2026-12-20T00:00:00Z")
    }

    private func userMessage(_ seq: Int) -> Message {
        Message(id: "msg_\(seq)", topicID: "top_1", seq: seq, authorKind: .user, text: "질문",
                state: .completed, createdAt: "2026-12-20T00:00:00Z")
    }

    @Test("완료·실패·중단된 답이어도 가장 최근 헤드 답이면 미리보기를 둔다")
    func latestHeadReplyShowsRegardlessOfState() {
        let dismissals = BrowserPreviewDismissals()
        for state in [MessageState.completed, .failed, .cancelled, .streaming] {
            let head = reply(2, profile: "head", delivery: "dlv_2", state: state)
            let items = [userMessage(1), head, reply(3, profile: "atlas", delivery: "dlv_3")]
            #expect(BrowserPreview.latestHeadDeliveryID(in: items, headProfile: "head") == "dlv_2")
            #expect(BrowserPreview.showsPreview(for: head, in: items, headProfile: "head", dismissals: dismissals))
            // 헤드가 아닌 직원 답, 헤드를 모를 때는 두지 않는다.
            #expect(!BrowserPreview.showsPreview(for: items[2], in: items, headProfile: "head", dismissals: dismissals))
            #expect(!BrowserPreview.showsPreview(for: head, in: items, headProfile: nil, dismissals: dismissals))
        }
    }

    @Test("더 새 헤드 답이 생기면 옛 답 아래에는 두지 않는다")
    func newerHeadReplyMovesPreview() {
        let dismissals = BrowserPreviewDismissals()
        let old = reply(2, profile: "head", delivery: "dlv_2")
        let newer = reply(4, profile: "head", delivery: "dlv_4", state: .streaming)
        let items = [userMessage(1), old, userMessage(3), newer]
        #expect(!BrowserPreview.showsPreview(for: old, in: items, headProfile: "head", dismissals: dismissals))
        #expect(BrowserPreview.showsPreview(for: newer, in: items, headProfile: "head", dismissals: dismissals))
        // 전달 id가 없는 헤드 메시지는 최근 전달로 세지 않는다.
        let orphan = reply(5, profile: "head", delivery: nil)
        #expect(BrowserPreview.latestHeadDeliveryID(in: items + [orphan], headProfile: "head") == "dlv_4")
    }

    @Test("닫으면 그 전달에서는 숨고, 새 헤드 전달에서 다시 보인다(주제별)")
    func closeHidesUntilNewHeadDelivery() {
        let dismissals = BrowserPreviewDismissals()
        let first = reply(2, profile: "head", delivery: "dlv_2")
        var items = [userMessage(1), first]
        dismissals.dismiss(topicID: "top_1", deliveryID: "dlv_2")
        #expect(!BrowserPreview.showsPreview(for: first, in: items, headProfile: "head", dismissals: dismissals))
        // 다른 주제의 같은 모양 답에는 영향이 없다.
        let other = reply(2, profile: "head", delivery: "dlv_9", topic: "top_2")
        #expect(BrowserPreview.showsPreview(for: other, in: [other], headProfile: "head", dismissals: dismissals))

        let second = reply(4, profile: "head", delivery: "dlv_4", state: .streaming)
        items += [userMessage(3), second]
        #expect(BrowserPreview.showsPreview(for: second, in: items, headProfile: "head", dismissals: dismissals))
        #expect(!BrowserPreview.showsPreview(for: first, in: items, headProfile: "head", dismissals: dismissals))
    }

    @Test("한 번 화면을 받은 뒤에는 화면이 사라져도 상자를 남길 표시가 유지된다")
    func boxStaysAfterFirstFrame() async throws {
        let preview = BrowserPreview()
        await preview.refresh { nil }
        #expect(!preview.hasShownFrame)
        await preview.refresh { try jpeg() }
        #expect(preview.hasShownFrame)
        await preview.refresh { nil }
        #expect(preview.frame == nil && preview.hasShownFrame)
        // 직접 누르기·숫자 입력은 화면이 다시 오면 그대로 쓸 수 있다.
        await preview.refreshFrame { try interactiveFrame() }
        #expect(preview.actionsEnabled)
    }

    @Test func reopeningRejectsFrameRequestedBeforeCollapse() async throws {
        let preview = BrowserPreview()
        let image = try jpeg()
        await preview.refresh {
            preview.toggleCollapse()
            preview.toggleCollapse()
            return image
        }
        #expect(preview.frame == nil)
    }

    @Test func newestRequestWinsEvenIfEarlierResponseArrivesLast() async throws {
        let preview = BrowserPreview()
        let image = try jpeg()
        await preview.refresh {
            await preview.refresh { image }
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
            return BrowserPreview.decodeThumbnail(data)
        }
        let image = try jpeg()
        await preview.refresh { image }
        report.finish()
        var recorded: [Bool] = []
        for await onMain in threads { recorded.append(onMain) }
        #expect(recorded == [false])
        #expect(preview.frame?.width == 4)
    }

    // REQ-04.AC-02
    @Test func clearDuringDecodingKeepsFrameEmpty() async throws {
        let (started, signalStart) = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let preview = BrowserPreview { data in
            signalStart.yield()
            release.wait()
            return BrowserPreview.decodeThumbnail(data)
        }
        let image = try jpeg()
        let request = Task { await preview.refresh { image } }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        preview.clear()
        release.signal()
        await request.value
        #expect(preview.frame == nil)
        // 같은 풀기 함수로 다음 요청은 정상 표시돼, 비어 있는 이유가 풀기 실패가 아님을 확인한다.
        release.signal()
        await preview.refresh { image }
        #expect(preview.frame?.width == 4)
    }
}
