// 이 맥에서만 하는 실행과 화면 열기(계약 6절 **맥 앱 설정**). 연결·키체인·서버·업데이트는 모두 가짜다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
@Suite(.serialized) struct RemoteSettingActionsTests {
    /// 앱 하나. `restart()`는 저장된 값만 남기고 앱을 다시 켠 것과 같다.
    @MainActor private final class Rig {
        let settings: SettingsRig
        let context: SettingsContext
        let clock: Box<Date>
        let opened = Box<[SettingsAnchor]>([])
        let actions: RemoteSettingActions

        init(
            defaults: UserDefaults, server: String = remoteAddress, updater: AppUpdater? = nil,
            clock: Box<Date> = Box(Date(timeIntervalSince1970: 1_800_000_000))
        ) {
            let settings = SettingsRig(defaults: defaults)
            settings.switching.currentAddress = server
            self.settings = settings
            self.clock = clock
            context = SettingsContext(SettingsEnvironment(
                store: settings.store, services: settings.services, api: settings.api, switching: settings.switching,
                credentialStoreFor: { [credentials = settings.credentials] in credentials.storeFor($0) },
                petSettings: PetSettings(defaults: defaults), toggleTerminal: {}, homeDirectory: { fakeHome }, updater: updater))
            actions = RemoteSettingActions(
                context: context, openScreen: { [opened] in opened.value.append($0) }, defaults: defaults, now: { clock.value })
        }

        func restart(server: String = remoteAddress, updater: AppUpdater? = nil) -> Rig {
            Rig(defaults: settings.defaults, server: server, updater: updater, clock: clock)
        }

        func run(_ key: String, _ value: JSONValue, revision: Int = 7, server: String = remoteAddress) async -> RemoteOutcome? {
            await actions.run(key: key, value: value, revision: revision, server: server)
        }

        var saved: String {
            settings.defaults.data(forKey: RemoteSettingActions.recordsKey).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        var addresses: [String] { context.connection.servers.map(\.address) }
    }

    private func result(_ key: String, _ ok: Bool, revision: Int = 7, reason: String? = nil) -> AppSettingsReport.Result {
        .init(key: key, revision: revision, ok: ok, reason: reason)
    }

    /// 실패의 까닭은 비어 있지 않고 주소를 담지 않는다.
    private func expectFailure(_ outcome: RemoteOutcome?, _ text: String? = nil, line: SourceLocation = #_sourceLocation) {
        #expect(outcome?.ok == false, sourceLocation: line)
        let reason = outcome?.reason ?? ""
        #expect(!reason.isEmpty && !reason.contains("example") && !reason.contains("://"), sourceLocation: line)
        if let text { #expect(reason == text, sourceLocation: line) }
    }

    // MARK: 추가·빼기

    @Test func addServer() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = Rig(defaults: defaults)
        for _ in 0..<2 { #expect(await rig.run("app.server_add", .string(otherRemoteAddress + "/")) == .done) }
        #expect(rig.settings.store.savedServers == [otherRemoteAddress])
        for bad in ["http://plain.example.com", "https://me@example.com", "https://example.com/path", ""] {
            expectFailure(await rig.run("app.server_add", .string(bad)))
        }
        expectFailure(await rig.run("app.server_add", .bool(true)))
        #expect(rig.settings.store.savedServers == [otherRemoteAddress])
        #expect(rig.saved.isEmpty && rig.settings.switching.switchedTo.isEmpty)
    }

    @Test func removeServer() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = Rig(defaults: defaults)
        #expect(await rig.run("app.server_remove", .string(otherRemoteAddress)) == .done, "목록에 없으면 이미 뺀 것이다")
        #expect(rig.settings.credentials.deletedAccounts.isEmpty)

        try rig.context.connection.addServer(otherRemoteAddress)
        rig.settings.credentials.failDelete = true
        expectFailure(await rig.run("app.server_remove", .string(otherRemoteAddress)), "저장된 로그인 정보를 지우지 못했어요.")
        #expect(rig.addresses.contains(otherRemoteAddress))
        rig.settings.credentials.failDelete = false
        #expect(await rig.run("app.server_remove", .string(otherRemoteAddress)) == .done)
        #expect(!rig.addresses.contains(otherRemoteAddress))

        // 지금 쓰는 서버와 이 Mac은 뺄 수 없다.
        expectFailure(await rig.run("app.server_remove", .string(remoteAddress)))
        expectFailure(await rig.run("app.server_remove", .string("http://127.0.0.1:9119")), "이 Mac 항목은 지울 수 없어요.")
        expectFailure(await rig.run("app.server_remove", .string("http://plain.example.com")))
        #expect(rig.settings.switching.switchedTo.isEmpty && rig.saved.isEmpty)
    }

