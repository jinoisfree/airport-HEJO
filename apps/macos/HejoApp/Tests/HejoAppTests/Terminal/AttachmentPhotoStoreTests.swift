// 일반 채팅·관제실 말풍선의 보낸 사진(docs/changes/chat-sent-photos/handoff.md 4.2절 A1~A9).
// 저장소는 가짜 읽기 원본으로, 말풍선은 실제 `MessageRow`를 창의 `NSHostingView`에 올려 손쉬운 사용 트리로 확인한다.
// 사진은 코드로 만든 PNG·JPEG이고, 실제 키체인·`~/.hermes`·서버를 쓰지 않는다.
import AppKit
import CoreGraphics
import Foundation
import HejoCore
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import HejoApp

// MARK: 도구

/// `width`×`height` 한 색 그림.
private func sampleImage(_ width: Int, _ height: Int, type: UTType) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 0.9, green: 0.2, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

private func samplePNG(_ width: Int = 4, _ height: Int = 3) -> Data {
    sampleImage(width, height, type: .png)
}

private struct FakeFailure: Error {}

/// 채팅 행의 보임 여부를 시험이 정하는 사진 타일.
@MainActor @Observable private final class TileProbe {
    var visible = false
    /// 바꾸면 타일을 새로 만든다.
    var generation = 0
    @ObservationIgnored var height: CGFloat = 0
}

private struct TileHost: View {
    let probe: TileProbe
    let photos: AttachmentPhotoStore
    let attachment: HejoCore.Attachment

