import AppKit
import HejoCore
import Testing
@testable import HejoApp

private extension BrowserPreview {
    /// 화면 한 장(입력 가능한 그림)을 받는다. 그림 바이트는 시험의 풀기 함수가 크기로 바꾼다.
    func refresh(_ fetch: () async throws -> Data?) async {
        await refreshFrame {
            try await fetch().map { BrowserPreviewFrame(jpeg: $0, frameID: "frm_h." + UUID().uuidString, width: 1, height: 1) }
        }
    }
}

@MainActor
@Suite("헤드 브라우저 화면 다시 보기")
struct BrowserPreviewHistoryTests {
    private let history = BrowserPreviewHistory {
        BrowserPreview { data in
            let height = data.count
            return CGContext(data: nil, width: 4096, height: height, bitsPerComponent: 8,
                             bytesPerRow: 16384, space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
    }
    private var rows: [Message] = []

    private func sync(_ topic: String) {
        history.select(topicID: topic)
        history.sync(topicID: topic, messages: rows, headProfile: "head")
    }

    private mutating func start(_ topic: String = "a", height: Int = 1) async throws -> Message {
        let id = String(rows.count + 1)
        let row = Message(id: id, topicID: topic, seq: rows.count + 1, authorKind: .agent,
                          authorProfile: "head", deliveryID: "delivery-" + id,
                          text: "", state: .streaming, createdAt: "")
        rows.append(row)
        sync(topic)
        let preview = try #require(history.preview(for: row))
        #expect(preview.frame == nil && !preview.collapsed)
        await preview.refresh { height > 0 ? Data(count: height) : nil }
        #expect(preview.frame?.height == (height > 0 ? height : nil))
        return row
    }

    @discardableResult
    private mutating func finish(_ state: MessageState = .completed) -> Message {
        rows[rows.count - 1].state = state
        let row = rows[rows.count - 1]
        sync(row.topicID)
        return row
    }

    @Test mutating func finishAndReopenOriginal() async throws {
        _ = try await start()
        let original = finish()
        let saved = try #require(history.preview(for: original))
        #expect(saved.collapsed && saved.frame == nil)
        for _ in 0..<2 {
            _ = try await start(height: 0)
            #expect(history.preview(for: finish()) == nil)
            #expect(saved.collapsed && saved.frame == nil)
        }
        saved.toggleCollapse()
        #expect(saved.frame?.height == 1)
        await saved.refresh { Issue.record("완료 뒤 서버 재조회"); return nil }
        let current = try await start(height: 2)
        #expect(history.reopen(topicID: "a", past: false) == current.id)
        let live = try #require(history.preview(for: current))
        live.toggleCollapse()
        #expect(history.reopen(topicID: "a", past: false) == current.id)
        #expect(live.polling && live.frame == nil)
        #expect(history.reopen(topicID: "a", past: true) == original.id)
        sync("b")
        #expect(saved.collapsed && saved.frame == nil)
        #expect(history.reopen(topicID: "a", past: true) == nil)
        sync("a")
        #expect(history.reopen(topicID: "a", past: true) == original.id)
        #expect(saved.frame?.height == 1)
    }

    @Test mutating func latestCompletedStaysLiveUntilSuperseded() async throws {
        let first = try await start()
        let preview = try #require(history.preview(for: first))
        rows[0].state = .completed
        history.sync(topicID: "a", messages: rows, headProfile: "head", latestLiveDeliveryID: first.deliveryID)
        #expect(history.preview(for: rows[0]) === preview)
        #expect(preview.polling && preview.frame?.height == 1)
        await preview.refresh { Data(count: 2) }
        history.select(topicID: "b")
        #expect(preview.finished && preview.collapsed && preview.frame == nil)
        history.select(topicID: "a")
        history.sync(topicID: "a", messages: rows, headProfile: "head", latestLiveDeliveryID: first.deliveryID)
        #expect(history.preview(for: rows[0]) === preview)
        #expect(preview.polling && preview.frame == nil && !preview.canInteract)
        #expect(history.reopen(topicID: "a", past: true) == nil)
        let next = Message(id: "2", topicID: "a", seq: 2, authorKind: .agent, authorProfile: "head",
                           deliveryID: "delivery-2", text: "", state: .streaming, createdAt: "")
        rows.append(next)
        history.sync(topicID: "a", messages: rows, headProfile: "head", latestLiveDeliveryID: next.deliveryID)
        #expect(history.preview(for: next)?.polling == true)
        #expect(preview.finished && preview.collapsed)
        #expect(history.reopen(topicID: "a", past: true) == first.id)
        #expect(preview.frame?.height == 2 && !preview.canInteract)
    }

    @Test(arguments: [MessageState.failed, .cancelled])
    mutating func latestUnsuccessfulDeliveryIsLiveOnly(_ state: MessageState) async throws {
        let first = try await start()
        rows[0].state = state
        history.sync(topicID: "a", messages: rows, headProfile: "head", latestLiveDeliveryID: first.deliveryID)
        let preview = try #require(history.preview(for: rows[0]))
        #expect(preview.polling && preview.frame != nil)
        history.select(topicID: "b")
        history.select(topicID: "a")
        #expect(preview.frame == nil && history.preview(for: rows[0]) == nil)
        #expect(history.reopen(topicID: "a", past: true) == nil)
    }

    @Test mutating func rejectLateFrames() async throws {
        let a = try await start()
        let preview = try #require(history.preview(for: a))
        await preview.refresh { nil }
        #expect(preview.frame == nil)
        await preview.refresh { Data(count: 2) }
        await preview.refresh { throw URLError(.timedOut) }
        #expect(preview.frame == nil)
        await preview.refresh {
            finish()
            _ = try await start(height: 3)
            return Data(count: 4)
        }
        #expect(preview.collapsed && preview.frame == nil)
        preview.toggleCollapse()
        #expect(preview.frame?.height == 2)
        #expect(history.preview(for: rows[1])?.frame?.height == 3)
        let old = try #require(history.preview(for: rows[1]))
        await old.refresh {
            history.clear()
            sync("a")
            return Data(count: 5)
        }
        #expect(old.frame == nil && preview.frame == nil)
        let fresh = try #require(history.preview(for: rows[1]))
        #expect(fresh !== old && fresh.frame == nil)
    }

    @Test mutating func screenHandoffDiscardsLiveAndLateFramesOnly() async throws {
        _ = try await start()
        let past = finish()
        let row = try await start(height: 2)
        let preview = try #require(history.preview(for: row))
        preview.paused = true
        preview.digits = "1"
        await preview.refresh {
            history.setScreenActive(true)
            sync("a")
            #expect(history.preview(for: row) == nil)
            #expect(history.reopen(topicID: "a", past: true) == nil)
            history.setScreenActive(false)
            sync("a")
            return Data(count: 3)
        }
        #expect(preview.finished && preview.frame == nil && preview.digits.isEmpty)
        preview.toggleCollapse()
        preview.toggleCollapse()
        #expect(preview.frame == nil)
        let fresh = try #require(history.preview(for: row))
        #expect(fresh !== preview && fresh.frame == nil)
        #expect(history.preview(for: finish()) == nil)
        #expect(history.reopen(topicID: "a", past: true) == past.id)
    }

    @Test mutating func screenHandoffPurgesLatestSavedOnTopicChange() async throws {
        let row = try await start()
        rows[0].state = .completed
        history.sync(topicID: "a", messages: rows, headProfile: "head", latestLiveDeliveryID: row.deliveryID)
        let saved = try #require(history.preview(for: row))
        sync("b")
        history.setScreenActive(true)
        history.setScreenActive(false)
        sync("a")
        #expect(history.reopen(topicID: "a", past: true) == nil)
        #expect(!saved.hasShownFrame && saved.frame == nil)
    }

    @Test mutating func enforceLimitsAndPurge() async throws {
        for _ in 0..<3 {
            _ = try await start()
            finish()
        }
        #expect(rows.allSatisfy { history.preview(for: $0) != nil })
        _ = try await start()
        finish()
        #expect(history.preview(for: rows[0]) == nil)
        #expect(rows.dropFirst().allSatisfy { history.preview(for: $0) != nil })
        for topic in ["b", "c", "d", "e"] {
            _ = try await start(topic)
            finish()
        }
        sync("a")
        #expect(history.preview(for: rows[1]) != nil)
        _ = try await start("f")
        finish()
        sync("a")
        #expect(history.reopen(topicID: "a", past: true) == nil)
        for topic in ["b", "c", "d", "e", "f"] {
            _ = try await start(topic)
            finish()
        }
        sync("b")
        #expect(history.preview(for: rows[4]) != nil)
        _ = try await start("f")
        finish()
        sync("b")
        #expect(history.preview(for: rows[4]) == nil)
        sync("c")
        #expect(history.preview(for: rows[5]) != nil)
        history.clear()
        _ = try await start(height: 2048)
        let exact = finish()
        #expect(history.preview(for: exact) != nil)
        _ = try await start(height: 2049)
        #expect(history.preview(for: finish()) == nil)
        #expect(history.preview(for: exact) != nil)
        _ = try await start()
        let small = finish()
        #expect(history.preview(for: exact) == nil)
        for state in [MessageState.cancelled, .failed] {
            let row = try await start()
            let live = try #require(history.preview(for: row))
            finish(state)
            #expect(live.frame == nil)
            #expect(history.preview(for: row) == nil)
        }
        let current = try await start()
        let active = try #require(history.preview(for: current))
        await active.refresh { throw HejoError.forbidden(ServerMessage()) }
        #expect(active.frame == nil && history.preview(for: small) == nil)
        _ = try await start()
        let removed = finish()
        rows.removeLast()
        sync("a")
        #expect(history.preview(for: removed) == nil)
    }
}
