// 설정 화면의 ESC(REQ-CDM-03, 시험 T-05). 할 일은 순수 함수로, 응답 사슬의 순서는 실제 터미널 패널에 ESC를 보내 본다.
// 실제 키체인·서버·입력기를 쓰지 않는다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite struct SettingsEscapeRuleTests {
    private typealias Context = SettingsEscape.Context

    @Test func unhandledEscapeClosesSettings() {
        #expect(SettingsEscape.decide(Context()) == .closeSettings)
        #expect(SettingsEscape.decide(Context(searching: true)) == .closeSettings, "검색어가 없으면 바로 닫는다")
        #expect(SettingsEscape.decide(Context(query: "알림")) == .closeSettings, "커서가 검색칸에 없으면 검색어를 지우지 않는다")
        #expect(SettingsEscape.decide(Context(searching: true, query: "알림")) == .clearSearch)
    }

    /// 우선순위: 보이지 않음·막힘 > 입력칸 > 뜬 것 > 검색어 > 닫기. 모든 조합에서 앞의 것이 이긴다.
    @Test func everyCombinationKeepsThePriority() {
        for bits in 0..<64 {
            func on(_ bit: Int) -> Bool { bits & (1 << bit) != 0 }
            let context = Context(visible: on(0), blocked: on(1), inputHandled: on(2), presented: on(3),
                                  searching: on(4), query: on(5) ? "알림" : "")
            let expected: SettingsEscape = !on(0) || on(1) ? .passOn : on(2) ? .keep : on(3) ? .dismissPresented
                : on(4) && on(5) ? .clearSearch : .closeSettings
            #expect(SettingsEscape.decide(context) == expected, "\(context)")
        }
    }
}

@MainActor
@Suite(.serialized, .oneWindow) struct SettingsEscapePanelTests {
    @MainActor private final class Scene {
        let server = MockHejoServer()
        let terminal: TerminalWindowController
        let context: SettingsContext
        private let cleanup: () -> Void
        var panel: TerminalPanel { terminal.panel }
        var showing: Bool { terminal.model.navigation.showingSettings }

        init(connected: Bool = false) async {
            NSApplication.shared.finishLaunching()
            let (defaults, cleanup) = makeDefaults()
            self.cleanup = cleanup
            context = navigationFixture(defaults)
            Fixture.installStandard(server)
            let connector = HejoConnector(baseURL: URL(string: "https://example.com")!, transport: server,
                                          credentialStore: InMemoryCredentialStore(.sessionCookie("sample")))
            terminal = TerminalWindowController(dependencies: TerminalDependencies(connector: connector).memoryPhotos(),
                                                sizeSettings: PetSettings(defaults: defaults), startsModel: false)
            terminal.coverage = { _ in false }
            terminal.bindSettings(context, open: {})
            if connected { await terminal.model.connectAndLoad() }
        }

        func open(_ tab: SettingsTab) async throws {
            terminal.model.navigation.openSettings(tab)
            try #require(await waitUntil { self.panel.settingsEscape?.window === self.panel })
            await settle()
        }

        func settle() async {
            panel.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(300))
        }