    // MARK: 전환

    @Test func switchServerSettlesOnceBackOnOldServer() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = Rig(defaults: defaults)
        #expect(await rig.run("app.server_switch", .string(otherRemoteAddress)) == nil)
        // 부른 쪽이 정리할 때까지 연결은 그대로고, 기록은 이미 있다.
        #expect(rig.settings.switching.switchedTo.isEmpty)
        #expect(rig.saved.contains("app.server_switch") && !rig.saved.contains("other.example.com"))
        #expect(rig.actions.settled(server: remoteAddress).isEmpty, "아직 하는 중이다")

        await settle { rig.context.connection.status != nil }
        #expect(rig.settings.switching.switchedTo == [otherRemoteAddress])
        #expect(rig.addresses.contains(otherRemoteAddress), "목록에 없던 주소는 더한 뒤 바꾼다")
        #expect(rig.actions.settled(server: otherRemoteAddress).isEmpty)
        #expect(rig.actions.settled(server: remoteAddress).isEmpty, "말한 서버가 아니라 실제로 쓰는 서버를 본다")
        #expect(!rig.saved.contains("other.example.com"))

        let back = rig.restart()
        #expect(back.actions.settled(server: remoteAddress) == [result("app.server_switch", true)])
        #expect(back.actions.settled(server: remoteAddress).isEmpty)
        #expect(back.saved.isEmpty)
    }

