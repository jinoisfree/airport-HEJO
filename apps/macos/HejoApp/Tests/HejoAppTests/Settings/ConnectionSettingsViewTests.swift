import SwiftUI
import Testing
@testable import HejoApp

@MainActor
@Suite struct ConnectionSettingsViewTests {
    @Test func loginSearchDuringStatusFailureDoesNotChangeAccount() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        rig.switching.currentAddress = remoteAddress
        rig.api.statusFailure = .failed(message: "연결 실패")
        let connection = rig.connection()
        let navigation = SettingsNavigation()
        navigation.select(.connection, target: .login)
        let rows = RowFrames()
        let host = NSHostingView(rootView: ConnectionTabView(model: connection)
            .environmentObject(navigation)
            .onPreferenceChange(SettingsRows.self) { rows.frames = $0 })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        await settle {
            host.layoutSubtreeIfNeeded()
            return connection.message != nil && rows.frames[.login] != nil
        }
        #expect(connection.message == "연결 실패")
        #expect(rows.frames[.login]?.count == 1)
        #expect(rig.api.requests == ["GET /api/status"])
        #expect(rig.switching.logins == 0)
        #expect(rig.switching.disconnects == 0)
        #expect(rig.switching.switchedTo.isEmpty)
        #expect(rig.credentials.deletedAccounts.isEmpty)
    }

    @Test func updateSearchShowsOneRowWithoutStartingUpdate() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        rig.switching.currentAddress = remoteAddress
        let update = try UpdaterRig(source: FakeReleaseSource(releases: []))
        defer { update.cleanup() }
        update.wire(connected: Box(true), quiet: Box(true), notices: Box([]))
        let about = AboutModel(
            info: AppInfo(appVersion: "1.0", osVersion: "macOS", logFolder: update.folder),
            store: rig.store, connection: rig.connection(), general: rig.general(),
            clipboard: rig.clipboard, revealer: rig.revealer)
        let navigation = SettingsNavigation()
        navigation.select(.about, target: .update)
        for updater in [nil, update.updater] {
            let rows = RowFrames()
            let host = ViewProbe.host(
                AboutTabView(model: about, updater: updater)
                    .environmentObject(navigation)
                    .onPreferenceChange(SettingsRows.self) { rows.frames = $0 }
                    .frame(height: 600), width: 640)
            await settle {
                host.layoutSubtreeIfNeeded()
                return rows.frames[.update] != nil
            }
            #expect(rows.frames[.update]?.count == 1)
            #expect(rows.frames[.update]?.first?.isEmpty == false)
            #expect(rows.frames[.logs]?.count == 1)
        }
        #expect(!about.canOpenLogFolder)
        #expect(rig.revealer.opened.isEmpty)
        #expect(rig.clipboard.copied.isEmpty)
        #expect(update.source.releaseCalls == 0)
        #expect(update.source.downloadBuilds.isEmpty)
    }
}

private final class RowFrames: @unchecked Sendable {
    var frames: [SettingsAnchor: [CGRect]] = [:]
}
