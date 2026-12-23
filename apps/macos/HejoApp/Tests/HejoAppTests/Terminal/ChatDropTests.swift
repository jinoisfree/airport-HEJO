// 채팅 칸 파일·글 끌어다 놓기. 실제 창(1280×768)에 터미널 화면을 띄우고, 끌기 정보를 흉내 내 메시지 목록 위와 입력칸 위에 놓는다.
// 놓을 곳은 AppKit이 실제 끌기에서 쓰는 찾기(`NSView._hitTest:dragTypes:`, 끌기 클립보드 종류와 그 상위 종류로 맞춘다)로 정하고,
// 그 뷰의 끌기 받기 메서드(entered → updated → prepare → perform → conclude)를 AppKit과 같은 순서로 부른다.
// 끌기 클립보드는 이름 있는 시험용 클립보드다(일반 클립보드는 쓰지 않는다). 끌기·놓기 동작의 바로 앞뒤로 일반 클립보드의
// `changeCount`가 같음을 확인한다(`expectGeneralPasteboardUnchanged`, 까닭은 `ComposerEditCommandTests` 머리글).
//
// 동작하지 않던 원인(이 변경 전 같은 방법으로 잰 값):
// - 메시지 목록 위에는 끌기를 받는 뷰가 없었다(놓을 곳 `nil`). 끌기를 받는 곳은 입력창 상자(448×136)의 SwiftUI `.onDrop`뿐이었다.
// - 입력칸(`ComposerNSTextView`)은 끌기 종류를 하나도 등록하지 않아(`registeredDraggedTypes` 빈 값) 그 안의 파일 놓기 코드는 한 번도 불리지 않았다.
// - 입력창 상자의 `.onDrop`은 파일마다 따로 `attachURLs`를 불렀고(파일 2개 → 호출 2번), 글 끌기는 받지 않았다.
import AppKit
import HejoCore
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import HejoApp

/// 시험용 끌기 정보(AppKit이 끌기 받는 뷰에 넘기는 것과 같은 공개 항목).
@MainActor
final class FakeDraggingInfo: NSObject, @preconcurrency NSDraggingInfo {
    let window: NSWindow
    let location: NSPoint
    let board: NSPasteboard

    init(window: NSWindow, location: NSPoint, board: NSPasteboard) {
        self.window = window
        self.location = location
        self.board = board
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .link, .generic] }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

/// 놓기 한 번의 결과.
struct DropOutcome {
    var target: NSView?
    var entered: NSDragOperation = []
    var performed = false
}

