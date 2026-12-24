import AppKit
import HejoCore
import Observation
import SwiftUI
import Testing
@testable import HejoApp

/// 미리보기 연속 전송과 조작 요청만 아는 서버. 열린 연결 수와 요청 순서를 기록한다.
private final class PreviewServer: HTTPTransport, @unchecked Sendable {
    private static let mediaType = "application/vnd.hejo.screen-frames"
    private let lock = NSLock()
    private let jpeg: Data
    private var openNow = 0
    private var sizes: [Bool] = []
    private var log: [String] = []
    private var failsRelease = false

    init(jpeg: Data) { self.jpeg = jpeg }

    var open: Int { lock.withLock { openNow } }
    /// 연 연결마다 작은 화면용인지.
    var smalls: [Bool] { lock.withLock { sizes } }
    /// 조작 요청(`take`·`release`·`input`).
    var actions: [String] { lock.withLock { log } }
    var releaseFails: Bool {
        get { lock.withLock { failsRelease } }
        set { lock.withLock { failsRelease = newValue } }
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let action = body.contains(#""take""#) ? "take" : body.contains(#""release""#) ? "release" : "input"
        let fails = lock.withLock {
            log.append(action)
            return failsRelease && action == "release"
        }
        if fails { throw URLError(.timedOut) }
        let reply = switch action {
        case "take": #"{"owner":"user"}"#
        case "release": #"{"owner":"ai"}"#
        default: #"{"applied":true,"clicked":true}"#
        }
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json", "Cache-Control": "no-store"],
                            body: Data(reply.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        let (chunks, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.openNow -= 1 }
        }
        let number = lock.withLock {
            openNow += 1
            sizes.append(request.value(forHTTPHeaderField: "X-Hejo-Screen-Size") == "small")
            return sizes.count
        }
        var data = Data()
        func append(_ part: Data) {
            withUnsafeBytes(of: UInt32(part.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(part)
        }
        append(Data(#"{"kind":"verified","profile":"atlas","frame_id":"frm_a.\#(number)","width":1280,"height":720,"image":"jpeg","origin":"https://shop.example.com"}"#.utf8))
        append(jpeg)
        continuation.yield(data)
        return HTTPStream(status: 200, headers: ["Content-Type": Self.mediaType, "Cache-Control": "no-store"],
                          chunks: chunks)
    }
}

@MainActor @Observable
private final class PreviewScene {
    var showsRow = true
    /// 행은 살아 있어도 스크롤해 화면 밖에 있을 수 있다.
    var rowVisible = true
    var showsHost = true
    @ObservationIgnored let dismissals = BrowserPreviewDismissals()
    @ObservationIgnored let history = BrowserPreviewHistory()
}

private struct PreviewSceneView: View {
    let scene: PreviewScene
    let client: PluginClient
    let preview: BrowserPreview
    let headProfile: String?
    let onAttach: (@MainActor (PendingFile) async -> String?)?
    let onHandOff: (@MainActor (String) async -> String?)?

    var body: some View {
        VStack {
            if scene.showsRow {
                BrowserPreviewView(client: client, topicID: "top_1", deliveryID: "dlv_1", preview: preview,
                                   history: scene.history, dismissals: scene.dismissals)
                    .environment(\.isRowVisible, scene.rowVisible)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if scene.showsHost {
                BrowserPreviewWindowHost(client: client, topicID: "top_1", deliveryID: "dlv_1", preview: preview,
                                         headProfile: headProfile, onAttach: onAttach, onHandOff: onHandOff)
            }
        }
        .environment(\.palette, TerminalPalette.make(isDark: true))
    }
}

/// 답 아래의 행과 목록 밖의 확대 창을 실제 창에 함께 띄운다.
@MainActor
private final class PreviewWindowRig {
    let server: PreviewServer
    let preview = BrowserPreview()
    let scene = PreviewScene()
    private let chat: NSWindow

    init(headProfile: String? = nil, onAttach: (@MainActor (PendingFile) async -> String?)? = nil,
         onHandOff: (@MainActor (String, PreviewServer) async -> String?)? = nil) throws {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        server = PreviewServer(jpeg: try #require(bitmap.representation(using: .jpeg, properties: [:])))
        let client = PluginClient(baseURL: URL(string: "https://example.com")!, credential: .sessionCookie("sample"),
                                  transport: server)
        var handOff: (@MainActor (String) async -> String?)?
        if let onHandOff {
            let server = server
            handOff = { text in await onHandOff(text, server) }
        }
        chat = RowInteraction.show(
            PreviewSceneView(scene: scene, client: client, preview: preview, headProfile: headProfile,
                             onAttach: onAttach, onHandOff: handOff),
            size: CGSize(width: 480, height: 400))
    }

    var window: NSWindow? {
        NSApp.windows.first { $0.title == "브라우저 직접 조작" && $0.isVisible && $0.contentView != nil }
    }

    func close() async {
        preview.enlarged = false
        RowInteraction.close(chat)
        _ = await waitUntil(timeout: .seconds(5)) { self.window == nil && self.server.open == 0 }
    }

    func nodes(_ identifier: String, in target: NSWindow? = nil) -> [AXNode] {
        (target ?? window).map { RowInteraction.find($0, identifier: identifier) } ?? []
    }

    /// 누를 수 있을 때까지 기다려 실제 마우스 이벤트로 누른다.
    func press(_ identifier: String, inRow: Bool = false) async throws {
        let target = try #require(inRow ? chat : window)
        try #require(await waitUntil(timeout: .seconds(10)) { !self.nodes(identifier, in: target).isEmpty }, "\(identifier)")
        try await Task.sleep(for: .milliseconds(80))
        let node = try #require(nodes(identifier, in: target).first)
        if !target.isKeyWindow { target.makeKeyAndOrderFront(nil) }
        await SkillClick.click(target, node)
    }

    func enlarge() async throws {
        try #require(await waitUntil { self.server.smalls == [true] && self.preview.hasImage })
        try await press("chat.browserPreview.enlarge", inRow: true)
        try #require(await waitUntil { self.window != nil && self.server.smalls == [true, false] && self.preview.verified })
        try #require(await waitUntil { self.server.open == 1 })
    }

    func take() async throws {
        try await press("chat.browserPreview.take")
        try #require(await waitUntil { self.preview.control != nil && self.preview.directTouch && self.server.open == 1 })
    }

    var note: SkillInputNSTextView? {
        func search(_ view: NSView) -> SkillInputNSTextView? {
            (view as? SkillInputNSTextView) ?? view.subviews.lazy.compactMap(search).first
        }
        return window?.contentView.flatMap(search)
    }

    private func event(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let target = try #require(window)
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: target.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// 확대 창에 키를 하나 보낸다. 시험 앱은 활성화하지 않으므로 창에 직접 넣는다.
    func key(_ characters: String, code: UInt16) throws {
        let target = try #require(window)
        target.sendEvent(try event(characters, code: code))
    }

    /// ⌘A. 창 안의 뷰가 가로채지 않으면 편집 메뉴가 첫 응답자부터 명령을 넘긴다.
    func selectAll() throws {
        let target = try #require(window)
        let shortcut = try event("a", code: KeyCode.a, .command)
        #expect(!target.performKeyEquivalent(with: shortcut))
        #expect(target.firstResponder?.tryToPerform(#selector(NSText.selectAll(_:)), with: nil) == true)
    }
}

/// 확대 창이 목록 행과 따로 살고 연결 하나를 넘겨받는지 실제 창에서 본다.
@Suite(.serialized, .oneWindow) @MainActor
struct BrowserPreviewWindowTests {
    @Test("창을 열고 닫으면 연결 하나를 창과 행이 넘겨받는다")
    func windowAndRowShareOneConnection() async throws {
        let rig = try PreviewWindowRig()
        try await rig.enlarge()
        #expect(rig.nodes("chat.browserPreview.site").first?.text == "shop.example.com")
        #expect(rig.nodes("chat.browserPreview.mark").isEmpty, "붙일 곳이 없으면 표시 버튼도 없다")
        rig.window?.close()
        try #require(await waitUntil { rig.server.smalls.count == 3 && rig.server.open == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.server.smalls == [true, false, true] && rig.server.open == 1)
        #expect(!rig.preview.enlarged && rig.preview.hasImage && rig.window == nil)
        #expect(rig.server.actions.isEmpty)
        await rig.close()
    }

    @Test("조작 중에 행이 사라져도 창·권한·그림이 남고, 창을 닫으면 연결과 권한을 정리한다")
    func windowOutlivesRow() async throws {
        let rig = try PreviewWindowRig()
        try await rig.enlarge()
        try await rig.take()
        rig.scene.showsRow = false
        try #require(await waitUntil { !rig.preview.inRow })
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.window != nil && rig.preview.control != nil && rig.preview.hasImage && rig.preview.directTouch)
        #expect(rig.server.open == 1 && rig.server.smalls == [true, false, false])
        rig.window?.close()
        try #require(await waitUntil { rig.server.open == 0 && rig.server.actions == ["take", "release"] })
        #expect(!rig.preview.enlarged && rig.preview.control == nil && !rig.preview.hasImage)
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.server.smalls.count == 3 && rig.server.actions == ["take", "release"])
        await rig.close()
    }

    @Test("행이 화면을 벗어나도 창의 연결은 남고, 창까지 닫으면 연결을 쉬다가 행이 다시 보일 때 잇는다")
    func offscreenRowRestsUntilVisible() async throws {
        let rig = try PreviewWindowRig()
        try await rig.enlarge()
        rig.scene.rowVisible = false
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.window != nil && rig.server.open == 1 && rig.server.smalls == [true, false])
        rig.window?.close()
        try #require(await waitUntil { rig.window == nil && rig.server.open == 0 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.server.open == 0 && rig.server.smalls == [true, false])
        #expect(rig.preview.inRow && rig.preview.hasImage, "행이 살아 있으면 마지막 그림을 남긴다")
        rig.scene.rowVisible = true
        try #require(await waitUntil { rig.server.smalls == [true, false, true] && rig.server.open == 1 })
        // 연결을 쉬는 동안에는 화면 없음이 이어진다고 보지 않는다.
        try await Task.sleep(for: .milliseconds(200))
        await rig.preview.refreshFrame { nil }
        #expect(rig.preview.screenGone)
        rig.scene.rowVisible = false
        try #require(await waitUntil { !rig.preview.screenGone && rig.server.open == 0 })
        await rig.close()
    }

    @Test("창을 가진 화면이 사라지면 창을 닫고 권한을 돌려준다")
    func removingHostReturnsControl() async throws {
        let rig = try PreviewWindowRig()
        try await rig.enlarge()
        try await rig.take()
        rig.scene.showsHost = false
        try #require(await waitUntil { rig.window == nil && rig.server.actions == ["take", "release"] })
        #expect(!rig.preview.enlarged && rig.preview.control == nil)
        // 남은 행이 연결을 이어받는다.
        try #require(await waitUntil { rig.server.smalls == [true, false, false, true] && rig.server.open == 1 })
        await rig.close()
    }

    @Test("표시한 화면은 붙이지 못하면 창과 그림이 남고, 붙이면 창이 닫힌다")
    func markupStaysUntilAttached() async throws {
        var files: [PendingFile] = []
        let rig = try PreviewWindowRig(onAttach: { file in
            files.append(file)
            return files.count == 1 ? "첨부가 가득 찼습니다." : nil
        })
        try await rig.enlarge()
        try await rig.press("chat.browserPreview.mark")
        try #require(await waitUntil { rig.preview.drafting && !rig.nodes("chat.browserMarkup.canvas").isEmpty })
        #expect(rig.preview.holding && rig.server.open == 1)
        try await rig.press("chat.browserMarkup.attach")
        try #require(await waitUntil { rig.nodes("chat.browserMarkup.notice").first?.text == "첨부가 가득 찼습니다." })
        #expect(rig.window != nil && rig.preview.drafting && !rig.nodes("chat.browserMarkup.canvas").isEmpty)
        try await rig.press("chat.browserMarkup.attach")
        try #require(await waitUntil { rig.window == nil })
        #expect(files.count == 2 && !rig.preview.enlarged && !rig.preview.drafting)
        let file = try #require(files.last)
        #expect(file.name == "브라우저 화면.png" && file.mime == "image/png")
        #expect(NSBitmapImageRep(data: file.data)?.pixelsWide == 64)
        await rig.close()
    }

    @Test("권한을 가져오면 표시 버튼이 사라지고 한마디 칸이 생긴다. 주인이 헤드가 아니면 남길 말이라고 쓴다",
          arguments: ["atlas", "head"])
    func controlSwapsMarkForNote(_ head: String) async throws {
        let rig = try PreviewWindowRig(headProfile: head, onAttach: { _ in nil }, onHandOff: { _, _ in nil })
        try await rig.enlarge()
        try #require(await waitUntil { !rig.nodes("chat.browserPreview.mark").isEmpty })
        #expect(rig.note == nil)
        try await rig.take()
        try #require(await waitUntil { rig.note != nil })
        #expect(rig.nodes("chat.browserPreview.mark").isEmpty)
        #expect(rig.note?.accessibilityLabel() == (head == "atlas" ? "헤드에게 한마디" : "헤드에게 남길 말"))
        await rig.close()
    }

    @Test("한마디 칸의 키는 원격 화면으로 가지 않고, 조합 중인 글자까지 반환 뒤에 보낸다")
    func noteKeepsKeysAndSendsComposedText() async throws {
        var sent: [String] = []
        let rig = try PreviewWindowRig(onHandOff: { text, server in
            #expect(server.actions == ["take", "release", "release"], "반환이 확인된 뒤에만 보낸다")
            sent.append(text)
            return sent.count == 1 ? "보내지 못했습니다." : nil
        })
        try await rig.enlarge()
        try await rig.take()
        try #require(await waitUntil { rig.note != nil })
        let note = try #require(rig.note)
        rig.window?.makeFirstResponder(note)
        note.insertText("첫 줄", replacementRange: NSRange(location: NSNotFound, length: 0))
        try rig.key("\r", code: KeyCode.returnKey)
        #expect(note.string == "첫 줄\n" && rig.preview.drafting)
        try rig.selectAll()
        #expect(note.selectedRange() == NSRange(location: 0, length: 4))
        note.setSelectedRange(NSRange(location: 4, length: 0))
        note.compose(["ㅎ", "해", "해주", "해줘"])
        #expect(note.hasMarkedText())

        // 반환이 실패하면 보내지 않고 글이 남는다.
        rig.server.releaseFails = true
        try await rig.press("chat.browserPreview.release")
        try #require(await waitUntil { rig.server.actions == ["take", "release"] && !rig.preview.busy })
        try #require(await waitUntil { rig.preview.actionsEnabled && rig.server.open == 1 })
        #expect(sent.isEmpty && rig.note?.string == "첫 줄\n해줘" && rig.preview.control != nil)

        // 반환은 됐고 전송이 실패하면 글이 남고 전송만 다시 한다.
        rig.server.releaseFails = false
        try await rig.press("chat.browserPreview.release")
        try #require(await waitUntil { sent == ["첫 줄\n해줘"] && rig.preview.control == nil })
        #expect(rig.note?.string == "첫 줄\n해줘" && rig.preview.drafting)
        try await rig.press("chat.browserPreview.sendNote")
        try #require(await waitUntil { sent.count == 2 && rig.note == nil })
        #expect(rig.server.actions == ["take", "release", "release"] && !rig.preview.drafting)
        await rig.close()
    }
}

@Suite(.serialized, .oneWindow) @MainActor
struct BrowserControlWindowTests {
    @Test func decodedPreviewRequiresTheAdvertisedPixelSize() throws {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="))
        let origin = "https://example.com"
        #expect(BrowserFrameImage.decode(png, origin: origin, width: 1, height: 1) != nil)
        #expect(BrowserFrameImage.decode(png, origin: origin, width: 2, height: 1) == nil)
        #expect(BrowserFrameImage.decode(Data(), origin: origin, width: 1, height: 1) == nil)
    }

    private struct Page: View {
        let number: Int
        var body: some View { Text(String(number)) }
    }

    // AC16: 메인 창이 보통 높이여도 물려받지 않고 떠 있는 높이로 열리고, 메인 창이 더 높으면(고정한 라이트) 그 뒤에 깔리지 않는다.
    @Test(arguments: [NSWindow.Level.normal.rawValue, PetWindowPolicy.aboveMenuBarLevel.rawValue])
    func opensFloatingAndNeverBelowItsParent(parentLevel: Int) async throws {
        _ = NSApplication.shared
        let title = "조작-" + UUID().uuidString
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: .titled, backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Color.clear.browserControlWindow(isPresented: .constant(true), title: title) {
            Page(number: 1)
        })
        parent.contentView = host
        defer { parent.contentView = nil; parent.close() }
        parent.level = NSWindow.Level(rawValue: parentLevel)
        parent.orderFrontRegardless()
        func opened() -> NSWindow? { NSApp.windows.first { $0.title == title && $0.isVisible } }
        await settle({ host.layoutSubtreeIfNeeded(); return opened() != nil }, rounds: 1000)
        let window = try #require(opened())
        defer { window.close() }
        let expected = max(parentLevel, NSWindow.Level.floating.rawValue)
        await settle({ window.level.rawValue == expected }, rounds: 1000)
        #expect(window.level.rawValue == expected)
    }

    @Test func resizeAndRefreshKeepTheWindowAndEditingHost() throws {
        _ = NSApplication.shared
        let controller = BrowserControlWindow()
        defer { controller.dismiss() }
        controller.update(title: "조작", isPresented: .constant(true), content: Page(number: 1))
        let window = try #require(controller.window)
        let host = try #require(window.contentView as? NSHostingView<Page>)
        #expect(window.canBecomeKey)
        #expect(!window.ignoresMouseEvents)
        #expect(window.styleMask.contains([.resizable, .closable]))
        #expect(!window.isRestorable)
        #expect(window.contentRect(forFrameRect: window.frame).size == NSSize(width: 850, height: 590))

        for size in [NSSize(width: 730, height: 590), NSSize(width: 730, height: 510),
                     NSSize(width: 800, height: 550)] {
            window.setContentSize(size)
            controller.update(title: "갱신", isPresented: .constant(true), content: Page(number: 2))
            #expect(window.contentRect(forFrameRect: window.frame).size == size)
        }
        #expect(controller.window === window)
        #expect(window.contentView === host)
        #expect(window.title == "갱신")
        #expect(host.rootView.number == 2)
    }

    @Test func userCloseUpdatesTheCurrentBindingAndReleasesContent() throws {
        _ = NSApplication.shared
        var presented = true
        let binding = Binding(get: { presented }, set: { presented = $0 })
        let controller = BrowserControlWindow()
        controller.update(title: "조작", isPresented: .constant(true), content: Page(number: 1))
        controller.update(title: "조작", isPresented: binding, content: Page(number: 2))
        let window = try #require(controller.window)
        window.close()
        #expect(!presented)
        #expect(controller.window == nil)
        #expect(window.contentView == nil)
    }

    @Test func removingParentReleasesContentWithoutReopening() throws {
        _ = NSApplication.shared
        let controller = BrowserControlWindow()
        controller.update(title: "조작", isPresented: .constant(true), content: Page(number: 1))
        let window = try #require(controller.window)
        controller.dismiss()
        #expect(controller.window == nil)
        #expect(window.contentView == nil)
    }
}