    var body: some View {
        MessageAttachmentsView(attachments: [attachment], topicID: "topic_a", photos: photos)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { probe.height = $0 }
            .environment(\.isRowVisible, probe.visible)
            .id(probe.generation)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// 가짜 사진 읽기 원본. 부른 차례를 기록하고, 문이 있으면 열릴 때까지 답하지 않는다.
private final class FakePhotoSource: AttachmentPhotoSource, @unchecked Sendable {
    enum Reply {
        case bytes(Data)
        case failure
        case error(Error)
    }

    private let lock = NSLock()
    private var log: [String] = []
    private var replies: [String: Reply] = [:]
    private let fallback: Reply
    let gate: MockGate?

    init(_ fallback: Reply = .bytes(samplePNG()), gate: MockGate? = nil) {
        self.fallback = fallback
        self.gate = gate
    }

    var calls: [String] { lock.withLock { log } }

    func set(_ attachmentID: String, _ reply: Reply) { lock.withLock { replies[attachmentID] = reply } }

    func attachmentImage(topicID: String, attachmentID: String) async throws -> AttachmentImage {
        let reply: Reply = lock.withLock {
            log.append("\(topicID)/\(attachmentID)")
            return replies[attachmentID] ?? fallback
        }
        if let gate { await gate.wait() }
        switch reply {
        case .bytes(let data):
            return AttachmentImage(id: attachmentID, name: "a.png", mime: "image/png", size: data.count, data: data)
        case .failure:
            throw FakeFailure()
        case .error(let error):
            throw error
        }
    }
}

private typealias Key = AttachmentPhotoStore.Key

private func key(_ id: String, topic: String = "topic_a") -> Key { Key(topicID: topic, attachmentID: id) }

/// 첨부 JSON(계약 5절 `Attachment`).
private func attachmentJSON(_ id: String, _ name: String, kind: String) -> String {
    let mime = kind == "image" ? "image/png" : "application/pdf"
    return #"{"id":"\#(id)","name":"\#(name)","mime":"\#(mime)","size":10,"kind":"\#(kind)"}"#
}

/// 첨부가 붙은 사용자 메시지 JSON.
private func userMessageJSON(_ id: String, topic: String, seq: Int, attachments: [String]) -> String {
    let base = Fixture.message(id, topic: topic, seq: seq, user: true, text: "사진 봐 줘")
    return String(base.dropLast()) + #","attachments":[\#(attachments.joined(separator: ","))]}"#
}

/// 사진 응답 JSON(`GET /topics/{id}/attachments/{id}`).
private func photoReply(_ id: String, _ name: String, _ data: Data = samplePNG(), mime: String = "image/png") -> MockReply {
    .ok(#"{"id":"\#(id)","name":"\#(name)","mime":"\#(mime)","size":\#(data.count),"data_base64":"\#(data.base64EncodedString())"}"#)
}

private func searchReply(name: String = "검색 결과.jpg", size: Int) -> String {
    let reply = Fixture.message("msg_run", seq: 2, text: "가격 비교", delivery: "dlv_run")
    let photo = #"{"id":"att_search","name":"\#(name)","mime":"image/jpeg","size":\#(size),"kind":"image"}"#
    return String(reply.dropLast()) + #","attachments":[\#(photo)]}"#
}

/// 창에 올린 뷰와 그 손쉬운 사용 트리. `AXUIElementCreateApplication(getpid())`에서 이 창의 고유 제목인 창을 찾아 읽는다
/// (TopicStartTests의 `TopicStartWindow`와 같은 방식). 손쉬운 사용 권한이 없어 읽을 수 없으면 시험을 실패로 남긴다.
@MainActor
private final class AXScene {
    struct Element {
        let identifier: String
        let label: String
        let object: AXUIElement
    }

    let window: NSWindow
    let hosting: NSHostingView<AnyView>

    init<V: View>(_ view: V, width: CGFloat = 408) {
        NSApplication.shared.finishLaunching()
        window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: width, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "hejo-test-chatphoto-" + UUID().uuidString
        hosting = NSHostingView(rootView: AnyView(
            view.frame(width: width)
                .environment(\.palette, TerminalPalette.make(isDark: true))
                .environment(\.hejoReduceMotion, true)))
        window.contentView = hosting
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    func elements() -> [Element] {
        hosting.layoutSubtreeIfNeeded()
        guard let windows = attribute(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as String) as? [AXUIElement],
              let mine = windows.first(where: { attribute($0, kAXTitleAttribute as String) as? String == window.title })
        else {
            Issue.record("AX 트리를 읽지 못했다(AXIsProcessTrusted=\(AXIsProcessTrusted()))")
            return []
        }
        var out: [Element] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard depth < 60 else { return }
            let identifier = attribute(element, kAXIdentifierAttribute as String) as? String ?? ""
            let title = attribute(element, kAXTitleAttribute as String) as? String ?? ""
            let label = title.isEmpty ? attribute(element, kAXDescriptionAttribute as String) as? String ?? "" : title
            if !identifier.isEmpty || !label.isEmpty { out.append(Element(identifier: identifier, label: label, object: element)) }
            for child in (attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
        }
        walk(mine, 0)
        return out
    }

    func photos() -> [Element] { elements().filter { $0.identifier == MessagePhotoTile.identifier } }

    func labels() -> [String] { elements().map(\.label) }

    func popoverShown() -> Bool {
        NSApp.windows.contains { $0.isVisible && $0 !== window && String(describing: type(of: $0)).contains("Popover") }
    }
}

/// 실제 화면처럼 `MessageRow`로 그 메시지를 그린다.
@MainActor
private func row(_ message: Message, _ model: TerminalModel) -> some View {
    MessageRow(message: message, members: [], gate: "G1", model: model)
}

// MARK: 저장소(A1~A4)

@MainActor @Suite("보낸 사진 저장소(A1~A4)")
struct AttachmentPhotoStoreTests {
    @Test("A1: 같은 키는 한 번만 읽는다(진행 중인 두 요청도 한 번), 결과를 줄인 그림으로 둔다")
    func a1_readsOnce() async {
        let gate = MockGate()
        let source = FakePhotoSource(gate: gate)
        let store = AttachmentPhotoStore()
        store.connect(source)
        let first = Task { await store.load(key("att_1")) }
        let second = Task { await store.load(key("att_1")) }
        #expect(await waitUntil { source.calls.count == 1 })
        #expect(store.state(for: key("att_1")) == .loading)
        gate.open()
        await first.value
        await second.value
        await store.load(key("att_1"))
        #expect(source.calls == ["topic_a/att_1"])
        let image = store.image(for: key("att_1"))
        #expect(image?.width == 4 && image?.height == 3)
        // 다른 주제의 같은 첨부 id는 다른 키다.
        await store.load(key("att_1", topic: "topic_b"))
        #expect(source.calls == ["topic_a/att_1", "topic_b/att_1"])
    }

    @Test("A2: reset() 뒤 그 전에 시작한 읽기가 늦게 끝나도 결과를 버리고 사진이 다시 나타나지 않는다")
    func a2_resetDiscardsLateResult() async {
        let gate = MockGate()
        let source = FakePhotoSource(gate: gate)
        let store = AttachmentPhotoStore()
        store.connect(source)
        let started = store.generation
        let late = Task { await store.load(key("att_1")) }
        #expect(await waitUntil { source.calls.count == 1 })
        store.reset()
        #expect(store.generation == started + 1)
        gate.open()
        await late.value
        try? await Task.sleep(for: .milliseconds(50))
        #expect(store.image(for: key("att_1")) == nil)
        #expect(store.state(for: key("att_1")) == .loading)
        #expect(store.count == 0)
        // 연결이 없으면 다시 읽지도 않는다.
        await store.load(key("att_1"))
        #expect(source.calls.count == 1)

        // 새 연결로 바뀐 뒤 늦게 끝난 앞 연결의 읽기도 버린다.
        let gate2 = MockGate()
        let old = FakePhotoSource(gate: gate2)
        store.connect(old)
        let stale = Task { await store.load(key("att_2")) }
        #expect(await waitUntil { old.calls.count == 1 })
        let fresh = FakePhotoSource(.failure)
        store.connect(fresh)
        gate2.open()
        await stale.value
        #expect(store.image(for: key("att_2")) == nil && store.count == 0)
    }

    @Test("A3: 16 MiB를 넘거나 풀 수 없는 바이트, 서버의 없음(404)·사진 아님(400)은 실패로 기억하고 다시 묻지 않는다")
    func a3_failuresAreRemembered() async {
        let source = FakePhotoSource()
        source.set("big", .bytes(Data(count: ContractConstants.attachmentMaxBytes + 1)))
        source.set("junk", .bytes(Data("이건 그림이 아니다".utf8)))
        source.set("gone", .error(HejoError.notFound(.attachment, ServerMessage(code: "attachment_not_found"))))
        source.set("file", .error(HejoError.invalidRequest(ServerMessage(code: "invalid_request"))))
        let store = AttachmentPhotoStore()
        store.connect(source)
        for id in ["big", "junk", "gone", "file"] {
            await store.load(key(id))
            #expect(store.state(for: key(id)) == .failed, "\(id)")
            store.retry(key(id))
            await store.load(key(id))
        }
        #expect(source.calls == ["topic_a/big", "topic_a/junk", "topic_a/gone", "topic_a/file"])
        // 실패한 사진은 크게 볼 수 없다.
        store.enlarge(key("junk"))
        #expect(store.enlarged == nil)
        // 상한 바로 아래 크기의 바이트라도 풀 수 없으면 실패다(크기만으로 통과시키지 않는다).
        #expect(AttachmentPhotoStore.decode(Data(count: 16)) == nil)
    }

    @Test("라이트 왕복 때 사진과 읽던 행은 유지하고 주제 삭제 시 함께 비운다")
    func photoAndPositionAcrossModes() async throws {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        let model = harness.model
        defer { model.shutdown(); harness.cleanup() }
        model.installPresentation(settings: PetSettings(defaults: harness.settings))
        model.presentation.onSwitch = { _ in true }
        let topic = try #require(model.selectedTopicID)
        let connection = try #require(model.pluginClient?.connectionID)
        let photo = key("photo", topic: topic)
        model.attachmentPhotos.connect(FakePhotoSource())
        await model.attachmentPhotos.load(photo)
        let row = ChatReadingPosition.Row(id: "msg", seq: 1, fraction: 0.25)
        model.readingPositions[topic] = row
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.selectedTopicID == ControlRoomScene.topicID })
        try #require(model.switchTerminalMode())
        #expect(model.selectedTopicID == topic)
        #expect(model.readingPositions[topic] == row && model.attachmentPhotos.image(for: photo) != nil)
        model.topicWasDeleted(TopicDeletionNotice(connectionID: connection, topicID: topic, jobID: nil))
        #expect(model.readingPositions[topic] == nil && model.attachmentPhotos.image(for: photo) == nil)
    }

    @Test("주제 삭제는 해당 주제의 확대 사진과 실패·재시도 기록만 지운다")
    func removeTopicClearsPhotos() async {
        let source = FakePhotoSource()
        source.set("flaky", .failure)
        let store = AttachmentPhotoStore()
        store.connect(source)
        let photo = key("photo")
        let other = key("photo", topic: "topic_b")
        let failed = key("flaky")
        let initial = store.loadID(for: failed)
        for k in [photo, other, failed] { await store.load(k) }
        store.retry(failed)
        store.enlarge(photo)
        #expect(store.enlarged == photo && store.loadID(for: failed).attempt == 1)

        store.remove(topicID: photo.topicID)
        await store.load(photo)
        #expect(store.enlarged == nil && store.image(for: photo) == nil)
        store.retry(failed)
        #expect(store.loadID(for: failed) == initial)
        #expect(store.image(for: other) != nil && store.count == 1 && store.totalCost == 48)
        store.connect(source)
        await store.load(photo)
        #expect(store.image(for: photo) != nil)
    }

    @Test("삭제된 주제의 늦은 응답은 버리고 다른 주제의 읽기는 끝까지 받는다")
    func removeTopicDiscardsLateResult() async throws {
        let gate = MockGate()
        defer { gate.open() }
        let source = FakePhotoSource(gate: gate)
        let store = AttachmentPhotoStore()
        store.connect(source)
        let photo = key("photo")
        let other = key("photo", topic: "topic_b")
        let late = Task { await store.load(photo) }
        let kept = Task { await store.load(other) }
        try #require(await waitUntil { source.calls.count == 2 })
        store.remove(topicID: photo.topicID)
        gate.open()
        await late.value
        await kept.value
        #expect(store.state(for: photo) == .loading)
        #expect(store.image(for: other) != nil && store.count == 1)
    }

    @Test("A3+: 큰 사진은 긴 변 1280화소로 줄여 둔다")
    func a3_downscalesLargePhotos() {
        let image = AttachmentPhotoStore.decode(samplePNG(3000, 1000))
        #expect(image?.width == AttachmentPhotoStore.maxPixelSide && image?.height == 427)
        let small = AttachmentPhotoStore.decode(samplePNG(40, 30))
        #expect(small?.width == 40 && small?.height == 30)
    }

    @Test("A4: 개수 상한을 넘으면 가장 오래 안 쓴 것부터 버리고, 버린 사진은 loadID가 바뀌어 다시 읽는다")
    func a4_evictsLeastRecentlyUsed() async {
        let source = FakePhotoSource()
        let store = AttachmentPhotoStore(capacity: 3)
        store.connect(source)
        for id in ["a", "b", "c"] { await store.load(key(id)) }
        // a를 다시 보면(load) 최근에 쓴 것이 된다. 그다음 가장 오래 안 쓴 것은 b다.
        await store.load(key("a"))
        let bID = store.loadID(for: key("b"))
        await store.load(key("d"))
        #expect(store.count == 3)
        #expect(store.image(for: key("b")) == nil && store.state(for: key("b")) == .loading)
        #expect(["a", "c", "d"].allSatisfy { store.image(for: key($0)) != nil })
        // 화면의 .task(id:)가 다시 돌도록 버린 사진의 loadID가 바뀐다.
        #expect(store.loadID(for: key("b")) != bID)
        await store.load(key("b"))
        #expect(source.calls.filter { $0 == "topic_a/b" }.count == 2)
        #expect(AttachmentPhotoStore.defaultCapacity == 64)
    }

    @Test("A4+: 크게 보던 사진은 최근에 쓴 것이고, 버려지면 확대도 닫는다")
    func a4_enlargedIsRecentAndClosesOnEviction() async {
        let store = AttachmentPhotoStore(capacity: 2)
        store.connect(FakePhotoSource())
        for id in ["a", "b"] { await store.load(key(id)) }
        store.enlarge(key("a"))
        await store.load(key("c"))
        #expect(store.enlarged == key("a") && store.image(for: key("a")) != nil && store.image(for: key("b")) == nil)
        await store.load(key("d"))
        await store.load(key("e"))
        #expect(store.image(for: key("a")) == nil && store.enlarged == nil)
    }

    @Test("A4++: 그림 바이트 합 상한을 넘으면 오래 안 쓴 것부터 버리되, 방금 넣은 한 장은 남긴다")
    func a4_byteBudget() async {
        let source = FakePhotoSource(.bytes(samplePNG(100, 100)))   // 100×100×4 = 40,000바이트
        let store = AttachmentPhotoStore(capacity: 64, byteBudget: 100_000)
        store.connect(source)
        for id in ["a", "b", "c"] { await store.load(key(id)) }
        #expect(store.count == 2 && store.totalCost == 80_000)
        #expect(store.image(for: key("a")) == nil && store.image(for: key("c")) != nil)
        let tiny = AttachmentPhotoStore(capacity: 64, byteBudget: 1)
        tiny.connect(source)
        await tiny.load(key("x"))
        #expect(tiny.count == 1 && tiny.image(for: key("x")) != nil)
        #expect(AttachmentPhotoStore.defaultByteBudget == 64 * 1024 * 1024)
        #expect(AttachmentPhotoStore.maxSourcePixels == 8192)
    }

    @Test("A10: 시간 초과 같은 잠시 실패는 실패로 보이되, 다시 보이거나 누르면 다시 읽는다")
    func a10_transientFailureRetries() async {
        let source = FakePhotoSource()
        source.set("flaky", .error(HejoError.connectionFailed(.timeout)))
        let store = AttachmentPhotoStore()
        store.connect(source)
        await store.load(key("flaky"))
        #expect(store.state(for: key("flaky")) == .failed)
        // 누르기: 확대가 아니라 다시 읽기를 청해 loadID가 바뀐다.
        let before = store.loadID(for: key("flaky"))
        MessagePhotoTile.tap(store, key("flaky"))
        #expect(store.enlarged == nil && store.loadID(for: key("flaky")) != before)
        source.set("flaky", .bytes(samplePNG()))
        await store.load(key("flaky"))
        #expect(store.image(for: key("flaky")) != nil)
        #expect(source.calls == ["topic_a/flaky", "topic_a/flaky"])
        // 다시 묻지 않는 실패는 눌러도 loadID가 그대로다.
        source.set("gone", .error(HejoError.notFound(.attachment, ServerMessage(code: "attachment_not_found"))))
        await store.load(key("gone"))
        let goneID = store.loadID(for: key("gone"))
        MessagePhotoTile.tap(store, key("gone"))
        #expect(store.loadID(for: key("gone")) == goneID)
        #expect(AttachmentPhotoStore.isPermanent(HejoError.decoding("x")))
        #expect(!AttachmentPhotoStore.isPermanent(FakeFailure()))
    }
}

// MARK: 말풍선(A5~A9)

@MainActor @Suite("말풍선의 보낸 사진(A5~A9)", .serialized, .oneWindow)
struct ChatSentPhotoViewTests {
    @Test("검색 결과 JPEG는 늦게 도착해도 같은 답 아래에서 한 번만 읽고 좁은 폭에 맞춰 확대·닫는다")
    func searchPhoto() async throws {
        let data = sampleImage(960, 480, type: .jpeg)
        let path = "/topics/topic_a/attachments/att_search"
        let message = searchReply(size: data.count)
        let h = await TerminalHarness.make {
            runningScene($0)
            $0.plugin("GET", path, photoReply("att_search", "검색 결과.jpg", data, mime: "image/jpeg"))
        }
        defer { h.cleanup() }
        let gate = h.server.gate("GET", path)
        defer { gate.open() }
        let delivery = Fixture.delivery("dlv_run", message: "msg_u1", state: "done", reply: "msg_run")
        h.server.emit("message.completed", id: "e-1", data: EventJSON.completed(message: message, delivery: delivery))
        let model = h.model
        try #require(await waitUntil { model.messages.items.last?.attachments?.first?.id == "att_search" })
        let completed = try #require(model.messages.items.last)
        let scene = AXScene(row(completed, model), width: 180)
        defer { scene.close() }
        let store = model.attachmentPhotos
        let k = key("att_search")
        try #require(await waitUntil { !h.server.sent("GET", path).isEmpty })
        #expect(store.state(for: k) == .loading)
        #expect(scene.photos().map(\.label) == ["검색 결과 화면"])
        gate.open()
        try #require(await waitUntil { store.image(for: k)?.width == 960 })
        let tile = MessageAttachmentsView(attachments: try #require(completed.attachments), topicID: "topic_a",
                                          photos: store, isSearchResult: true)
        let size = ViewProbe.reportedSize(of: tile, proposedWidth: 180)
        #expect(size == CGSize(width: 180, height: 90))
        MessagePhotoTile.tap(store, k)
        let shown = MessagePhotoTile.presentation(store, k)
        #expect(shown.wrappedValue)
        #expect(await waitUntil { scene.popoverShown() })
        shown.wrappedValue = false
        #expect(store.enlarged == nil)
        #expect(await waitUntil { !scene.popoverShown() })
        #expect(h.server.sent("GET", path).count == 1)
    }

    @Test("목록에서 열었을 때 만료된 답 사진은 글을 유지하고 사진만 실패로 표시한다. 부탁한 결과 사진은 이름표가 다르다",
          arguments: [("검색 결과.jpg", "검색 결과 화면"), ("결과 화면.jpg", "결과 화면")])
    func expiredSearchPhoto(name: String, label: String) async throws {
        let path = "/topics/topic_a/attachments/att_search"
        let message = searchReply(name: name, size: 10)
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([message])))
            $0.plugin("GET", path, .error(404, code: "attachment_not_found"))
        }
        defer { h.cleanup() }
        let listed = try #require(h.model.messages.items.first)
        let scene = AXScene(row(listed, h.model))
        defer { scene.close() }
        #expect(await waitUntil { scene.photos().map(\.label) == ["\(label), 사진을 불러오지 못했어요"] })
        #expect(h.model.messages.items.first?.text == "가격 비교")
        MessagePhotoTile.tap(h.model.attachmentPhotos, key("att_search"))
        #expect(h.model.attachmentPhotos.enlarged == nil)
        #expect(h.server.sent("GET", path).count == 1)
    }

    private let photoID = "att_photo"
    private let fileID = "att_doc"

    /// 처음 보일 때 읽기가 끝나 축소본 타일이 손쉬운 사용 트리에 나올 때까지 기다린다.
    private func waitForPhoto(_ scene: AXScene, _ store: AttachmentPhotoStore, _ key: Key) async -> Bool {
        let loaded = await waitUntil { store.image(for: key) != nil }
        let shown = await waitUntil { scene.photos().contains { $0.label == "보낸 사진 a.png" } }
        return loaded && shown
    }

    @Test("A5(목록): 다시 읽은 메시지 목록의 사용자 사진이 `chat.attachment.photo`(보낸 사진 a.png)로 보인다")
    func a5_listedMessageShowsPhoto() async throws {
        let message = userMessageJSON("msg_p1", topic: "topic_a", seq: 3, attachments: [attachmentJSON(photoID, "a.png", kind: "image")])
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([message])))
            $0.plugin("GET", "/topics/topic_a/attachments/att_photo", photoReply("att_photo", "a.png"))
        }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.messages.items.contains { $0.id == "msg_p1" } })
        let listed = try #require(m.messages.items.first { $0.id == "msg_p1" })
        #expect(listed.attachments?.map(\.kind) == [.image])
        let scene = AXScene(row(listed, m))
        defer { scene.close() }
        #expect(await waitForPhoto(scene, m.attachmentPhotos, key(photoID)))
        #expect(scene.photos().count == 1)
        #expect(h.server.sent("GET", "/topics/topic_a/attachments/att_photo").count == 1)
    }

    @Test("A5(전송): 보내기 응답으로 들어온 사용자 메시지의 사진도 같은 모양으로 보인다")
    func a5_sentMessageShowsPhoto() async throws {
        let sent = userMessageJSON("msg_s1", topic: "topic_a", seq: 9, attachments: [attachmentJSON(photoID, "a.png", kind: "image")])
        let h = await TerminalHarness.make {
            $0.plugin("POST", "/topics/topic_a/attachments", .created(attachmentJSON("att_photo", "a.png", kind: "image")))
            $0.plugin("POST", "/topics/topic_a/messages", .created(Fixture.sendResult(
                message: sent, deliveries: [Fixture.delivery("dlv_9", message: "msg_s1", state: "running")])))
            $0.plugin("GET", "/topics/topic_a/attachments/att_photo", photoReply("att_photo", "a.png"))
        }
        defer { h.cleanup() }
        let m = h.model
        m.setDraftText("사진 봐 줘")
        await m.perform(.attach([PendingFile(name: "a.png", mime: "image/png", data: samplePNG())]))
        #expect(await m.perform(.sendDraft(.queue)) == nil)
        #expect(h.server.sent("POST", "/topics/topic_a/messages").first?.json["attachments"] == .array([.string("att_photo")]))
        #expect(await waitUntil { m.messages.items.contains { $0.id == "msg_s1" } })
        let message = try #require(m.messages.items.first { $0.id == "msg_s1" })
        let scene = AXScene(row(message, m))
        defer { scene.close() }
        #expect(await waitForPhoto(scene, m.attachmentPhotos, key(photoID)))
        #expect(scene.photos().count == 1)
    }

    @Test("A6: 사진과 파일이 섞이면 사진은 축소본, 파일은 '첨부 파일 b.pdf' 칩 그대로이고 파일은 읽지 않는다")
    func a6_mixedKeepsFileChip() async throws {
        let message = userMessageJSON("msg_p2", topic: "topic_a", seq: 3, attachments: [
            attachmentJSON(photoID, "a.png", kind: "image"), attachmentJSON(fileID, "b.pdf", kind: "file"),
        ])
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([message])))
            $0.plugin("GET", "/topics/topic_a/attachments/att_photo", photoReply("att_photo", "a.png"))
        }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.messages.items.contains { $0.id == "msg_p2" } })
        let listed = try #require(m.messages.items.first { $0.id == "msg_p2" })
        let scene = AXScene(row(listed, m))
        defer { scene.close() }
        #expect(await waitForPhoto(scene, m.attachmentPhotos, key(photoID)))
        #expect(scene.labels().contains("첨부 파일 b.pdf"))
        #expect(scene.photos().count == 1)
        #expect(h.server.sent("GET", "/topics/topic_a/attachments/att_doc").isEmpty)
    }

    @Test("A7: 관제실(kind head) 주제의 사용자 사진도 같은 모양으로 보인다")
    func a7_controlRoomShowsPhoto() async throws {
        let topic = ControlRoomScene.topicID
        let message = userMessageJSON("msg_h1", topic: topic, seq: 1, attachments: [attachmentJSON(photoID, "a.png", kind: "image")])
        let h = await TerminalHarness.make {
            ControlRoomScene.install($0)
            $0.plugin("GET", "/topics/\(topic)/messages", .ok(Fixture.page([message])))
            $0.plugin("GET", "/topics/\(topic)/attachments/att_photo", photoReply("att_photo", "a.png"))
        }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.headProject != nil })
        #expect(await m.enterHead())
        #expect(m.isHeadSelected && m.selectedProject?.kind == .head)
        #expect(await waitUntil { m.selectedTopicID == topic && m.messages.items.contains { $0.id == "msg_h1" } })
        let listed = try #require(m.messages.items.first { $0.id == "msg_h1" })
        let scene = AXScene(row(listed, m))
        defer { scene.close() }
        #expect(await waitForPhoto(scene, m.attachmentPhotos, key(photoID, topic: topic)))
        #expect(h.server.sent("GET", "/topics/\(topic)/attachments/att_photo").count == 1)
    }

    @Test("A8: 타일을 누르는 동작이 store.enlarged를 그 키로 바꾸고, 팝오버 표시가 그 상태에 묶인다")
    func a8_tapEnlargesAndPopoverFollowsStore() async throws {
        let store = AttachmentPhotoStore()
        store.connect(FakePhotoSource())
        let k = key(photoID)
        let attachment = HejoCore.Attachment(id: photoID, name: "a.png", mime: "image/png", size: 10, kind: .image)
        let scene = AXScene(MessageAttachmentsView(attachments: [attachment], topicID: "topic_a", photos: store))
        defer { scene.close() }
        #expect(await waitForPhoto(scene, store, k))
        // 타일 버튼의 동작(`Button { Self.tap(photos, key) }`, 아래 소스 검사)을 그대로 부른다. AXPress를 자기 프로세스에 보내면
        // 시험 실행기의 주 실행 루프가 멈춰 프로세스가 끝나므로(ChatWidthHandleAXTests.swift 머리말과 같은 제약) 실제 누르기는 수동 점검 M4에 맡긴다.
        let popoverShown = scene.popoverShown
        #expect(!popoverShown())
        MessagePhotoTile.tap(store, k)
        #expect(store.enlarged == k)
        #expect(await waitUntil { popoverShown() }, "확대 상태가 되면 팝오버가 열린다")

        let shown = MessagePhotoTile.presentation(store, k)
        let other = MessagePhotoTile.presentation(store, key("att_other"))
        #expect(shown.wrappedValue && !other.wrappedValue)
        other.wrappedValue = false   // 다른 사진의 닫힘은 이 확대를 지우지 않는다
        #expect(store.enlarged == k)
        shown.wrappedValue = false   // 팝오버가 닫히면 확대 상태가 지워진다
        #expect(store.enlarged == nil && !shown.wrappedValue)
        #expect(await waitUntil { !popoverShown() }, "확대 상태가 지워지면 팝오버가 닫힌다")
        MessagePhotoTile.tap(store, k)
        #expect(store.enlarged == k && shown.wrappedValue)
        #expect(await waitUntil { popoverShown() })
        store.dismiss()
        #expect(!shown.wrappedValue)
        #expect(await waitUntil { !popoverShown() })
        // 뷰는 이 묶음으로 팝오버를 연다(다른 자리의 확대 상태를 쓰지 않는다).
        let source = try SourceFiles.terminalView("MessageAttachmentsView.swift")
        #expect(source.contains(".popover(isPresented: Self.presentation(photos, key))"))
        #expect(source.contains("Button { Self.tap(photos, key) }"))
    }

    @Test("A9: 읽기에 실패하면 타일에 '사진을 불러오지 못했어요'가 보인다")
    func a9_failureShowsMessage() async throws {
        let message = userMessageJSON("msg_p3", topic: "topic_a", seq: 3, attachments: [attachmentJSON(photoID, "a.png", kind: "image")])
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([message])))
            $0.plugin("GET", "/topics/topic_a/attachments/att_photo", .error(
                404, code: "attachment_not_found", message: "첨부를 찾을 수 없습니다.", details: #"{"attachment_id":"att_photo"}"#))
        }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.messages.items.contains { $0.id == "msg_p3" } })
        let listed = try #require(m.messages.items.first { $0.id == "msg_p3" })
        let scene = AXScene(row(listed, m))
        defer { scene.close() }
        #expect(await waitUntil { m.attachmentPhotos.state(for: key(photoID)) == .failed })
        #expect(await waitUntil {
            scene.photos().contains { $0.label == "보낸 사진 a.png, 사진을 불러오지 못했어요" }
        })
        // 실패는 기억하므로 다시 그려도 다시 묻지 않는다.
        await m.attachmentPhotos.load(key(photoID))
        #expect(h.server.sent("GET", "/topics/topic_a/attachments/att_photo").count == 1)
    }

    @Test("화면 밖의 사진은 읽지 않고, 늦게 오거나 버려져도 타일 높이가 그대로다")
    func offscreenPhotoKeepsItsHeight() async throws {
        let gate = MockGate()
        let store = AttachmentPhotoStore(capacity: 1)
        let source = FakePhotoSource(.bytes(samplePNG(300, 600)), gate: gate)
        store.connect(source)
        let probe = TileProbe()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TileHost(
            probe: probe, photos: store, attachment: HejoCore.Attachment(id: photoID, name: "a.png", mime: "image/png", size: 1, kind: .image)))
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        #expect(await waitUntil { probe.height > 0 })
        let placeholder = probe.height
        #expect(source.calls.isEmpty, "보이지 않으면 읽지 않는다")
        probe.visible = true
        #expect(await waitUntil { source.calls.count == 1 })
        probe.visible = false
        try await Task.sleep(for: .milliseconds(50))
        gate.open()
        #expect(await waitUntil { store.image(for: key(photoID)) != nil })
        try await Task.sleep(for: .milliseconds(150))
        #expect(probe.height == placeholder, "화면 밖에서 온 사진")

        probe.visible = true
        #expect(await waitUntil { probe.height == MessagePhotoTile.tileMaxSize.height })
        probe.visible = false
        try await Task.sleep(for: .milliseconds(50))
        await store.load(key("att_other"))
        #expect(store.image(for: key(photoID)) == nil, "개수 상한으로 버려졌다")
        try await Task.sleep(for: .milliseconds(150))
        #expect(probe.height == MessagePhotoTile.tileMaxSize.height, "화면 밖에서 버려진 사진")
        probe.generation += 1
        try await Task.sleep(for: .milliseconds(150))
        #expect(probe.height == MessagePhotoTile.tileMaxSize.height, "행을 새로 만들었다")
        probe.visible = true
        #expect(await waitUntil { store.image(for: key(photoID)) != nil }, "다시 보이면 다시 읽는다")
    }

    @Test("연결이 끊기면 모델의 사진 저장소도 비운다")
    func disconnectClearsPhotos() async throws {
        let message = userMessageJSON("msg_p4", topic: "topic_a", seq: 3, attachments: [attachmentJSON(photoID, "a.png", kind: "image")])
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/messages", .ok(Fixture.page([message])))
            $0.plugin("GET", "/topics/topic_a/attachments/att_photo", photoReply("att_photo", "a.png"))
        }
        defer { h.cleanup() }
        let m = h.model
        #expect(await waitUntil { m.messages.items.contains { $0.id == "msg_p4" } })
        await m.attachmentPhotos.load(key(photoID))
        #expect(m.attachmentPhotos.image(for: key(photoID)) != nil)
        let generation = m.attachmentPhotos.generation
        m.shutdown()
        #expect(m.attachmentPhotos.count == 0 && m.attachmentPhotos.generation > generation)
    }
}