@MainActor
final class ChatDropRig {
    let harness: TerminalHarness
    let window: NSWindow
    let probe = ChatDropProbe()
    let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.drop." + UUID().uuidString))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-drop-" + UUID().uuidString)

    init(harness: TerminalHarness, root: AnyView? = nil) async {
        self.harness = harness
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSApplication.shared.finishLaunching()
        window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1280, height: 768), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = root ?? AnyView(TerminalRootView(model: harness.model).memoryPhotos())
        window.contentView = NSHostingView(rootView: view.environment(\.chatDropProbe, probe))
        window.orderFront(nil)
        await settle()
    }

    func settle() async {
        window.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func tearDown() {
        window.orderOut(nil)
        window.close()
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
        harness.cleanup()
    }

    // MARK: 파일

    func file(_ name: String, bytes: Int = 4) -> URL {
        let url = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 0x61, count: bytes))
        return url
    }

    /// 내용을 읽지 않고 크기만 큰 파일(희소 파일).
    func largeFile(_ name: String, bytes: Int) throws -> URL {
        let url = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(bytes))
        try handle.close()
        return url
    }

    func directory(_ name: String) -> URL {
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func load(files: [URL]) {
        board.clearContents()
        board.writeObjects(files.map { $0 as NSURL })
    }

    func load(text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }

    // MARK: 자리

    func find<T: NSView>(_ type: T.Type, in view: NSView? = nil, where match: (T) -> Bool = { _ in true }) -> T? {
        let view = view ?? window.contentView!
        if let found = view as? T, match(found) { return found }
        for child in view.subviews { if let found = find(type, in: child, where: match) { return found } }
        return nil
    }

    var composer: ComposerNSTextView? { find(ComposerNSTextView.self) }
    var dropView: ChatDropView? { find(ChatDropView.self) }

    /// 입력칸 가운데(창 좌표).
    var composerPoint: NSPoint? {
        composer.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) }
    }

    /// 메시지 목록 가운데(창 좌표). 입력칸이 아닌 가장 큰 스크롤 뷰가 목록이다.
    var messageListPoint: NSPoint? {
        var best: NSScrollView?
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView, !(scroll.documentView is NSTextView),
               scroll.convert(scroll.bounds, to: nil).minX > window.frame.width / 2,
               scroll.frame.height > (best?.frame.height ?? 0) { best = scroll }
            view.subviews.forEach(walk)
        }
        walk(window.contentView!)
        return best.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) }
    }

    // MARK: 끌기

    /// AppKit이 이 자리·이 끌기 클립보드로 고르는 받는 뷰. 실제 끌기처럼 클립보드 종류와 그 상위 종류(UTType)로 맞춘다.
    func dragTarget(at point: NSPoint) -> NSView? {
        guard let frame = window.contentView?.superview else { return nil }
        let selector = Selector(("_hitTest:dragTypes:"))
        guard frame.responds(to: selector), let implementation = class_getMethodImplementation(type(of: frame), selector) else {
            Issue.record("AppKit 끌기 받는 곳 찾기(_hitTest:dragTypes:)를 쓸 수 없다")
            return nil
        }
        var names = Set((board.types ?? []).map(\.rawValue))
        for type in board.types ?? [] {
            if let uti = UTType(type.rawValue) { names.formUnion(uti.supertypes.map(\.identifier)) }
        }
        typealias HitTest = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<CGPoint>, NSSet) -> NSView?
        var location = point
        return unsafeBitCast(implementation, to: HitTest.self)(frame, selector, &location, NSSet(set: names))
    }

    /// 끌어 와서(entered·updated) 놓기까지 한다.
    func drop(at point: NSPoint) async -> DropOutcome {
        var outcome = DropOutcome(target: dragTarget(at: point))
        guard let target = outcome.target else { return outcome }
        let info = FakeDraggingInfo(window: window, location: point, board: board)
        expectGeneralPasteboardUnchanged {
            outcome.entered = target.draggingEntered(info)
            let updated = target.draggingUpdated(info)
            if updated != [], target.prepareForDragOperation(info) {
                outcome.performed = target.performDragOperation(info)
                if outcome.performed { target.concludeDragOperation(info) }
            }
            target.draggingEnded(info)
        }
        try? await Task.sleep(for: .milliseconds(100))
        return outcome
    }

    /// 끌어 오기만 하고(놓지 않음) 받는 뷰와 결과를 돌려준다. 끝나면 `exit`로 빠져나간다.
    func hover(at point: NSPoint) -> (target: NSView?, operation: NSDragOperation, info: FakeDraggingInfo) {
        let info = FakeDraggingInfo(window: window, location: point, board: board)
        guard let target = dragTarget(at: point) else { return (nil, [], info) }
        let operation = expectGeneralPasteboardUnchanged {
            _ = target.draggingEntered(info)
            return target.draggingUpdated(info)
        }
        return (target, operation, info)
    }
}