        func escape(repeating: Bool = false) async throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: repeating, keyCode: 53))
            // 실제 ESC는 키 창에만 온다. 함께 도는 시험의 창이 키 창을 가져갔을 수 있어, 보내기 직전에 같은 차례에서 되찾는다.
            panel.makeKey()
            let isKey = panel.isKeyWindow
            try #require(isKey, "터미널 창이 키 창이어야 한다")
            panel.sendEvent(event)
            await settle()
        }

        /// 설정이 닫혔는가. 바쁜 시험 환경에서는 키 처리가 늦게 끝날 수 있어 기다린다.
        func closed() async -> Bool { await waitUntil(timeout: .seconds(5)) { !self.showing } }

        func find<V: NSView>(_ type: V.Type, where match: @escaping (V) -> Bool) -> V? {
            func search(_ view: NSView) -> V? {
                if let view = view as? V, match(view) { return view }
                return view.subviews.lazy.compactMap(search).first
            }
            return panel.contentView.flatMap(search)
        }

        func close() {
            terminal.hide()
            terminal.model.shutdown()
            cleanup()
        }
    }

    @Test func escapeClosesSettingsLikeTheChatButton() async throws {
        let scene = await Scene()
        defer { scene.close() }
        let vault = VaultSession()
        scene.context.vault = vault
        try await scene.open(.vault)
        #expect(await waitUntil { vault.visible })
        try await scene.escape()
        #expect(await scene.closed())
        #expect(await waitUntil { !vault.visible }, "금고 탭의 정리도 함께 된다")
        #expect(await waitUntil { scene.panel.settingsEscape == nil }, "설정이 사라지면 ESC를 받지 않는다")
        #expect(scene.terminal.isVisible)
        // 다시 열면 다시 받는다.
        try await scene.open(.general)
        try await scene.escape(repeating: true)
        #expect(scene.showing, "누르고 있어 반복된 ESC로는 닫지 않는다")
        try await scene.escape()
        #expect(await scene.closed())
    }

    @Test func searchFieldClearsBeforeClosing() async throws {
        let scene = await Scene()
        defer { scene.close() }
        try await scene.open(.general)
        let field = try #require(scene.find(NSTextField.self) { $0.placeholderString == "설정 검색" || $0.isEditable })
        try #require(scene.panel.makeFirstResponder(field))
        scene.context.navigation.query = "알림"
        await scene.settle()
        try await scene.escape()
        #expect(await waitUntil(timeout: .seconds(5)) { scene.context.navigation.query.isEmpty })
        #expect(scene.showing, "검색어만 지운다")
        try await scene.escape()
        #expect(await scene.closed())
    }

    /// 설정 안 입력칸(개발실 입력창과 같은 뷰)이 처리한 ESC와 글자 조합을 끝내는 ESC는 설정을 닫지 않는다.
    @Test func inputHandlesEscapeFirst() async throws {
        let scene = await Scene()
        defer { scene.close() }
        try await scene.open(.general)
        let composer = ComposerNSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        var actions: [ComposerKeyAction] = []
        composer.onKeyAction = { actions.append($0) }
        scene.panel.contentView?.addSubview(composer)
        defer { composer.removeFromSuperview() }
        try #require(scene.panel.makeFirstResponder(composer))

        composer.keyContext = ComposerKeyContext(running: true)
        try await scene.escape()
        composer.keyContext = ComposerKeyContext(mentionOpen: true)
        try await scene.escape()
        #expect(actions == [.stop, .closeMention] && scene.showing)

        composer.keyContext = ComposerKeyContext()
        composer.setMarkedText("하", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(composer.hasMarkedText())
        try await scene.escape()
        #expect(scene.showing, "조합 중의 ESC")
        composer.unmarkText()
        try await scene.escape()
        #expect(await scene.closed(), "입력칸이 쓰지 않은 ESC는 설정을 닫는다")
    }

    /// 입력기가 조합을 먼저 끝내고 같은 ESC를 창으로 넘기는 경우(한글 입력기).
    @Test func escapeThatCommittedACompositionDoesNotClose() async throws {
        final class CommitsThenForwards: NSTextView {
            override func keyDown(with event: NSEvent) {
                unmarkText()
                window?.cancelOperation(self)
            }
        }
        let scene = await Scene()
        defer { scene.close() }
        try await scene.open(.general)
        let input = CommitsThenForwards(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        scene.panel.contentView?.addSubview(input)
        defer { input.removeFromSuperview() }
        try #require(scene.panel.makeFirstResponder(input))
        input.setMarkedText("하", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await scene.escape()
        #expect(scene.showing)
        try await scene.escape()
        #expect(await scene.closed())
    }

    @Test func presentedThingsCloseAloneFirst() async throws {
        final class Shown: ObservableObject {
            @Published var popover = false
            @Published var preview = false
        }
        struct Page: View {
            @ObservedObject var shown: Shown
            @SettingsLocal private var text = ""
            var body: some View {
                VStack {
                    TextField("기억 찾기", text: $text)
                    Color.clear.frame(width: 40, height: 20).popover(isPresented: $shown.popover) { Text("안내").padding() }
                }
                .overlay {
                    if shown.preview {
                        HeadMemoryPreviewCard(report: ConsolidationReport(runID: "run", dryRun: true, changes: []), busy: false,
                                              close: { shown.preview = false }, run: {})
                    }
                }
            }
        }
        let scene = await Scene()
        defer { scene.close() }
        let shown = Shown()
        scene.context.headMemoryPanel = { AnyView(Page(shown: shown)) }
        try await scene.open(.headMemory)

        // 정리 시간 미리 보기: 커서가 어디에 있어도 카드만 닫힌다.
        let field = try #require(scene.find(NSTextField.self) { $0.placeholderString == "기억 찾기" })
        for typing in [false, true] {
            shown.preview = true
            await scene.settle()
            let focused = scene.panel.makeFirstResponder(typing ? field : nil)
            #expect(focused, "커서 \(typing)")
            try await scene.escape()
            #expect(await waitUntil(timeout: .seconds(5)) { !shown.preview }, "커서 \(typing)")
            let showing = scene.showing
            #expect(showing, "커서 \(typing): 카드만 닫힌다")
        }

        shown.popover = true
        try #require(await waitUntil { scene.panel.childWindows?.isEmpty == false })
        scene.panel.makeFirstResponder(nil)
        try await scene.escape()
        #expect(await waitUntil { !shown.popover })
        let afterPopover = scene.showing
        #expect(afterPopover, "팝오버만 닫힌다")
        try #require(await waitUntil { scene.panel.childWindows?.isEmpty != false })

        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        scene.panel.beginSheet(sheet, completionHandler: nil)
        try #require(scene.panel.attachedSheet === sheet)
        // 시트가 붙은 창은 키 창이 되지 못한다. 시트가 처리하지 않고 올려 보낸 ESC를 창이 받은 경우다.
        scene.panel.cancelOperation(nil)
        await scene.settle()
        let duringSheet = scene.showing
        #expect(duringSheet, "시트가 붙어 있는 동안 창으로 온 ESC는 설정을 닫지 않는다")
        scene.panel.endSheet(sheet)
        try #require(await waitUntil { scene.panel.attachedSheet == nil })
        try await scene.escape()
        #expect(await scene.closed(), "뜬 것이 없으면 설정이 닫힌다")
    }

    @Test func blockingCardKeepsItsOwnEscape() async throws {
        let scene = await Scene(connected: true)
        defer { scene.close() }
        let model = scene.terminal.model
        try #require(model.phase.isConnected)
        try await scene.open(.general)
        model.overlay = .confirmRemoveMember("nova")
        await scene.settle()
        scene.panel.makeFirstResponder(nil)
        try await scene.escape()
        #expect(await waitUntil(timeout: .seconds(5)) { model.overlay == nil })
        #expect(scene.showing, "카드만 닫힌다")
        try await scene.escape()
        #expect(await scene.closed())
    }
}
