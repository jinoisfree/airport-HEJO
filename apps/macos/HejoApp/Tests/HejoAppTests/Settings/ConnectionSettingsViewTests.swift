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

    /// 사용 중인 서버를 지우면 이 Mac으로 옮긴다. 로그인 정보를 지우지 못해도 옮긴 결과가 화면에 보인다.
    @Test func removingActiveServerShowsThisMacEvenWhenCredentialStays() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        rig.store.savedServers = [remoteAddress]
        rig.switching.currentAddress = remoteAddress
        let connection = rig.connection()
        #expect(connection.activeAddress == remoteAddress)
        rig.credentials.failDelete = true
        await connection.removeServer(remoteAddress)
        #expect(connection.activeAddress == "http://127.0.0.1:9119")
        #expect(connection.activeIsThisMac)
        #expect(connection.servers.map(\.address) == ["http://127.0.0.1:9119", remoteAddress])
        #expect(connection.message == "저장된 로그인 정보를 지우지 못했어요.")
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