    @Test func switchServerRejectedBeforeStart() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = Rig(defaults: defaults)
        expectFailure(await rig.run("app.server_switch", .string("http://plain.example.com")))
        expectFailure(await rig.run("app.server_switch", .null))
        expectFailure(await rig.run("app.server_switch", .string(otherRemoteAddress), server: "https://third.example.com"))
        #expect(await rig.run("app.server_switch", .string(remoteAddress)) == .done, "이미 쓰는 서버다")
        await settle(rounds: 20)
        #expect(rig.saved.isEmpty && rig.settings.switching.switchedTo.isEmpty)
    }

    @Test func failedSwitchIsReportedOnTheSameServer() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = Rig(defaults: defaults)
        rig.settings.switching.failure = SettingsAPIError.failed(message: "\(otherRemoteAddress) 실패")
        #expect(await rig.run("app.server_switch", .string(otherRemoteAddress)) == nil)
        await settle { rig.context.connection.status != nil }
        await settle(rounds: 5)
        let results = rig.actions.settled(server: remoteAddress)
        #expect(results.map(\.ok) == [false])
        expectFailure(results.first.map { RemoteOutcome(ok: $0.ok, reason: $0.reason) })
        #expect(rig.actions.settled(server: remoteAddress).isEmpty)
    }

    // 규칙: 옮긴 직후 앱이 꺼져도 새 서버에 연결된 것을 보고 성공으로 안다. 옮기기 전에 꺼졌으면 실패다.
    @Test func switchInterruptedByQuit() async {
        for moved in [true, false] {
            let (defaults, cleanup) = makeDefaults()
            defer { cleanup() }
            let rig = Rig(defaults: defaults)
            rig.settings.switching.failure = SettingsAPIError.failed(message: "꺼짐")
            #expect(await rig.run("app.server_switch", .string(otherRemoteAddress)) == nil)
            // 전환이 돌기 전에 저장된 값으로 앱을 다시 켠다.
            if moved { #expect(rig.restart(server: otherRemoteAddress).actions.settled(server: otherRemoteAddress).isEmpty) }
            #expect(rig.restart().actions.settled(server: remoteAddress).map(\.ok) == [moved])
            await settle(rounds: 20)
        }
    }

    // MARK: 로그아웃

    @Test func logoutSettlesAfterLogin() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = Rig(defaults: defaults)
        try rig.settings.credentials.seed(remoteAddress)
        #expect(await rig.run("app.logout", .bool(true)) == nil)
        #expect(rig.settings.switching.disconnects == 0)
        #expect(rig.saved.contains("app.logout"))
        await settle { rig.settings.switching.disconnects == 1 }
        await settle(rounds: 5)
        #expect(try !rig.settings.credentials.has(remoteAddress))
        #expect(rig.settings.confirmation.asked.isEmpty, "카드에서 확인받았으므로 다시 묻지 않는다")
        #expect(rig.restart(server: otherRemoteAddress).actions.settled(server: otherRemoteAddress).isEmpty)
        #expect(rig.actions.settled(server: remoteAddress) == [result("app.logout", true)])
        #expect(rig.actions.settled(server: remoteAddress).isEmpty)
    }

    @Test func logoutFailureAndRejection() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = Rig(defaults: defaults)
        expectFailure(await rig.run("app.logout", .bool(false)))
        expectFailure(await rig.run("app.logout", .bool(true), server: otherRemoteAddress))
        #expect(rig.saved.isEmpty)
        rig.settings.credentials.failDelete = true
        #expect(await rig.run("app.logout", .bool(true)) == nil)
        await settle { rig.context.connection.message != nil }
        await settle(rounds: 5)
        #expect(rig.settings.switching.disconnects == 0)
        #expect(rig.actions.settled(server: remoteAddress) == [result("app.logout", false, reason: "로그아웃을 끝내지 못했어요.")])
    }

    // 규칙: 한 카드에 전환과 로그아웃이 함께 있으면 차례로 하고, 옮긴 새 서버에서 로그아웃하지 않는다.
    @Test func logoutAfterSwitchLeavesNewServerAlone() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = Rig(defaults: defaults)
        try rig.settings.credentials.seed(otherRemoteAddress)
        #expect(await rig.run("app.server_switch", .string(otherRemoteAddress), revision: 1) == nil)
        #expect(await rig.run("app.logout", .bool(true), revision: 2) == nil)
        await settle { rig.context.connection.status != nil }
        await settle(rounds: 20)
        #expect(try rig.settings.credentials.has(otherRemoteAddress))
        #expect(rig.settings.switching.disconnects == 0)
        #expect(rig.restart().actions.settled(server: remoteAddress).map(\.ok) == [true, false])
    }

    // MARK: 기한

    @Test func recordsExpireAfterADay() async {
        for (age, kept) in [(RemoteSettingActions.keep - 1, true), (RemoteSettingActions.keep, false)] {
            let (defaults, cleanup) = makeDefaults()
            defer { cleanup() }
            let rig = Rig(defaults: defaults)
            #expect(await rig.run("app.logout", .bool(true)) == nil)
            await settle { rig.settings.switching.disconnects == 1 }
            await settle(rounds: 5)
            rig.clock.value += age
            #expect(rig.actions.settled(server: remoteAddress).count == (kept ? 1 : 0))
        }
    }

    // MARK: 업데이트

    private let newer = sampleRelease(build: "202601020000")

    private func updaterRig(
        _ releases: [Result<AppRelease?, Error>], build: String = "202601010000", automatic: Bool = false
    ) throws -> UpdaterRig {
        let rig = try UpdaterRig(
            build: build, source: FakeReleaseSource(releases: releases, downloads: [.bytes(Data(count: 16))]), automatic: automatic)
        rig.wire(connected: Box(true), quiet: Box(true), notices: Box([]))
        return rig
    }

    @Test func updateRejectedRightAway() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        expectFailure(await Rig(defaults: defaults).run("app.update", .bool(true)))
        let cases: [(build: String, releases: [Result<AppRelease?, Error>], reason: String)] = [
            ("0", [.success(newer)], "이 앱은 앱 안에서 업데이트할 수 없어요."),
            ("202601010000", [.success(nil)], "새 버전이 없어요."),
            ("202601020000", [.success(newer)], "새 버전이 없어요."),
            ("202601010000", [.failure(HejoError.connectionFailed(.timeout))], "업데이트를 확인하지 못했어요."),
        ]
        for item in cases {
            let update = try updaterRig(item.releases, build: item.build, automatic: true)
            defer { update.cleanup() }
            let rig = Rig(defaults: defaults, updater: update.updater)
            expectFailure(await rig.run("app.update", .bool(true)), item.reason)
            #expect(rig.saved.isEmpty && update.terminator.count == 0)
        }
    }

    // 규칙: 자동 업데이트를 켰든 껐든 기록을 남긴 뒤 받아서 설치하고, 다시 켜진 앱의 빌드로 결과를 정한다.
    @Test func updateSettlesByBuildAfterRelaunch() async throws {
        for (automatic, build) in [(false, "202601020000"), (true, "202601020000"), (false, "202601010000")] {
            let (defaults, cleanup) = makeDefaults()
            defer { cleanup() }
            let update = try updaterRig([.success(newer)], automatic: automatic)
            defer { update.cleanup() }
            let rig = Rig(defaults: defaults, updater: update.updater)
            #expect(await rig.run("app.update", .bool(true)) == nil)
            #expect(update.source.downloadBuilds.isEmpty && update.terminator.count == 0)
            #expect(rig.saved.contains("202601010000"))
            await settle { update.terminator.count == 1 }
            await settle(rounds: 5)
            #expect(update.terminator.count == 1)
            #expect(rig.actions.settled(server: remoteAddress).isEmpty, "앱이 꺼지는 중이다")

            let relaunched = try updaterRig([.success(newer)], build: build)
            defer { relaunched.cleanup() }
            let next = rig.restart(updater: relaunched.updater)
            #expect(rig.restart(server: otherRemoteAddress, updater: relaunched.updater)
                .actions.settled(server: otherRemoteAddress).isEmpty)
            let updated = build == newer.build
            #expect(next.actions.settled(server: remoteAddress) == [result(
                "app.update", updated, reason: updated ? nil : "업데이트하지 못했어요. 이전 버전을 그대로 쓰고 있어요.")])
            #expect(next.actions.settled(server: remoteAddress).isEmpty)
        }
    }

    @Test func updateFailureBeforeQuitIsReported() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let update = try updaterRig([.success(newer)])
        defer { update.cleanup() }
        update.preparer.failure = .releaseInvalid
        let rig = Rig(defaults: defaults, updater: update.updater)
        #expect(await rig.run("app.update", .bool(true)) == nil)
        #expect(rig.actions.settled(server: remoteAddress).isEmpty, "아직 하는 중이다")
        await settle { if case .failed = update.updater.state { true } else { false } }
        await settle(rounds: 5)
        #expect(update.terminator.count == 0)
        #expect(rig.actions.settled(server: remoteAddress).map(\.ok) == [false])
    }

    // 규칙: 보내던 글이 있으면 업데이터의 기존 질문을 따르고, 답하기 전에는 결과를 내지 않는다.
    @Test func updateWaitsForUnsentWork() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let update = try updaterRig([.success(newer)])
        defer { update.cleanup() }
        let asked = Box(0)
        update.updater.hasUnsentWork = { true }
        update.updater.confirm = { _, _, _ in asked.value += 1; return false }
        let rig = Rig(defaults: defaults, updater: update.updater)
        #expect(await rig.run("app.update", .bool(true)) == nil)
        await settle { asked.value == 1 }
        await settle(rounds: 5)
        #expect(asked.value == 1 && update.terminator.count == 0)
        #expect(update.updater.state == .ready(newer))
        #expect(rig.actions.settled(server: remoteAddress).isEmpty)
    }

    // MARK: 화면 열기

    @Test func openScreen() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let rig = Rig(defaults: defaults)
        for name in ["vault", "login", "permission", "preview", "headMemory", "studioAccounts"] {
            #expect(rig.actions.open(screen: name))
        }
        #expect(rig.opened.value == [.vault, .login, .permission, .preview, .headMemory, .studioAccounts])
        #expect(!rig.actions.open(screen: "nowhere") && !rig.actions.open(screen: ""))
        #expect(rig.opened.value.count == 6)
        expectFailure(await rig.run("app.theme", .string("dark")))
    }
}