/// 첨부 업로드 응답(모의 서버).
private func installUploads(_ server: MockHejoServer) {
    server.plugin("POST", "/topics/topic_a/attachments") { request in
        guard case .string(let name)? = request.json["name"], case .string(let mime)? = request.json["mime"] else {
            return .error(400, code: "invalid_request")
        }
        return .created(#"{"id":"att_\#(name)","name":"\#(name)","mime":"\#(mime)","size":4,"kind":"file"}"#)
    }
}

@Suite(.serialized) @MainActor struct ChatDropTests {
    // 동작하지 않던 원인의 재현: 메시지 목록 자체에는 끌기를 받는 뷰가 없고, 입력칸은 끌기 종류를 등록하지 않는다.
    // 그래서 채팅 칸에 받는 곳을 따로 두지 않으면 목록 위 놓기는 버려지고, 입력칸의 파일 놓기 코드는 불리지 않는다.
    @Test func repro_messageListAndComposerTextViewAreNotDropTargets() async throws {
        let h = await TerminalHarness.make(installUploads)
        let model = h.model
        let topic = try #require(model.selectedTopic)
        let bare = AnyView(VStack(spacing: 0) {
            MessageList(model: model, topic: topic).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 448, height: 600)
        .environment(\.palette, TerminalPalette.make(isDark: true)))
        let rig = await ChatDropRig(harness: h, root: bare)
        defer { rig.tearDown() }
        rig.load(files: [rig.file("a.txt")])
        // 목록은 창 가운데에 놓인다. 그 자리에 목록 스크롤 뷰가 있는지 먼저 확인한다.
        let content = try #require(rig.window.contentView)
        let center = content.convert(NSPoint(x: content.bounds.midX, y: content.bounds.midY), to: nil)
        #expect(rig.find(NSScrollView.self) != nil)
        #expect(rig.dragTarget(at: center) == nil)

        // 실제 화면에서는 입력칸 자체가 받는 곳이 아니다(끌기 종류 미등록). 놓기는 채팅 칸 받는 곳이 받는다.
        let full = await ChatDropRig(harness: TerminalHarness.make(installUploads))
        defer { full.tearDown() }
        let composer = try #require(full.composer)
        #expect(composer.registeredDraggedTypes.isEmpty)
    }

    // 파일 2개를 메시지 목록 위에 놓으면 강조가 켜지고, `attachURLs`가 두 파일로 정확히 한 번 불린다.
    @Test func twoFilesOverMessageListAttachOnce() async throws {
        let rig = await ChatDropRig(harness: TerminalHarness.make(installUploads))
        defer { rig.tearDown() }
        let files = [rig.file("a.txt"), rig.file("b.txt")]
        rig.load(files: files)
        let point = try #require(rig.messageListPoint)

        let hover = rig.hover(at: point)
        #expect(hover.target is ChatDropView)
        #expect(hover.operation == .copy)
        #expect(rig.dropView?.isTargeted == true)
        hover.target?.draggingExited(hover.info)
        #expect(rig.dropView?.isTargeted == false)

        let outcome = await rig.drop(at: point)
        #expect(outcome.target is ChatDropView && outcome.performed)
        #expect(rig.probe.drops.map { $0.map(\.lastPathComponent) } == [["a.txt", "b.txt"]])
        #expect(rig.probe.notices == [nil])
        let model = rig.harness.model
        #expect(await waitUntil { model.draft.attachments.count == 2 && !model.draft.hasUploading })
        #expect(model.draft.attachments.map(\.name) == ["a.txt", "b.txt"])
        #expect(rig.harness.server.sent("POST", "/topics/topic_a/attachments").count == 2)
        #expect(rig.dropView?.isTargeted == false)
    }

    // 입력칸 위에 놓아도 채팅 칸 받는 곳 한 곳이 받는다(입력창 상자의 옛 `.onDrop`이 남아 있어도 두 번 처리되지 않는다).
    @Test func twoFilesOverComposerAttachOnce() async throws {
        let rig = await ChatDropRig(harness: TerminalHarness.make(installUploads))
        defer { rig.tearDown() }
        rig.load(files: [rig.file("a.txt"), rig.file("b.txt")])
        let point = try #require(rig.composerPoint)

        // 받는 곳은 클릭을 가로채지 않는다(입력칸·목록이 그대로 클릭을 받는다).
        let frame = try #require(rig.window.contentView?.superview)
        #expect(frame.hitTest(point) is ComposerNSTextView)
        #expect(!(frame.hitTest(try #require(rig.messageListPoint)) is ChatDropView))

        let outcome = await rig.drop(at: point)
        #expect(outcome.target is ChatDropView)
        #expect(outcome.entered == .copy && outcome.performed)
        #expect(rig.probe.attachCalls == 1)
        #expect(rig.probe.drops.first?.count == 2)
        let model = rig.harness.model
        #expect(await waitUntil { model.draft.attachments.count == 2 && !model.draft.hasUploading })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(model.draft.attachments.count == 2)
        #expect(rig.harness.server.sent("POST", "/topics/topic_a/attachments").count == 2)
        #expect(model.draft.text.isEmpty)
    }

    // 폴더는 받지 않고 한 줄로 알린다(함께 놓은 파일은 `attachURLs` 한 번으로 첨부).
    @Test func folderIsRejectedWithOneLineNotice() async throws {
        let rig = await ChatDropRig(harness: TerminalHarness.make(installUploads))
        defer { rig.tearDown() }
        let model = rig.harness.model
        let point = try #require(rig.messageListPoint)

        rig.load(files: [rig.directory("자료")])
        #expect(await rig.drop(at: point).performed)
        #expect(rig.probe.notices == ["자료: 폴더는 올릴 수 없어요."])
        #expect(rig.probe.attachCalls == 0)
        #expect(model.draft.attachments.isEmpty)

        rig.load(files: [rig.directory("묶음"), rig.file("c.txt")])
        _ = await rig.drop(at: point)
        #expect(await waitUntil { model.draft.attachments.count == 1 && !model.draft.hasUploading })
        #expect(model.draft.attachments.map(\.name) == ["c.txt"])
        #expect(rig.probe.drops.last?.map(\.lastPathComponent) == ["c.txt"])
        #expect(rig.probe.notices.last == "묶음: 폴더는 올릴 수 없어요.")
        #expect(rig.probe.attachCalls == 1)
        #expect(ChatDropFiles.folderNotice(["가", "나", "다"]) == "가 외 2개: 폴더는 올릴 수 없어요.")
    }

    // 한도 초과는 기존 첨부 규칙의 오류 문구로 알리고 올리지 않는다.
    @Test func overLimitUsesExistingError() async throws {
        let rig = await ChatDropRig(harness: TerminalHarness.make(installUploads))
        defer { rig.tearDown() }
        let model = rig.harness.model
        let big = try rig.largeFile("큰파일.bin", bytes: ContractConstants.attachmentMaxBytes + 1)
        rig.load(files: [big])
        _ = await rig.drop(at: try #require(rig.messageListPoint))
        #expect(await waitUntil { model.notice != nil })
        #expect(model.notice == AttachmentRejection.tooLarge(name: "큰파일.bin").text)
        #expect(model.draft.attachments.isEmpty)
        #expect(rig.harness.server.sent("POST", "/topics/topic_a/attachments").isEmpty)
        #expect(rig.probe.attachCalls == 1)
    }

    // 보관된 주제에서는 받지 않는다(강조도 없음).
    @Test func archivedTopicDoesNotAccept() async throws {
        let h = await TerminalHarness.make {
            installUploads($0)
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
                [Fixture.topic("topic_a", title: "보관된 주제", no: 1, archived: true)], counts: Fixture.counts)))
        }
        let rig = await ChatDropRig(harness: h)
        defer { rig.tearDown() }
        #expect(h.model.selectedTopic?.archived == true)
        rig.load(files: [rig.file("a.txt")])
        for point in [try #require(rig.messageListPoint), try #require(rig.composerPoint)] {
            let hover = rig.hover(at: point)
            #expect(hover.target is ChatDropView)
            #expect(hover.operation == [])
            #expect(rig.dropView?.isTargeted == false)
            let outcome = await rig.drop(at: point)
            #expect(!outcome.performed)
        }
        rig.load(text: "글")
        #expect(await rig.drop(at: try #require(rig.messageListPoint)).performed == false)
        #expect(rig.probe.drops.isEmpty)
        #expect(h.model.draft.attachments.isEmpty && h.model.draft.text.isEmpty)
    }

    // 글을 끌어다 놓으면 입력칸에 글로 들어간다(강조 없음, 첨부 호출 없음).
    @Test func textDropGoesIntoComposer() async throws {
        let rig = await ChatDropRig(harness: TerminalHarness.make(installUploads))
        defer { rig.tearDown() }
        let model = rig.harness.model
        rig.load(text: "끌어온 글")

        let hover = rig.hover(at: try #require(rig.messageListPoint))
        #expect(hover.operation == .copy)
        #expect(rig.dropView?.isTargeted == false)
        hover.target?.draggingExited(hover.info)

        let outcome = await rig.drop(at: try #require(rig.messageListPoint))
        #expect(outcome.performed)
        #expect(await waitUntil { model.draft.text == "끌어온 글" })
        #expect(rig.composer?.string == "끌어온 글")

        rig.load(text: " 더")
        #expect(await rig.drop(at: try #require(rig.composerPoint)).performed)
        #expect(await waitUntil { model.draft.text.contains(" 더") })
        #expect(model.draft.text.count == "끌어온 글 더".count)
        #expect(rig.probe.drops.isEmpty)
        #expect(model.draft.attachments.isEmpty)
    }

    // AC-30: 맡김(`passthrough`)이면 끌기 유형을 등록하지 않고, 풀리면 다시 등록한다. 막힘(`isEnabled` 거짓)은 등록을 건드리지 않는다.
    @Test func passthroughUnregistersAndBlockingDoesNot() {
        let view = ChatDropView(frame: .zero)
        let registered = Set(view.registeredDraggedTypes)
        #expect(!registered.isEmpty)
        view.isEnabled = false
        #expect(Set(view.registeredDraggedTypes) == registered)
        view.passthrough = true
        #expect(view.registeredDraggedTypes.isEmpty)
        view.isEnabled = true
        #expect(view.registeredDraggedTypes.isEmpty)
        view.passthrough = false
        #expect(Set(view.registeredDraggedTypes) == registered)
    }

    // AC-30: 맡기면 덮인 입력칸이 글 끌기를 받고, 막힘이면 지금처럼 덮개가 받아 거절한다.
    @Test(arguments: [true, false]) func passthroughHandsTextDragToTheComposerBelow(passthrough: Bool) async throws {
        let covered = AnyView(
            ComposerTextView(
                text: "", isEditable: true, keyContext: ComposerKeyContext(), caretRequest: CaretRequest(),
                onTextChange: { _, _ in }, onCaretChange: { _ in }, onKeyAction: { _ in })
                .frame(width: 448, height: 120)
                .chatDrop(enabled: false, passthrough: passthrough, cornerRadius: 16) { _ in })
        let rig = await ChatDropRig(harness: TerminalHarness.make(), root: covered)
        defer { rig.tearDown() }
        // `NSTextView`는 처음 초점을 받을 때 끌기 유형을 등록한다. 뒤집기가 끝나면 뒷면 입력창이 초점을 받는다.
        // 시험 창은 키 창이 아니어서 초점만으로는 등록되지 않으므로, AppKit이 그때 하는 등록을 직접 부른다.
        let composer = try #require(rig.composer)
        rig.window.makeFirstResponder(composer)
        composer.updateDragTypeRegistration()
        try #require(!composer.registeredDraggedTypes.isEmpty)
        rig.load(text: "끌어온 글")
        let point = try #require(rig.composerPoint)
        if passthrough {
            #expect(rig.dragTarget(at: point) is ComposerNSTextView)
        } else {
            let hover = rig.hover(at: point)
            #expect(hover.target is ChatDropView && hover.operation == [])
        }
    }

    // 왼쪽 GATES의 프로젝트 고정 순서 끌기는 채팅 칸이 받지 않는다.
    @Test func projectPinDragIsNotText() {
        let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.drop." + UUID().uuidString))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString(ProjectPins.dragPayload("proj_a"), forType: .string)
        #expect(ChatDropContent.read(board) == .none)
        #expect(ChatDropContent.read(board).operation(enabled: true) == [])
    }
}
