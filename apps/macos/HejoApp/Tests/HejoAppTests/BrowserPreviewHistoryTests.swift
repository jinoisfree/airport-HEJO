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

/// 화면 없음을 확인하기 전 기다림을 시험이 한 번씩 넘긴다.
@MainActor
private final class BlankGate {
    private(set) var started = 0
    private(set) var cancelled = 0
    var passes = 0

    func wait(_ duration: Duration) async throws {
        #expect(duration == .seconds(3))
        started += 1
        do {
            while passes == 0 { try await Task.sleep(for: .milliseconds(1)) }
        } catch {
            cancelled += 1
            throw error
        }
        passes -= 1
    }
}

@MainActor
@Suite("헤드 브라우저 화면 다시 보기")
struct BrowserPreviewHistoryTests {
    private let dismissals = BrowserPreviewDismissals()
    private let gate = BlankGate()
    private let history: BrowserPreviewHistory
    private var rows: [Message] = []

    init() {
        history = Self.makeHistory(dismissals, gate)
    }

    private static func makeHistory(_ dismissals: BrowserPreviewDismissals, _ gate: BlankGate) -> BrowserPreviewHistory {
        BrowserPreviewHistory(dismissals: dismissals, blankWait: { try await gate.wait($0) }) {
            BrowserPreview { data in
                let height = data.count
                return CGContext(data: nil, width: 4096, height: height, bitsPerComponent: 8,
                                 bytesPerRow: 16384, space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
            }
        }
    }

    private func sync(_ topic: String) {
        history.select(topicID: topic)
        history.sync(topicID: topic, messages: rows, headProfile: "head")
    }

    /// 답 한 줄을 더한다. `tool`은 그 답이 쓴 도구, `role`은 위임 줄의 역할이다.
    @discardableResult
    private mutating func add(_ topic: String = "a", state: MessageState = .completed,
                              tool: String? = nil, role: String? = nil) -> Message {
        let id = String(rows.count + 1)
        let row = Message(
            id: id, topicID: topic, seq: rows.count + 1, authorKind: .agent, authorProfile: "head",
            deliveryID: "delivery-" + id, text: "", state: state, createdAt: "",
            activities: tool.map { [Activity(id: "act", kind: .tool, name: $0, label: "", state: .done, startedAt: "")] } ?? [],
            delegations: role.map {
                [DelegationLink(id: "dlg", role: $0, profile: "atlas", projectID: "p", topicID: "t", flightCode: "HJ1", title: "")]
            })
        rows.append(row)
        return row
    }

    private mutating func start(_ topic: String = "a", height: Int = 1) async throws -> Message {
        let row = add(topic, state: .streaming)
        sync(topic)
        let preview = try #require(history.preview(for: row))
        #expect(preview.frame == nil && !preview.collapsed)
        await preview.refresh { height > 0 ? Data(count: height) : nil }
        #expect(preview.frame?.height == (height > 0 ? height : nil))
        sync(topic)
        return row
    }

    @discardableResult
    private mutating func finish(_ state: MessageState = .completed) -> Message {
        rows[rows.count - 1].state = state
        let row = rows[rows.count - 1]
        sync(row.topicID)
        return row
    }

    /// 브라우저를 쓴 새 답과 그 뒤의 답을 더해 앞선 답을 밀어낸다(둘은 화면을 내지 않는다).
    private mutating func supersede(_ topic: String = "a") {
        add(topic, tool: "browser_navigate")
        add(topic)
        sync(topic)
    }

    private mutating func save(_ topic: String = "a", height: Int = 1) async throws -> Message {
        _ = try await start(topic, height: height)
        let row = finish()
        supersede(topic)
        return row
    }

    /// 살아 있는 화면을 가진 답의 번호.
    private func liveIDs(_ other: BrowserPreviewHistory? = nil) -> [String] {
        rows.filter { (other ?? history).preview(for: $0)?.polling == true }.map(\.id)
    }

    @Test mutating func finishAndReopenOriginal() async throws {
        _ = try await start()
        let original = finish()
        let saved = try #require(history.preview(for: original))
        for _ in 0..<2 {
            _ = try await start(height: 0)
            #expect(history.preview(for: finish())?.hasShownFrame == false)
            // 새 답이 브라우저를 쓰지 않았으면 보던 화면이 그대로 살아 있다.
            #expect(history.preview(for: original) === saved)
            #expect(saved.polling && saved.frame?.height == 1)
            #expect(history.reopen(topicID: "a", past: true) == original.id)
        }
        let current = try await start(height: 2)
        #expect(saved.finished && saved.collapsed && saved.frame == nil)
        saved.toggleCollapse()
        #expect(saved.frame?.height == 1)
        await saved.refresh { Issue.record("완료 뒤 서버 재조회"); return nil }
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
        _ = try await start()
        let first = finish()
        let preview = try #require(history.preview(for: first))
        #expect(preview.polling && preview.frame?.height == 1)
        await preview.refresh { Data(count: 2) }
        history.select(topicID: "b")
        #expect(preview.finished && preview.collapsed && preview.frame == nil)
        sync("a")
        #expect(history.preview(for: first) === preview)
        #expect(preview.polling && preview.frame == nil && !preview.canInteract)
        #expect(history.reopen(topicID: "a", past: true) == nil)
        let next = add(state: .streaming)
        sync("a")
        #expect(preview.polling)
        let newer = try #require(history.preview(for: next))
        await newer.refresh { Data(count: 1) }
        sync("a")
        #expect(newer.polling)
        #expect(preview.finished && preview.collapsed)
        #expect(history.reopen(topicID: "a", past: true) == first.id)
        #expect(preview.frame?.height == 2 && !preview.canInteract)
    }

    @Test(arguments: [MessageState.failed, .cancelled])
    mutating func latestUnsuccessfulDeliveryIsLiveOnly(_ state: MessageState) async throws {
        _ = try await start()
        let first = finish(state)
        let preview = try #require(history.preview(for: first))
        #expect(preview.polling && preview.frame != nil)
        history.select(topicID: "b")
        history.select(topicID: "a")
        #expect(preview.frame == nil && history.preview(for: first) == nil)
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
        #expect(history.preview(for: finish()) === fresh)
        #expect(history.reopen(topicID: "a", past: true) == past.id)
    }

    @Test mutating func screenHandoffPurgesLatestSavedOnTopicChange() async throws {
        _ = try await start()
        let row = finish()
        let saved = try #require(history.preview(for: row))
        sync("b")
        history.setScreenActive(true)
        history.setScreenActive(false)
        sync("a")
        #expect(history.reopen(topicID: "a", past: true) == nil)
        #expect(!saved.hasShownFrame && saved.frame == nil)
    }

    @Test mutating func enforceLimitsAndPurge() async throws {
        var first: [String: Message] = [:]
        var inA: [Message] = []
        for _ in 0..<3 { inA.append(try await save()) }
        #expect(inA.allSatisfy { history.preview(for: $0)?.finished == true })
        inA.append(try await save())
        #expect(history.preview(for: inA[0]) == nil)
        #expect(inA.dropFirst().allSatisfy { history.preview(for: $0)?.finished == true })
        for topic in ["b", "c", "d", "e"] { first[topic] = try await save(topic) }
        sync("a")
        #expect(history.preview(for: inA[1]) != nil)
        _ = try await save("f")
        sync("a")
        #expect(history.reopen(topicID: "a", past: true) == nil)
        for topic in ["b", "c", "d", "e", "f"] { _ = try await save(topic) }
        let b = try #require(first["b"]), c = try #require(first["c"])
        sync("b")
        #expect(history.preview(for: b) != nil)
        _ = try await save("f")
        sync("b")
        #expect(history.preview(for: b) == nil)
        sync("c")
        #expect(history.preview(for: c) != nil)
        history.clear()
        let exact = try await save(height: 2048)
        #expect(history.preview(for: exact) != nil)
        let tooLarge = try await save(height: 2049)
        #expect(history.preview(for: tooLarge) == nil)
        #expect(history.preview(for: exact) != nil)
        let small = try await save()
        #expect(history.preview(for: exact) == nil)
        for state in [MessageState.cancelled, .failed] {
            _ = try await start()
            let row = finish(state)
            let live = try #require(history.preview(for: row))
            supersede()
            #expect(live.frame == nil)
            #expect(history.preview(for: row) == nil)
        }
        let current = try await start()
        let active = try #require(history.preview(for: current))
        #expect(history.preview(for: small) != nil)
        await active.refresh { throw HejoError.forbidden(ServerMessage()) }
        #expect(active.frame == nil && history.preview(for: small) == nil)
        _ = try await start()
        let removed = finish()
        rows.removeLast()
        sync("a")
        #expect(history.preview(for: removed) == nil)
    }

    // MARK: 살아 있는 답 고르기

    @Test("가장 새 헤드 답이면 상태와 관계없이 화면을 둔다", arguments: [MessageState.completed, .failed, .cancelled, .streaming])
    mutating func newestHeadReplyIsLiveRegardlessOfState(_ state: MessageState) throws {
        let head = add(state: state)
        var staff = add()
        staff.authorProfile = "atlas"
        rows[1] = staff
        sync("a")
        #expect(history.preview(for: head)?.polling == true)
        // 헤드가 아닌 직원 답, 헤드를 모를 때는 두지 않는다.
        #expect(history.preview(for: staff) == nil)
        history.sync(topicID: "a", messages: rows, headProfile: nil)
        #expect(history.preview(for: head) == nil)
    }

    @Test("브라우저를 쓴 적 없는 앞선 답과 전달 id가 없는 답에는 두지 않는다")
    mutating func newerHeadReplyTakesOver() {
        let old = add()
        sync("a")
        #expect(liveIDs() == [old.id])
        let newer = add(state: .streaming)
        var orphan = add()
        orphan.deliveryID = nil
        rows[2] = orphan
        sync("a")
        #expect(liveIDs() == [newer.id])
    }

    @Test("이어 물어도 브라우저를 마지막으로 쓴 답을 함께 살려 둔다", arguments: ["browser_click", "hejo_secure_input"])
    mutating func lastBrowserReplyStaysLive(_ tool: String) {
        add(tool: "browser_navigate")
        let used = add(tool: tool)
        add(tool: "web_search")
        let newest = add(state: .streaming)
        sync("a")
        #expect(liveIDs() == [used.id, newest.id])
    }

    @Test("그 뒤에 일을 맡긴 답도 살려 두고 보고 줄은 세지 않는다", arguments: ["sent", "report"])
    mutating func delegatingReplyStaysLive(_ role: String) {
        add(role: "sent")
        let a0 = add(tool: "browser_navigate")
        add(role: role)
        let a = add(role: role)
        let b = add(state: .streaming)
        sync("a")
        #expect(liveIDs() == (role == "sent" ? [a0.id, a.id, b.id] : [a0.id, b.id]))
    }

    @Test("닫은 답은 숨고 더 옛 답으로 대신하지 않으며 새 답은 다시 보인다(주제별)")
    mutating func closedReplyStaysHidden() async throws {
        add(tool: "browser_navigate")
        let first = add(state: .streaming)
        var other = first
        other.topicID = "b"
        sync("a")
        let preview = try #require(history.preview(for: first))
        await preview.refresh { Data(count: 1) }
        sync("a")
        // 화면의 '닫기'가 하는 일.
        preview.discard()
        dismissals.dismiss(topicID: "a", deliveryID: "delivery-2")
        #expect(history.preview(for: first) == nil)
        finish()
        #expect(liveIDs().isEmpty)
        let second = add(state: .streaming)
        sync("a")
        #expect(liveIDs() == [second.id])
        #expect(history.reopen(topicID: "a", past: true) == nil)
        // 다른 주제의 같은 전달 id에는 영향이 없다.
        history.select(topicID: "b")
        history.sync(topicID: "b", messages: [other], headProfile: "head")
        #expect(history.preview(for: other)?.polling == true)
    }

    @Test("새 이력, 보안 화면 켬·끔, 주제 재진입 뒤에도 같은 답을 고른다")
    mutating func sameRepliesAreChosenAgain() {
        let a0 = add(tool: "browser_navigate")
        let a = add(role: "sent")
        add()
        let b = add()
        let expected = [a0.id, a.id, b.id]
        sync("a")
        #expect(liveIDs() == expected)
        history.setScreenActive(true)
        #expect(liveIDs().isEmpty)
        history.setScreenActive(false)
        sync("a")
        #expect(liveIDs() == expected)
        sync("b")
        #expect(liveIDs().isEmpty)
        sync("a")
        #expect(liveIDs() == expected)
        let fresh = Self.makeHistory(dismissals, gate)
        fresh.select(topicID: "a")
        fresh.sync(topicID: "a", messages: rows, headProfile: "head")
        #expect(liveIDs(fresh) == expected)
    }

    @Test("맡긴 직원의 화면만 보인 답도 화면을 지운 뒤 다시 고른다")
    mutating func replyThatShowedAScreenIsChosenAgain() async throws {
        let a = add(role: "sent")
        sync("a")
        let preview = try #require(history.preview(for: a))
        await preview.refresh { Data(count: 1) }
        let b = add(role: "sent")
        sync("a")
        #expect(liveIDs() == [a.id, b.id])
        history.setScreenActive(true)
        history.setScreenActive(false)
        sync("a")
        #expect(liveIDs() == [a.id, b.id])
        #expect(history.preview(for: a) !== preview)
        sync("b")
        sync("a")
        #expect(liveIDs() == [a.id, b.id])
    }

    /// 끼어든 글이 들어오면 먼저 시작한 답의 번호가 뒤에 시작한 답보다 커진다. 만들어진 순서는 그대로다.
    @Test("글이 끼어들어 앞선 답의 번호가 커져도 만들어진 순서로 고르고 다시 연다")
    mutating func movedReplyKeepsItsPlace() async throws {
        add(state: .streaming)
        rows[0].createdAt = "2026-01-01T00:00:01Z"
        sync("a")
        let old = try #require(history.preview(for: rows[0]))
        await old.refresh { Data(count: 1) }
        add(state: .streaming)
        rows[1].createdAt = "2026-01-01T00:00:02Z"
        sync("a")
        #expect(liveIDs() == ["1", "2"])
        let new = try #require(history.preview(for: rows[1]))

        // 끼어든 글이 3번이 되고 앞선 답은 4번으로 옮겨진다.
        rows[0].seq = 4
        rows[0].state = .completed
        sync("a")
        #expect(liveIDs() == ["1", "2"])
        #expect(history.preview(for: rows[0]) === old && history.preview(for: rows[1]) === new)
        await new.refresh { Data(count: 2) }
        sync("a")
        #expect(old.finished && old.collapsed && liveIDs() == ["2"])
        #expect(history.reopen(topicID: "a", past: false) == "2")
        #expect(history.reopen(topicID: "a", past: true) == "1")
        #expect(old.frame?.height == 1)

        add(state: .streaming)
        rows[2].seq = 5
        rows[2].createdAt = "2026-01-01T00:00:03Z"
        sync("a")
        #expect(liveIDs() == ["2", "3"] && history.preview(for: rows[1]) === new)
        sync("b")
        sync("a")
        #expect(liveIDs() == ["2", "3"])
        #expect(history.reopen(topicID: "a", past: true) == "1")
    }

    // MARK: 앞선 답의 보관

    @Test("새 답의 첫 화면만으로 앞선 답이 보관되고 다시 살아나지 않는다")
    mutating func firstFrameOfNewReplyArchivesOlder() async throws {
        _ = try await start()
        let a = finish()
        let old = try #require(history.preview(for: a))
        let b = add(state: .streaming)
        sync("a")
        #expect(old.polling && liveIDs() == [a.id, b.id])
        let new = try #require(history.preview(for: b))
        await new.refresh { Data(count: 2) }
        // sync를 다시 부르지 않는다.
        #expect(await waitUntil { old.finished })
        #expect(history.preview(for: a) === old && old.collapsed)
        #expect(new.polling && new.frame?.height == 2)
        finish()
        #expect(liveIDs() == [b.id])
        sync("b")
        sync("a")
        #expect(liveIDs() == [b.id])
        history.setScreenActive(true)
        history.setScreenActive(false)
        sync("a")
        #expect(liveIDs() == [b.id])
        #expect(history.reopen(topicID: "a", past: true) == a.id)
        #expect(old.frame?.height == 1)
    }

    @Test("조작 중에는 미루고, 권한 반환만으로 상자가 사라진다")
    mutating func releasingControlEndsOlder() async throws {
        _ = try await start()
        let a = finish()
        let old = try #require(history.preview(for: a))
        await old.takeControl(BrowserPreviewControl(topicID: "a", deliveryID: "delivery-1")) { _, _ in }
        #expect(old.control != nil)
        let b = add(state: .streaming, tool: "browser_navigate")
        sync("a")
        let new = try #require(history.preview(for: b))
        await new.refresh { Data(count: 2) }
        add()
        sync("a")
        // 새 답이 화면을 냈고 목록에서도 밀려났지만 권한이 끊기지 않는다.
        #expect(history.preview(for: a) === old)
        #expect(old.control != nil && !old.finished)
        await old.releaseControl { _ in }
        #expect(await waitUntil { old.finished })
        #expect(history.preview(for: a) == nil)
        #expect(history.reopen(topicID: "a", past: true) == b.id)
        sync("a")
        #expect(history.preview(for: a) == nil)
    }

    @Test("조작 중 다른 답의 조회가 거절돼도 화면을 보였거나 없어진 것으로 세지 않는다")
    mutating func staleReadsNeitherShowNorEnd() async throws {
        let stale = HejoError.conflict(.other, ServerMessage(code: "preview_stale"))
        let gate = self.gate
        _ = try await start()
        let a = finish()
        let old = try #require(history.preview(for: a))
        await old.takeControl(BrowserPreviewControl(topicID: "a", deliveryID: "delivery-1")) { _, _ in }
        let b = add(role: "sent")
        let c = add(state: .streaming)
        sync("a")
        for row in [b, c, b, c] {
            let refused = try #require(history.preview(for: row))
            await refused.refresh { throw stale }
            sync("a")
            #expect(!refused.hasShownFrame)
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(gate.started == 0 && old.control != nil)
        #expect(liveIDs() == [a.id, b.id, c.id])

        // 권한을 돌려준 뒤에도 새 답이 화면을 내지 않았으므로 A가 이어진다.
        await old.releaseControl { _ in }
        await old.refresh { Data(count: 1) }
        sync("a")
        #expect(liveIDs() == [a.id, b.id, c.id] && old.hasImage)

        // 화면을 보였던 앞선 답의 조회가 거절된 것도 화면 없음이 아니다.
        try await Task.sleep(for: .milliseconds(20))
        let count = gate.started
        for _ in 0..<2 {
            await old.refresh { throw stale }
            sync("a")
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(!old.hasImage && gate.started == count)
        #expect(history.preview(for: a) === old && old.polling)
    }

    @Test("확대 창에서 그리는 동안 미루고, 마지막 화면을 크게 본 창은 유지한다")
    mutating func draftingDefersAndEnlargedEntryFollows() async throws {
        _ = try await start()
        let a = finish()
        let old = try #require(history.preview(for: a))
        #expect(history.enlargedEntry == nil)
        old.enlarged = true
        old.drafting = true
        let b = add(state: .streaming)
        sync("a")
        let new = try #require(history.preview(for: b))
        await new.refresh { Data(count: 2) }
        sync("a")
        #expect(!old.finished && history.enlargedEntry?.preview === old)
        #expect(history.enlargedEntry?.topicID == "a" && history.enlargedEntry?.deliveryID == "delivery-1")
        old.drafting = false
        #expect(await waitUntil { old.finished })
        #expect(!old.enlarged && history.enlargedEntry == nil)
        #expect(history.preview(for: a) === old)

        old.toggleCollapse()
        old.enlarged = true
        finish()
        #expect(history.enlargedEntry?.preview === old)
        sync("b")
        #expect(!old.enlarged && history.enlargedEntry == nil)

        // 목록에서 행이 빠지면 살아 있는 화면의 창도 정리된다.
        sync("a")
        let current = try #require(history.preview(for: rows[1]))
        current.enlarged = true
        #expect(history.enlargedEntry?.deliveryID == "delivery-2")
        rows.removeLast()
        sync("a")
        #expect(!current.enlarged && history.enlargedEntry == nil)
        #expect(history.preview(for: a) === old)
    }

    @Test("직원이 끝나고 보고 답이 생기면 앞선 답이 마지막 화면으로 보관된다")
    mutating func blankOlderReplyIsArchived() async throws {
        let a = add(role: "sent")
        sync("a")
        let preview = try #require(history.preview(for: a))
        await preview.refresh { Data(count: 1) }
        await preview.refresh { nil }
        sync("a")
        try await Task.sleep(for: .milliseconds(20))
        // 가장 새 답은 화면이 없어도 상자를 유지한다.
        #expect(gate.started == 0 && preview.polling)
        let report = add(role: "report")
        sync("a")
        let gate = self.gate
        #expect(await waitUntil { gate.started == 1 })
        #expect(preview.polling)
        await preview.refresh { nil }
        gate.passes = 1
        #expect(await waitUntil { preview.finished })
        #expect(history.preview(for: a) === preview && liveIDs() == [report.id])
        sync("a")
        #expect(liveIDs() == [report.id])
        #expect(history.reopen(topicID: "a", past: true) == a.id)
        #expect(preview.frame?.height == 1)
    }

    @Test("잠깐의 화면 없음, 접힘, 일시정지, 목록 밖 행으로는 보관하지 않는다")
    mutating func shortOrChosenBlankIsKept() async throws {
        _ = try await start()
        let a = finish()
        let preview = try #require(history.preview(for: a))
        add()
        sync("a")
        let gate = self.gate
        await preview.refresh { nil }
        #expect(await waitUntil { gate.started == 1 })
        await preview.refresh { Data(count: 1) }
        #expect(await waitUntil { gate.cancelled == 1 })

        preview.toggleCollapse()
        sync("a")
        try await Task.sleep(for: .milliseconds(20))
        #expect(gate.started == 1)
        preview.toggleCollapse()
        await preview.refresh { nil }
        #expect(await waitUntil { gate.started == 2 })
        preview.paused = true
        #expect(await waitUntil { gate.cancelled == 2 })
        preview.paused = false
        await preview.refresh { Data(count: 1) }
        sync("a")
        try await Task.sleep(for: .milliseconds(20))
        let count = gate.started

        // 목록 밖으로 밀려난 행은 모델을 비우고 조회를 멈춘다. 다시 조회해 화면 없음을 받은 뒤에만 기다린다.
        preview.clear()
        try await Task.sleep(for: .milliseconds(20))
        #expect(gate.started == count)
        await preview.refresh { nil }
        #expect(await waitUntil { gate.started == count + 1 })
        #expect(preview.polling && history.preview(for: a) === preview)
        gate.passes = 1
        #expect(await waitUntil { preview.finished })
    }

    @Test("연결이 끊긴 동안에는 앞선 답을 보관하지 않고, 다시 이어지면 같은 화면이 살아난다")
    mutating func lostConnectionKeepsOlderReply() async throws {
        _ = try await start()
        let a = finish()
        let preview = try #require(history.preview(for: a))
        add()
        sync("a")
        let gate = self.gate
        gate.passes = 5
        for _ in 0..<3 {
            await preview.refresh { throw URLError(.networkConnectionLost) }
            sync("a")
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!preview.hasImage && !preview.reconnecting && preview.notice == nil)
        #expect(gate.started == 0 && preview.polling && history.preview(for: a) === preview)
        await preview.refresh { Data(count: 2) }
        #expect(preview.frame?.height == 2)

        // 화면 없음을 받은 뒤 끊기면 다시 이어져 화면 없음을 받을 때부터 새로 기다린다.
        gate.passes = 0
        await preview.refresh { nil }
        await preview.refresh { nil }
        #expect(await waitUntil { gate.started == 1 })
        await preview.refresh { throw URLError(.networkConnectionLost) }
        #expect(await waitUntil { gate.cancelled == 1 })
        #expect(preview.polling && history.preview(for: a) === preview)
        await preview.refresh { nil }
        gate.passes = 1
        #expect(await waitUntil { preview.finished })
    }

    @Test("큰 화면은 하나만 열리고, 조작하거나 그리는 창은 다른 답이 밀어내지 않는다")
    mutating func onlyOneEnlarged() async throws {
        _ = try await start()
        let old = try #require(history.preview(for: finish()))
        let next = add()
        sync("a")
        let new = try #require(history.preview(for: next))
        #expect(old.polling && new.polling && history.canEnlarge(old) && history.canEnlarge(new))
        history.enlarge(old)
        #expect(old.enlarged && history.canEnlarge(new))
        history.enlarge(new)
        #expect(!old.enlarged && new.enlarged && history.enlargedEntry?.preview === new)

        history.enlarge(old)
        old.drafting = true
        #expect(!history.canEnlarge(new) && history.canEnlarge(old))
        history.enlarge(new)
        #expect(old.enlarged && !new.enlarged && history.enlargedEntry?.preview === old)
        old.drafting = false
        await old.takeControl(BrowserPreviewControl(topicID: "a", deliveryID: "delivery-1")) { _, _ in }
        #expect(old.control != nil && !history.canEnlarge(new))
        await old.releaseControl { _ in }
        history.enlarge(new)
        #expect(!old.enlarged && new.enlarged)
    }

    @Test("살아 있는 화면과 기다림이 있어도 이력이 해제된다")
    mutating func historyIsReleased() async throws {
        let a = add(tool: "browser_navigate")
        add()
        var fresh: BrowserPreviewHistory? = Self.makeHistory(dismissals, gate)
        weak let released = fresh
        fresh?.select(topicID: "a")
        fresh?.sync(topicID: "a", messages: rows, headProfile: "head")
        let preview = try #require(fresh?.preview(for: a))
        await preview.refresh { Data(count: 1) }
        await preview.refresh { nil }
        let gate = self.gate
        #expect(await waitUntil { gate.started == 1 })
        fresh = nil
        #expect(await waitUntil { released == nil })
        gate.passes = 1
    }
}
