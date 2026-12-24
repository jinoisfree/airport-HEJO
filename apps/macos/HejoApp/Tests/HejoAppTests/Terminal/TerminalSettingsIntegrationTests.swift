import AppKit
import Testing
@testable import HejoApp

@MainActor
@Suite(.serialized) struct TerminalSettingsIntegrationTests {
    @Test func hiddenWindowOpensSettingsWithoutConnecting() throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        let deps = TerminalDependencies(connect: { fatalError() }, login: { _, _, _ in fatalError() })
        let terminal = TerminalWindowController(dependencies: deps.memoryPhotos(), sizeSettings: PetSettings(defaults: defaults), startsModel: false)
        terminal.coverage = { _ in false }
        defer { terminal.hide() }
        terminal.bindSettings(context, open: {})
        let panel = terminal.panel
        terminal.model.navigation.openSettings(.connection)
        #expect(terminal.isVisible && terminal.model.navigation.showingSettings)
        #expect(context.navigation.selected == .connection)
        context.navigation.closeTerminal()
        #expect(!terminal.isVisible)
        terminal.model.navigation.openSettings(.pet)
        #expect(terminal.panel === panel && terminal.isVisible && context.navigation.selected == .pet)
    }

    @Test func chatSurvivesSettingsAndIgnoresDrops() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        let harness = await TerminalHarness.make()
        let model = harness.model
        model.navigation.context = context
        model.setDraftText("작성 중")
        let project = try #require(model.selectedProject)
        let topic = try #require(model.selectedTopic)
        let rig = await ChatDropRig(harness: harness)
        defer { rig.tearDown() }
        let composer = try #require(rig.composer)
        let point = try #require(rig.composerPoint)
        let scroll = try #require(rig.find(NSScrollView.self) {
            !($0.documentView is NSTextView) && $0.convert($0.bounds, to: nil).minX > 640 && $0.bounds.height > 100
        })
        let offset = scroll.contentView.bounds.origin
        model.navigation.openSettings()
        await rig.settle()
        rig.load(text: "숨은 입력")
        #expect(rig.dragTarget(at: point) !== rig.dropView)
        model.navigation.showChat()
        await rig.settle()
        #expect(rig.composer === composer)
        #expect(scroll.window === rig.window && scroll.contentView.bounds.origin == offset)
        #expect(model.selectedProject?.id == project.id && model.selectedTopic?.id == topic.id)
        #expect(model.draft.text == "작성 중")
    }
}
