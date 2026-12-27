import AppKit
import CryptoKit
import Foundation
import HejoCore
import os
import SwiftUI
import Testing
@testable import HejoApp

// 같은 메인 액터에서 동시에 수십 개의 연결을 시작해 승인 기한을 소모하지 않도록 한다.
@Suite(.serialized, .oneWindow)
@MainActor
struct VaultApprovalTests {
    private actor FakeSigner: VaultSigner {
        var calls: [String] = []
        var key: VaultDeviceKey?

        func currentKey() -> VaultDeviceKey? {
            calls.append("read")
            return key
        }

        func createKey() -> VaultDeviceKey {
            calls.append("create")
            let result = VaultDeviceKey(fingerprint: String(repeating: "a", count: 64), publicKey: "sample")
            key = result
            return result
        }

        func sign(_ challenge: VaultChallenge, decision: String) throws -> String {
            calls.append("\(challenge.id)-\(decision)")
            return "c2FtcGxl"
        }

        func signV2(_ challenge: VaultChallengeV2, decision: String) throws -> String {
            calls.append("\(challenge.id)-\(decision)")
            return "c2FtcGxl"
        }
    }

    private static let scope = #"{"agents":[{"profile":"atlas","display_name":"Atlas","managed":true,"head":true},{"profile":"worker","display_name":"Worker","managed":true,"head":false},{"profile":"other","display_name":"Other","managed":false,"head":false}]}"#

    @Test func manageWithoutKeyOrCardRechecksScope() async throws {
        let harness = await TerminalHarness.make { $0.plugin("GET", "/head/scope", .ok(Self.scope)) }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        let state = VaultApprovalState(signer: signer)
        var opened: [String] = []
        await state.refreshEmployees(client: client, head: "atlas")
        #expect(state.employees.map(\.profile) == ["worker"])
        for profile in ["other", "atlas", "worker"] {
            await state.manage(profile, client: client, head: "atlas") { opened.append($0) }
        }
        #expect(opened == ["worker"])
        for replacement in [
            Self.scope.replacingOccurrences(of: "atlas", with: "newhead"),
            Self.scope.replacingOccurrences(of: "other", with: "worker"),
            Self.scope.replacingOccurrences(of: "other", with: " "),
            Self.scope.replacingOccurrences(of: #""managed":true"#, with: #""managed":false"#)
        ] {
            harness.server.plugin("GET", "/head/scope", .ok(Self.scope))
            await state.refreshEmployees(client: client, head: "atlas")
            harness.server.plugin("GET", "/head/scope", .ok(replacement))
            await state.manage("worker", client: client, head: "atlas") { opened.append($0) }
            #expect(state.employees.isEmpty)
            #expect(state.scopeNotice != nil)
        }
        harness.server.plugin("GET", "/head/scope", .ok(Self.scope))
        await state.refreshEmployees(client: client, head: "atlas")
        let before = harness.server.sent("GET", "/head/scope").count
        let gate = harness.server.gate("GET", "/head/scope")
        let task = Task {
            await state.manage("worker", client: client, head: "atlas") { opened.append($0) }
        }
        #expect(await waitUntil { harness.server.sent("GET", "/head/scope").count > before })
        task.cancel()
        gate.open()
        await task.value
        #expect(opened == ["worker"])
        #expect(await signer.calls.isEmpty)
        #expect(!harness.server.requests.contains { $0.pluginPath == "/vault" || $0.pluginPath.hasSuffix("/respond") })
    }

    @Test func requestStatusOnlyShowsManagedEmployeesOnRegisteredDevice() async throws {
        let harness = await TerminalHarness.make { $0.plugin("GET", "/head/scope", .ok(Self.scope)) }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        let state = VaultApprovalState(signer: signer)
        _ = await signer.createKey()
        await state.refreshEmployees(client: client, head: "atlas")
        for (code, label) in [
            ("installed", "요청 도구 설치됨 · 전달 미확인"),
            ("observed", "이번 실행에서 요청 전달 확인"),
            ("blocked", "연결 제한")
        ] {
            harness.server.plugin("POST", "/vault", .ok(
                #"{"registered":true,"items":[],"staff":{"worker":"\#(code)","other":"observed"}}"#))
            await state.refresh(client: client, head: "atlas")
            #expect(state.requestStatus == ["worker": label])
            #expect((state.deliveryNotice?.contains("서비스 재시작") == true) == (code == "installed"))
            #expect(state.items.isEmpty)
        }
        harness.server.plugin("POST", "/vault", .ok(#"{"registered":true,"items":[]}"#))
        await state.refresh(client: client, head: "atlas")
        #expect(state.requestStatus == ["worker": "미확인"])
        #expect(state.deliveryNotice == nil)
        harness.server.plugin("POST", "/vault", .ok(#"{"registered":false,"items":[]}"#))
        await state.refresh(client: client, head: "atlas")
        #expect(state.requestStatus.isEmpty)
        #expect(state.deliveryNotice == nil)
    }

    private static func lockRequest() -> String {
        let expires = Int(Date().timeIntervalSince1970) + 60
        let device = String(repeating: "a", count: 64)
        return #"{"registered":true,"items":[{"server":"example.com","head":"atlas","profile":"worker","device":"\#(device)","session":"login","requester":"topic","action":"lock","manager":"bitwarden","id":"request","nonce":"challenge","expires":\#(expires)}]}"#
    }

    private func pollingScene(link: DroppableStreamServer? = nil) async -> (TerminalModel, MockHejoServer, FakeSigner, VaultSession, () -> Void) {
        let server = link?.inner ?? MockHejoServer()
        Fixture.installStandard(server)
        ControlRoomScene.install(server)
        let locks = Self.lockRequest().replacingOccurrences(of: "atlas", with: "default")
        let unlocks = Self.unlockRequest().replacingOccurrences(of: "atlas", with: "default")
        server.plugin("POST", "/vault") { request in
            request.json["action"] == .string("approval.pending") ? .ok(locks) : .ok(unlocks)
        }
        let transport: any HTTPTransport = link ?? server
        let connector = HejoConnector(baseURL: URL(string: "https://example.com")!, transport: transport,
                                      credentialStore: InMemoryCredentialStore(.sessionCookie("sample")))
        let signer = FakeSigner()
        _ = await signer.createKey()
        var dependencies = TerminalDependencies(connector: connector).memoryPhotos()
        dependencies.approvalSigner = signer
        let window = VaultSession()
        let (settings, _, cleanup) = TestDefaults.make("vault-lock")
        let model = TerminalModel(dependencies: dependencies, settingsDefaults: settings, vault: window)
        await model.connectAndLoad()
        return (model, server, signer, window, cleanup)
    }

    @Test(arguments: ["/head", "/projects/\(ControlRoomScene.projectID)"])
    func chatSwitchesSharePollingUntilHeadAccessIsDenied(_ path: String) async throws {
        let (model, server, signer, _, cleanup) = await pollingScene()
        defer { model.shutdown(); cleanup() }
        try #require(await waitUntil { model.vaultApproval.pendingCount == 2 && model.selectedProjectID == "proj_a" })
        let state = model.vaultApproval
        for project in ["proj_b", "proj_a", "proj_b"] {
            #expect(await model.enterHead())
            #expect(model.isHeadSelected)
            #expect(model.vaultApproval === state)
            model.selectProject(project)
            #expect(!model.isHeadSelected)
            #expect(model.vaultApproval === state)
            #expect(model.vaultApproval.pendingCount == 2)
        }
        #expect(await signer.calls == ["create", "read"])
        #expect(server.sent("POST", "/vault").map { $0.json["action"] } == [
            .string("approval.pending"), .string("approval.pending.v2")
        ])
        #expect(await model.enterHead())
        state.select(try #require(state.items.first), .deny)
        try #require(state.selection != nil)
        server.plugin("GET", path, .error(403, code: "forbidden"))
        await model.refreshHead()
        #expect(state.selection == nil)
        #expect(model.vaultApproval.pendingCount == 0)
        #expect(model.vaultApproval.results.isEmpty)
        #expect(await signer.calls == ["create", "read"])
    }

    @Test func vaultOpensSettingsVaultTabInsteadOfWindow() async throws {
        let (model, _, _, vault, cleanup) = await pollingScene()
        defer { model.shutdown(); cleanup() }
        try #require(await waitUntil { model.vaultApproval.pendingCount == 2 && model.head?.profile == "default" })
        let (defaults, cleanDefaults) = makeDefaults()
        defer { cleanDefaults() }
        let context = navigationFixture(defaults)
        model.navigation.context = context
        context.vault = model.vault
        #expect(model.vault === vault)
        let app = NSApplication.shared
        let windows = app.windows.count

        // 메뉴 막대·헤드 채팅의 '금고 열기'는 설정을 열고 금고 탭으로 간다.
        #expect(AppDelegate.vaultMenuTitle == "금고…")
        model.openVault()
        #expect(model.navigation.showingSettings && context.navigation.selected == .vault)
        let opened = try #require(vault.model)
        #expect(opened.head == "default")
        #expect(app.windows.count == windows)
        #expect(!app.windows.contains { $0.title == "HEJO Vault" })

        // 헤드 승인 화면의 직원 금고 열기도 같은 탭에서 그 직원의 보안 화면을 고른다.
        model.navigation.showChat()
        #expect(await model.enterHead())
        model.openEmployeeVault("worker")
        #expect(model.navigation.showingSettings && context.navigation.selected == .vault)
        #expect(vault.model === opened && opened.openingEmployee && opened.security)

        // 탭이 사라지면 예전 창 닫기처럼 표시 정보를 버린다.
        vault.appear()
        vault.disappear()
        #expect(vault.model == nil && !vault.visible)

        // 설정을 열 수 없으면(진행 중인 시트) 화면 없는 금고를 남기지 않는다.
        model.navigation.showChat()
        model.navigation.prepareSettings = { false }
        model.openVault()
        #expect(!model.navigation.showingSettings && vault.model == nil)

        // 탭을 직접 고르면 지금의 연결과 헤드로 연다.
        vault.appear()
        #expect(vault.model?.head == "default" && vault.notice == nil)
        vault.disappear()
    }

    @Test func vaultTabWithoutLoginShowsGuidance() {
        let vault = VaultSession()
        vault.show(client: nil, head: nil)
        #expect(vault.model == nil && vault.notice == VaultSession.loginRequired)
        vault.appear()
        #expect(vault.model == nil && vault.visible)
        vault.disappear()
        #expect(vault.notice == nil)
    }

    @Test func screenLockDropsDecisionAndRestartsOnlyReadPolling() async throws {
        let (model, server, signer, window, cleanup) = await pollingScene()
        defer { model.shutdown(); cleanup() }
        #expect(await waitUntil { model.vaultApproval.pendingCount == 2 })
        let old = model.vaultApproval
        old.select(try #require(old.items.first), .approve)
        #expect(old.selection != nil)
        window.sessionChanged(Notification(name: Notification.Name("com.apple.screenIsLocked")))
        #expect(old.selection == nil)
        #expect(model.vaultApproval !== old)
        let suspended = model.vaultApproval
        await model.refreshHead()
        #expect(model.vaultApproval === suspended)
        #expect(suspended.pendingCount == 0)
        window.sessionChanged(Notification(name: Notification.Name("com.apple.screenIsUnlocked")))
        #expect(await waitUntil { model.vaultApproval.pendingCount == 2 })
        #expect(model.vaultApproval.selection == nil)
        #expect(await signer.calls == ["create", "read", "read"])
        #expect(server.sent("POST", "/vault").allSatisfy {
            $0.json["action"] == .string("approval.pending") || $0.json["action"] == .string("approval.pending.v2")
        })
    }

    @Test(arguments: [true, false])
    func overlappingSleepAndLockDiscardSignedUnlock(wakeFirst: Bool) async throws {
        let (model, server, signer, window, cleanup) = await pollingScene()
        defer { model.shutdown(); cleanup() }
        let client = try #require(model.pluginClient)
        try #require(await waitUntil { model.vaultApproval.pendingCount == 2 })
        let old = model.vaultApproval
        old.select(try #require(old.items.first { $0.id == "unlock" }), .approve)
        await old.confirm(client: client, head: "default")
        try #require(old.unlockPrompt != nil)
        let before = server.sent("POST", "/vault").count

        func notify(_ name: Notification.Name) {
            window.sessionChanged(Notification(name: name))
        }
        notify(NSWorkspace.willSleepNotification)
        #expect(old.selection == nil && old.unlockPrompt == nil)
        let suspended = model.vaultApproval
        #expect(suspended !== old && suspended.pendingCount == 0 && suspended.results.isEmpty)
        notify(Notification.Name("com.apple.screenIsLocked"))
        let unlock = Notification.Name("com.apple.screenIsUnlocked")
        notify(wakeFirst ? NSWorkspace.didWakeNotification : unlock)
        await model.refreshHead()
        #expect(window.protected && model.vaultApproval === suspended)
        #expect(server.sent("POST", "/vault").count == before)

        notify(wakeFirst ? unlock : NSWorkspace.didWakeNotification)
        try #require(await waitUntil { model.vaultApproval.pendingCount == 2 })
        let fresh = model.vaultApproval
        #expect(fresh !== suspended && fresh !== old)
        #expect(fresh.selection == nil && fresh.unlockPrompt == nil)
        for state in [old, fresh] {
            await state.confirm(client: client, head: "default", password: "sampleUnlockOnly")
        }
        #expect(await signer.calls == ["create", "read", "unlock-approve", "read"])
        #expect(server.sent("POST", "/vault").dropFirst(before).map { $0.json["action"] } == [
            .string("approval.pending"), .string("approval.pending.v2")
        ])
        #expect(!server.requests.contains { $0.bodyText.contains("sampleUnlockOnly") })
    }

    @Test func streamReconnectDiscardsSignedUnlockAndReloadsOnlyReads() async throws {
        let link = DroppableStreamServer(inner: MockHejoServer())
        let (model, server, signer, _, cleanup) = await pollingScene(link: link)
        defer { model.shutdown(); cleanup() }
        let client = try #require(model.pluginClient)
        try #require(await waitUntil { model.vaultApproval.pendingCount == 2 && model.eventStream == .live })
        let old = model.vaultApproval
        old.select(try #require(old.items.first { $0.id == "unlock" }), .approve)
        await old.confirm(client: client, head: "default")
        try #require(old.unlockPrompt != nil)
        let before = server.sent("POST", "/vault").count
        link.drop()
        try #require(await waitUntil { model.eventStream == .reconnecting(attempt: 1) })
        #expect(old.unlockPrompt == nil && old.selection == nil)
        #expect(model.vaultApproval.pendingCount == 0)
        try #require(await waitUntil { link.opens == 2 && model.eventStream == .live && model.vaultApproval.pendingCount == 2 })
        #expect(model.vaultApproval !== old)
        #expect(model.vaultApproval.unlockPrompt == nil)
        #expect(await signer.calls == ["create", "read", "unlock-approve", "read"])
        #expect(server.sent("POST", "/vault").dropFirst(before).map { $0.json["action"] } == [
            .string("approval.pending"), .string("approval.pending.v2")
        ])
    }

    @Test func pollingWithoutKeyDoesNotCreateOrSend() async throws {
        let harness = await TerminalHarness.make()
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        let state = VaultApprovalState(signer: signer)
        let task = Task { await state.pollPending(client: client, head: "atlas") }
        #expect(await waitUntil { state.canCreate })
        task.cancel()
        await task.value
        #expect(await signer.calls == ["read"])
        #expect(harness.server.sent("POST", "/vault").isEmpty)
    }

    @Test func pollingReplacesCardsAndPreservesExplicitChoice() async throws {
        let harness = await TerminalHarness.make {
            $0.plugin("POST", "/vault", .ok(Self.lockRequest()))
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        let task = Task { await state.pollPending(client: client, head: "atlas", interval: .milliseconds(10)) }
        defer { task.cancel() }
        #expect(await waitUntil { harness.server.sent("POST", "/vault").count >= 4 && state.pendingCount == 1 })
        #expect(state.items.map(\.id) == ["request"])
        let item = try #require(state.items.first)
        state.select(item, .approve)
        harness.server.plugin("POST", "/vault", .ok(#"{"registered":false,"items":[]}"#))
        task.cancel()
        await task.value
        #expect(state.selection?.item == item)
        state.cancel()
        let restart = Task { await state.pollPending(client: client, head: "atlas") }
        #expect(await waitUntil { state.registration == false })
        restart.cancel()
        await restart.value
        #expect(state.items.isEmpty)
        #expect(await signer.calls == ["create", "read"])
        #expect(harness.server.sent("POST", "/vault").allSatisfy {
            $0.json["action"] == .string("approval.pending") || $0.json["action"] == .string("approval.pending.v2")
        })
    }

    @Test func cancelledPollingIgnoresDelayedReply() async throws {
        let harness = await TerminalHarness.make {
            $0.plugin("POST", "/vault", .ok(Self.lockRequest()))
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        let gate = harness.server.gate("POST", "/vault")
        let task = Task { await state.pollPending(client: client, head: "atlas") }
        #expect(await waitUntil { !harness.server.sent("POST", "/vault").isEmpty })
        #expect(!state.busy)
        task.cancel()
        gate.open()
        await task.value
        #expect(state.registration == nil)
        #expect(state.items.isEmpty)
        #expect(harness.server.sent("POST", "/vault").count == 1)
    }

    @Test(arguments: ["approve", "deny"])
    func onlyExplicitConfirmationSendsSignedDecision(decision: String) async throws {
        let pending = Self.lockRequest()
        let harness = await TerminalHarness.make { server in
            server.plugin("POST", "/vault") { request in
                switch request.json["action"] {
                case .string("approval.pending"): return .ok(pending)
                case .string("prepare"): return .ok(#"{"ticket":"once"}"#)
                case .string("sources"):
                    return .ok(#"{"sources":[{"name":"bitwarden","installed":true,"enabled":true,"unlocked":false}]}"#)
                case .string("approval.decide"):
                    return .ok(#"{"decision":"\#(decision)","locked":\#(decision == "approve")}"#)
                default: return .error(400, code: "invalid_request")
                }
            }
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        let state = VaultApprovalState(signer: signer)
        #expect(await signer.calls.isEmpty)
        await state.refresh(client: client, head: "atlas")
        #expect(state.canCreate)
        #expect(harness.server.sent("POST", "/vault").isEmpty)
        await state.refresh(client: client, head: "atlas", create: true)
        let item = try #require(state.items.first)
        state.select(item, .approve)
        state.cancel()
        await state.confirm(client: client, head: "atlas")
        harness.server.plugin("GET", "/head/scope", .ok(Self.scope))
        await state.refreshEmployees(client: client, head: "atlas")
        state.select(item, .approve)
        var opened: [String] = []
        await state.manage(item.profile, client: client, head: "atlas") { opened.append($0) }
        #expect(opened == ["worker"])
        #expect(state.selection == nil)
        await state.confirm(client: client, head: "atlas")
        state.select(item, decision == "approve" ? .approve : .deny)
        #expect(await signer.calls == ["read", "create"])
        var changes: [String] = []
        await state.confirm(client: client, head: "atlas") { changes.append($0 + String($1)) }
        await state.confirm(client: client, head: "atlas") { changes.append($0 + String($1)) }
        #expect(changes == (decision == "approve" ? ["workertrue", "workerfalse"] : []))
        #expect(await signer.calls == ["read", "create", "request-\(decision)"])
        #expect(state.outcome == (decision == "approve" ? "worker · Bitwarden · 잠금 승인 · 잠김 확인" : "worker · Bitwarden · 잠금 거절 · 금고 작업 미시작"))
        let sent = harness.server.sent("POST", "/vault")
        var expected = ["approval.pending", "approval.pending.v2", "approval.pending", "approval.decide"]
        if decision == "approve" {
            expected += ["prepare", "sources"]
            let read = try #require(sent.first { $0.json["action"] == .string("sources") })
            #expect(read.json["profile"] == .string("worker"))
        }
        expected += ["approval.pending", "approval.pending.v2"]
        #expect(sent.map { $0.json["action"] } == expected.map { .string($0) })
        let post = try #require(sent.first { $0.json["action"] == .string("approval.decide") })
        #expect(post.bodyText.contains("c2FtcGxl"))
        #expect(post.bodyText.contains(decision))
        #expect(!harness.server.requests.contains { $0.pluginPath.hasSuffix("/respond") })
    }

    @Test(arguments: ["missing", "stillOpen", "lost", "unmanaged"])
    func lockAcknowledgementIsNotCurrentState(_ scenario: String) async throws {
        let pending = Self.lockRequest()
        let scope = scenario == "unmanaged" ? Self.scope.replacingOccurrences(of: "\"managed\":true", with: "\"managed\":false") : Self.scope
        let harness = await TerminalHarness.make { server in
            server.plugin("GET", "/head/scope", .ok(scope))
            server.plugin("POST", "/vault") { request in
                switch request.json["action"] {
                case .string("approval.pending"): return .ok(pending)
                case .string("approval.decide"): return .ok(#"{"decision":"approve","locked":true}"#)
                case .string("prepare"): return .ok(#"{"ticket":"once"}"#)
                case .string("sources") where scenario == "missing": return .ok(#"{"sources":[]}"#)
                case .string("sources") where scenario == "stillOpen":
                    return .ok(#"{"sources":[{"name":"bitwarden","installed":true,"enabled":true,"unlocked":true}]}"#)
                default: return .error(503, code: "hermes_unavailable")
                }
            }
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        await state.refresh(client: client, head: "atlas")
        let item = try #require(state.items.first)
        state.select(item, .approve)
        await state.confirm(client: client, head: "atlas")
        #expect(state.outcome?.hasSuffix(scenario == "stillOpen" ? "재조회 시 잠금 해제됨" : "현재 상태 미확인") == true)
        let sent = harness.server.sent("POST", "/vault")
        #expect(sent.filter { $0.json["action"] == .string("approval.decide") }.count == 1)
        #expect(sent.filter { $0.json["action"] == .string("prepare") }.count == (scenario == "unmanaged" ? 0 : 1))
    }

    @Test(arguments: ["approval.pending", "approval.pending.v2"])
    func deniedSessionClearsBothPagesAndRecovers(_ denied: String) async throws {
        let locks = Self.lockRequest()
        let unlocks = Self.unlockRequest()
        let harness = await TerminalHarness.make()
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        for expired in [false, true, false] {
            harness.server.plugin("POST", "/vault") { request in
                if expired && request.json["action"] == .string(denied) { return .error(401, code: "unauthorized") }
                return request.json["action"] == .string("approval.pending") ? .ok(locks) : .ok(unlocks)
            }
            await state.refresh(client: client, head: "atlas")
            #expect(state.pendingCount == (expired ? 0 : 2))
            #expect(state.results.count == (expired ? 0 : 1))
            #expect(state.registered == !expired)
            if expired {
                #expect(state.status.contains("로그인"))
                #expect(state.scopeNotice?.contains("직원 목록") == true)
            }
        }
        #expect(harness.server.sent("POST", "/vault").count == (denied == "approval.pending" ? 5 : 6))
    }

    @Test func bannerCountsDownToNextLiveRequestWithoutReloading() async throws {
        let harness = await TerminalHarness.make()
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        let now = Int(Date().timeIntervalSince1970)
        let unlocks = Self.unlockRequest(expires: now + 30)
        let locks = Self.lockRequest()
        harness.server.plugin("POST", "/vault") { request in
            request.json["action"] == .string("approval.pending") ? .ok(locks) : .ok(unlocks)
        }
        await state.refresh(client: client, head: "atlas")
        let last = try #require(state.items.last).expires
        #expect(state.pendingSummary(at: now)?.count == 2)
        #expect(state.pendingSummary(at: now + 29)?.seconds == 1)
        #expect(state.pendingSummary(at: now + 30)?.count == 1)
        #expect(state.pendingSummary(at: now + 30)?.seconds == last - now - 30)
        #expect(state.pendingSummary(at: last) == nil)
        #expect(harness.server.sent("POST", "/vault").count == 2)
    }

    private static func unlockRequest(expires: Int = Int(Date().timeIntervalSince1970) + 60) -> String {
        let device = String(repeating: "a", count: 64)
        return #"{"registered":true,"items":[{"server":"example.com","head":"atlas","profile":"second","device":"\#(device)","session":"login","requester":"topic","action":"vault.unlock","manager":"bitwarden","id":"unlock","nonce":"challenge","expires":\#(expires),"scope":"profile","leaseSeconds":0,"topicRef":"topic","deliveryRef":"delivery","generation":1,"sourceRef":"source"}],"results":[{"id":"previous","profile":"second","action":"vault.unlock","decision":"approved","state":"failed","at":1}]}"#
    }

    @Test func cancelledUnlockNeedsNewSignatureAndExpiryPreservesOtherCards() async throws {
        let harness = await TerminalHarness.make()
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        let deadline = Int(Date().timeIntervalSince1970) + 20
        let locks = Self.lockRequest()
        let unlock = Self.unlockRequest(expires: deadline)
        harness.server.plugin("POST", "/vault") { request in
            request.json["action"] == .string("approval.pending") ? .ok(locks) : .ok(unlock)
        }
        await state.refresh(client: client, head: "atlas")
        let item = try #require(state.items.first { $0.id == "unlock" })
        state.select(item, .approve)
        await state.confirm(client: client, head: "atlas")
        #expect(state.unlockPrompt != nil)
        state.cancelSelection()
        #expect(state.unlockPrompt == nil)
        #expect(state.outcome?.contains("Bitwarden · 결정 미전송 · 취소") == true)
        state.select(item, .approve)
        await state.confirm(client: client, head: "atlas")
        #expect(state.unlockPrompt != nil)
        #expect(await signer.calls.suffix(2) == ["unlock-approve", "unlock-approve"])
        state.discardExpired(at: deadline)
        #expect(state.unlockPrompt == nil)
        #expect(state.outcome?.contains("만료") == true)
        #expect(state.items.map(\.action) == ["lock"])
        #expect(!harness.server.requests.contains { $0.json["action"] == .string("approval.decide.v2") })
    }

    @Test(arguments: ["succeeded", "failed", "unknown", "not_started", "lost"], ["bitwarden", "onepassword"])
    func signedUnlockAndLockShareOneList(execution: String, name: String) async throws {
        let decision = execution == "not_started" ? "deny" : "approve"
        let locks = Self.lockRequest()
        let unlock = Self.unlockRequest().replacingOccurrences(of: "bitwarden", with: name)
        let scope = Self.scope.replacingOccurrences(of: "worker", with: "second")
        let other = name == "bitwarden" ? "onepassword" : "bitwarden"
        let result = decision == "approve" ? "approved" : "denied"
        let harness = await TerminalHarness.make { server in
            server.plugin("GET", "/head/scope", .ok(scope))
            server.plugin("POST", "/vault") { request in
                switch request.json["action"] {
                case .string("approval.pending"): return .ok(locks)
                case .string("approval.pending.v2"): return .ok(unlock)
                case .string("prepare"): return .ok(#"{"ticket":"once"}"#)
                case .string("sources"):
                    return .ok(#"{"sources":[{"name":"\#(other)","installed":true,"enabled":true,"unlocked":true},{"name":"\#(name)","installed":true,"enabled":true,"unlocked":\#(execution == "succeeded")}]}"#)
                case .string("approval.decide.v2") where execution == "lost":
                    return .error(502, code: "hermes_unavailable")
                case .string("approval.decide.v2"):
                    return .ok(#"{"id":"unlock","profile":"second","action":"vault.unlock","decision":"\#(result)","state":"\#(execution)","at":1}"#)
                default: return .error(400, code: "invalid_request")
                }
            }
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        await state.refresh(client: client, head: "atlas")
        #expect(state.pendingCount == 2)
        #expect(state.status == "등록된 기기 · 승인 요청 2건")
        #expect(state.results.first?.summary == "second · 잠금 해제 · 승인 · 금고 작업 실패")
        let item = try #require(state.items.first { $0.id == "unlock" })
        state.select(item, decision == "approve" ? .approve : .deny)
        await state.confirm(client: client, head: "atlas")
        let marker = "sampleUnlockOnly"
        if decision == "approve" {
            #expect(state.unlockPrompt?.id == "unlock")
            #expect(!harness.server.requests.contains { $0.json["action"] == .string("approval.decide.v2") })
            await state.confirm(client: client, head: "atlas", password: marker)
        }
        await state.confirm(client: client, head: "atlas", password: marker)
        #expect(state.unlockPrompt == nil)
        let expected = switch execution {
        case "succeeded": "승인 · 금고 작업 성공"
        case "failed": "승인 · 금고 작업 실패"
        case "unknown": "승인 · 금고 작업 확인 불가"
        default: "거절 · 금고 작업 미시작"
        }
        let receipt = try #require(state.outcome)
        #expect(receipt.hasPrefix(execution == "lost" ? "second · 잠금 해제 결과 미확인" : "second · 잠금 해제 · \(expected)"))
        let reads = harness.server.requests.filter { $0.json["action"] == .string("sources") }
        #expect(reads.count == (decision == "approve" ? 1 : 0))
        if decision == "approve" {
            let manager = try #require(VaultManager(rawValue: name))
            #expect(receipt.contains("\(manager.title) · 현재 " + (execution == "succeeded" ? "잠금 해제됨" : "잠김")))
            #expect(receipt.contains(execution == "succeeded" ? "직접 잠그세요" : "공식 로그인"))
            #expect(receipt.contains("다시 승인하지 마세요") == ["unknown", "lost"].contains(execution))
        }
        #expect(!receipt.contains(marker))
        #expect(state.results.first?.needsLockCheck == false)
        #expect(!harness.server.requests.contains { $0.json["action"] == .string("lock") })
        #expect(await signer.calls == ["create", "read", "unlock-\(decision)"])
        let decisions = harness.server.requests.filter { $0.json["action"] == .string("approval.decide.v2") }
        #expect(decisions.count == 1)
        #expect(decisions.first?.bodyText.contains(marker) == (decision == "approve"))
        #expect(!harness.server.requests.contains {
            $0.json["action"] != .string("approval.decide.v2") && $0.bodyText.contains(marker)
        })
    }

    private static func paymentFields(_ operation: String, id: String = "payment", device: String = "d",
                                      expires: Int = 1) -> [String: Any] {
        let execute = operation == "execute"
        return [
            "server": "example.com", "device": device, "session": "session", "head": "atlas", "profile": "worker",
            "requester": "topic", "topicRef": "t", "deliveryRef": "delivery", "generation": 1, "sourceRef": "source",
            "action": "payment.use", "manager": "local", "id": id, "nonce": "n", "expires": expires,
            "origin": "https://example.com", "instrumentRef": "opaque-card", "last4": "1234",
            "operation": operation, "targetDigest": String(repeating: "a", count: 64),
            "pendingRef": execute ? "pending" : "", "payee": execute ? "merchant" : "",
            "product": execute ? "item" : "", "currency": execute ? "KRW" : "", "amountMinor": execute ? "49000" : ""
        ]
    }

    private static func challenge(_ fields: [String: Any]) throws -> VaultApprovalRequest {
        let data = try JSONSerialization.data(withJSONObject: fields)
        return .request(try JSONDecoder().decode(VaultChallengeV2.self, from: data))
    }

    @Test func inputRequestsAreDenyOnlyWithUnsupportedNotice() throws {
        let base = Self.paymentFields("fill").filter {
            !["instrumentRef", "last4", "operation", "targetDigest",
              "pendingRef", "payee", "product", "currency", "amountMinor"].contains($0.key)
        }
        let login = base.merging(["action": "login.use", "itemRef": "item", "purpose": "login"]) { _, new in new }
        let fill = base.merging(["action": "password.fill", "itemRef": "item", "fieldKind": "password",
                                 "targetDigest": String(repeating: "a", count: 64)]) { _, new in new }
        for fields in [login, fill] {
            let item = try Self.challenge(fields)
            #expect(!item.canApprove)
            #expect(item.blockedNotice?.contains("이 기기에서 지원하지 않는 요청") == true)
        }
    }

    @Test func resultStagesSeparateApprovalFromExecution() throws {
        func stage(_ decision: String, _ state: String) throws -> String {
            let raw = #"{"id":"request","profile":"worker","action":"vault.unlock","decision":"\#(decision)","state":"\#(state)","at":1}"#
            return try JSONDecoder().decode(VaultApprovalResult.self, from: Data(raw.utf8)).stage
        }
        #expect(try stage("approved", "not_started") == "승인됨 · 실행 대기")
        #expect(try stage("approved", "running") == "승인됨 · 실행 중")
        #expect(try stage("approved", "succeeded") == "승인됨 · 실행 성공")
        #expect(try stage("approved", "failed") == "승인됨 · 실행 실패")
        #expect(try stage("approved", "unknown") == "승인됨 · 확인 불가")
        #expect(try stage("denied", "not_started") == "거절됨")
        #expect(try stage("expired", "not_started") == "만료됨")
        #expect(try stage("pending", "not_started") == "결정 대기")
        // 승인 자체는 성공으로 표시하지 않는다.
        #expect(try !stage("approved", "running").contains("성공"))
        // 잠금 해제 이력 표기는 그대로 유지한다.
        let raw = #"{"id":"request","profile":"worker","action":"vault.unlock","decision":"approved","state":"failed","at":1}"#
        #expect(try JSONDecoder().decode(VaultApprovalResult.self, from: Data(raw.utf8)).summary
            == "worker · 잠금 해제 · 승인 · 금고 작업 실패")
    }

    private static func paymentPending(_ operation: String = "execute", results: String = "[]") throws -> (String, Int) {
        let expires = Int(Date().timeIntervalSince1970) + 60
        let fields = paymentFields(operation, device: String(repeating: "a", count: 64), expires: expires)
        let item = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        return (#"{"registered":true,"items":[\#(item)],"results":\#(results)}"#, expires)
    }

    private static func paymentResult(_ decision: String, _ state: String) -> String {
        #"{"id":"payment","profile":"worker","action":"payment.use","decision":"\#(decision)","state":"\#(state)","at":1}"#
    }

    // 서버는 결제 실행 대신 카드 입력 허용을 낸다. 결제 항목이 와도 승인 없이 거절만 할 수 있다.
    @Test(arguments: ["execute", "fill"])
    func paymentUseCanOnlyBeDenied(operation: String) async throws {
        let (pending, _) = try Self.paymentPending(operation)
        let denied = Self.paymentResult("denied", "not_started")
        let harness = await TerminalHarness.make { server in
            server.plugin("POST", "/vault") { request in
                switch request.json["action"] {
                case .string("approval.pending"): return .ok(#"{"registered":true,"items":[]}"#)
                case .string("approval.pending.v2"): return .ok(pending)
                case .string("approval.decide.v2"): return .ok(denied)
                default: return .error(400, code: "invalid_request")
                }
            }
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        await state.refresh(client: client, head: "atlas")
        let item = try #require(state.items.first)
        #expect(!item.canApprove)
        #expect(item.title == "결제 정보 사용")
        #expect(item.blockedNotice == VaultApprovalRequest.unsupported)
        guard case .request(let challenge) = item else { Issue.record("결제 항목이 아님"); return }
        #expect(!VaultDeviceSigner.approvable(challenge))
        state.select(item, .approve)
        #expect(state.selection == nil)
        state.select(item, .deny)
        await state.confirm(client: client, head: "atlas")
        #expect(await signer.calls == ["create", "read", "payment-deny"])
        let decisions = harness.server.requests.filter { $0.json["action"] == .string("approval.decide.v2") }
        #expect(decisions.count == 1)
        #expect(decisions.first?.bodyText.contains("deny") == true)
        #expect(state.outcome == "worker · 결제 정보 사용 · 거절 · 금고 작업 미시작")
    }

    @Test func changedUnlockAfterSigningCannotConsumeProtectedInput() async throws {
        let pending = Self.unlockRequest()
        let harness = await TerminalHarness.make { $0.plugin("POST", "/vault", .ok(pending)) }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        await state.refresh(client: client, head: "atlas")
        #expect(state.loadNotice != nil)
        let item = try #require(state.items.first)
        state.select(item, .approve)
        await state.confirm(client: client, head: "atlas")
        #expect(state.unlockPrompt != nil)
        harness.server.plugin("POST", "/vault", .ok(pending.replacingOccurrences(of: "challenge", with: "changed")))
        await state.confirm(client: client, head: "atlas", password: "sampleUnlockOnly")
        #expect(state.unlockPrompt == nil)
        #expect(!harness.server.requests.contains { $0.bodyText.contains("sampleUnlockOnly") })
        #expect(!harness.server.requests.contains { $0.json["action"] == .string("approval.decide.v2") })
    }

    @Test func conflictingIDsAndRevokedRegistrationsCannotProduceCards() async throws {
        let locks = Self.lockRequest()
        let conflicting = Self.unlockRequest().replacingOccurrences(of: #""id":"unlock""#, with: #""id":"request""#)
        let harness = await TerminalHarness.make { server in
            server.plugin("POST", "/vault") { request in
                request.json["action"] == .string("approval.pending") ? .ok(locks) : .ok(conflicting)
            }
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        await state.refresh(client: client, head: "atlas")
        #expect(state.loadNotice?.contains("충돌") == true)
        #expect(state.status == "등록된 기기 · 확인 가능한 승인 요청 0건")
        #expect(state.pendingCount == 0)
        #expect(state.results.count == 1)
        harness.server.plugin("POST", "/vault") { request in
            request.json["action"] == .string("approval.pending")
                ? .ok(locks) : .ok(#"{"registered":false,"items":[],"results":[]}"#)
        }
        await state.refresh(client: client, head: "atlas")
        #expect(!state.registered)
        #expect(state.results.isEmpty)
        #expect(state.pendingCount == 0)
    }

    @Test func directUnlockDoesNotResolvePendingPayment() async throws {
        let path = "/pending/pnd_payment/respond"
        let payment = Fixture.approval("pnd_payment", topic: "topic_a")
            .replacingOccurrences(of: "\"terminal\"", with: "\"browser_vault\"")
            .replacingOccurrences(of: "\"ls\"", with: "\"payment\"")
        let harness = await TerminalHarness.make { server in
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([payment])))
            server.plugin("POST", path, .ok(#"{"id":"pnd_payment","kind":"approval","state":"resolved","choice":"deny","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
            server.plugin("POST", "/vault") { request in
                switch request.json["action"] {
                case .string("prepare"): return .ok(#"{"ticket":"sample"}"#)
                case .string("unlock"): return .ok(#"{"name":"bitwarden","unlocked":true}"#)
                case .string("sources"):
                    return .ok(#"{"sources":[{"name":"bitwarden","enabled":true,"installed":true,"unlocked":true}]}"#)
                default: return .error(400, code: "invalid_request")
                }
            }
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.pendingForSelectedTopic.count == 1 })
        let paymentRequest = try #require(model.pendingForSelectedTopic.first)
        model.setDraftText("작성 중")
        let client = try #require(model.pluginClient)
        let vault = VaultCoordinator(client: client, head: nil)
        vault.profile = "atlas"
        let state = VaultSecurityState()
        let marker = "sampleUnlockOnly"
        await state.run(vault, profile: "atlas", change: .unlock(.bitwarden), password: marker)
        #expect(state.errorMessage == nil)
        #expect(state.sources.first?.unlocked == true)
        #expect(model.pendingForSelectedTopic.map(\.id) == ["pnd_payment"])
        #expect(harness.server.sent("POST", path).isEmpty)

        await model.perform(.respondApproval(paymentRequest, .deny))
        #expect(model.pendingForSelectedTopic.isEmpty)
        #expect(model.draft.text == "작성 중")
        let requests = harness.server.requests
        let actions = requests.filter { $0.pluginPath == "/vault" }.map { $0.json["action"] }
        #expect(actions ==
                [.string("prepare"), .string("unlock"), .string("prepare"), .string("sources")])
        let replies = requests.filter { $0.pluginPath.hasSuffix("/respond") }.map(\.pluginPath)
        #expect(replies == [path])
        #expect(harness.server.sent("POST", path).first?.json["choice"] == .string("deny"))
        #expect(harness.server.sent("POST", "/topics/topic_a/messages").isEmpty)
        let leakedIntoURL = requests.contains {
            $0.path.contains(marker) || $0.query.values.contains { $0.contains(marker) }
        }
        #expect(!leakedIntoURL)
        let marked = requests.filter { $0.bodyText.contains(marker) }
        let onlyUnlock = marked.count == 1 && marked.first?.pluginPath == "/vault"
            && marked.first?.json["action"] == .string("unlock")
        #expect(onlyUnlock)
    }

    @Test func chatTextCannotApproveVaultOrPayment() async {
        let text = "금고 요청과 결제를 한 번 승인합니다"
        let messages = "/topics/topic_a/messages"
        let payment = Fixture.approval("pnd_payment", topic: "topic_a")
            .replacingOccurrences(of: "\"terminal\"", with: "\"browser_vault\"")
            .replacingOccurrences(of: "\"ls\"", with: "\"payment\"")
        let harness = await TerminalHarness.make {
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([payment])))
            $0.plugin("POST", messages, .created(Fixture.sendResult(
                message: Fixture.message("msg_u9", seq: 9, user: true, text: text),
                deliveries: [Fixture.delivery("dlv_9", message: "msg_u9", state: "running")])))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.pendingForSelectedTopic.count == 1 })
        model.setDraftText(text)
        await model.perform(.sendDraft(.queue))
        let sent = harness.server.sent("POST", messages)
        #expect(sent.count == 1)
        #expect(sent.first?.json["text"] == .string(text))
        #expect(model.pendingForSelectedTopic.map(\.id) == ["pnd_payment"])
        #expect(!harness.server.requests.contains {
            $0.path.contains("/vault") || $0.path.hasSuffix("/respond")
        })
    }

    @Test func testPaymentAndVaultRouting() async throws {
        let path = "/pending/pnd_payment/respond"
        let payment = Fixture.approval("pnd_payment", topic: "topic_a")
            .replacingOccurrences(of: "\"terminal\"", with: "\"browser_vault\"")
            .replacingOccurrences(of: "\"ls\"", with: "\"payment\"")
        let harness = await TerminalHarness.make {
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([payment])))
            $0.plugin("POST", path, .ok(#"{"id":"pnd_payment","kind":"approval","state":"resolved","choice":"allow_once","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.pendingForSelectedTopic.count == 1 })
        let request = try #require(model.pendingForSelectedTopic.first)

        // 금고 열기 자체는 대역으로 바꿔 실제 설정 화면이나 관리자에 접근하지 않는다.
        var openings = 0
        let entry = VaultApprovalEntry(openVault: { openings += 1 })
        entry.openVault()
        #expect(openings == 1)
        #expect(model.pendingForSelectedTopic.map(\.id) == ["pnd_payment"])
        #expect(harness.server.sent("POST", path).isEmpty)

        await model.perform(.respondApproval(request, .allowOnce))
        await model.perform(.respondApproval(request, .allowAlwaysTopic))
        let posts = harness.server.sent("POST", path)
        #expect(posts.isEmpty)
        #expect(model.pendingForSelectedTopic.map(\.id) == ["pnd_payment"])
        #expect(openings == 1)
        #expect(!harness.server.requests.contains { $0.path.contains("/vault") })
    }
}

// MARK: - 카드 입력 허용(vault.consent)

extension VaultApprovalTests {
    private static let consentJPEG = Data([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 0xff, 0xd9])

    private static func consentFields(id: String = "consent", profile: String = "worker", digest: String? = nil, screen: Any? = nil,
                                      expires: Int = Int(Date().timeIntervalSince1970) + 60) -> [String: Any] {
        let jpeg = consentJPEG
        let hash = SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined()
        return [
            "server": "example.com", "device": String(repeating: "a", count: 64), "session": "session",
            "head": "atlas", "profile": profile, "requester": "topic", "topicRef": "t", "deliveryRef": "delivery",
            "generation": 1, "sourceRef": "source", "action": "vault.consent", "manager": "local", "id": id,
            "nonce": "n", "expires": expires, "origin": "https://example.com", "label": "개인 카드",
            "screenDigest": digest ?? hash,
            "screen": screen ?? ["mime": "image/jpeg", "data": jpeg.base64EncodedString()],
        ]
    }

    private static func consentPending(_ fields: [String: Any], results: String = "[]") throws -> String {
        let item = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        return #"{"registered":true,"items":[\#(item)],"results":\#(results)}"#
    }

    private static func consentResult(_ decision: String, _ state: String, id: String = "consent", profile: String = "worker") -> String {
        #"{"id":"\#(id)","profile":"\#(profile)","action":"vault.consent","decision":"\#(decision)","state":"\#(state)","at":1}"#
    }

    @Test func consentCardShowsOnlyVerifiedScreen() throws {
        let valid = try Self.challenge(Self.consentFields())
        #expect(valid.consent != nil)
        #expect(valid.canApprove)
        #expect(valid.title == "카드 입력 허용")
        #expect(valid.consentScreen == Self.consentJPEG)
        #expect(valid.consentScreenNotice == nil)
        #expect(valid.blockedNotice == nil)
        #expect(valid.consentGuide == "허용하면 이 사이트에 카드 정보가 한 번 입력됩니다. 결제 버튼은 직원이 누릅니다.")
        #expect(VaultApprovalRequest.consentRequester(profile: valid.profile, head: "atlas", displayName: "Worker") == "직원 Worker")
        let own = try Self.challenge(Self.consentFields(profile: "atlas"))
        #expect(VaultApprovalRequest.consentRequester(profile: own.profile, head: "atlas", displayName: "Atlas") == "헤드 본인 (atlas)")
        #expect(own.consentGuide == "이 사이트에 카드 정보 입력을 한 번만 허용합니다. 결제 실행은 별도입니다. 결과는 헤드가 직접 확인합니다.")

        // 해시 불일치: 화면을 보이지 않고 "화면을 확인할 수 없음"을 알린다. 허용 자체는 가능하다.
        let mismatch = try Self.challenge(Self.consentFields(digest: String(repeating: "0", count: 64)))
        #expect(mismatch.consentScreen == nil)
        #expect(mismatch.consentScreenNotice?.hasPrefix("화면을 확인할 수 없음") == true)
        #expect(mismatch.canApprove)
        // 형식이 틀린 화면도 같다.
        let png = try Self.challenge(Self.consentFields(screen: ["mime": "image/png",
                                                                  "data": Self.consentJPEG.base64EncodedString()]))
        #expect(png.consentScreen == nil)
        #expect(png.consentScreenNotice?.hasPrefix("화면을 확인할 수 없음") == true)

        // 화면을 찍지 못함(none): 화면 없이 안내만 한다.
        let none = try Self.challenge(Self.consentFields(digest: "none", screen: NSNull()))
        #expect(none.consentScreen == nil)
        #expect(none.consentScreenNotice?.contains("찍지 못했습니다") == true)
        #expect(none.canApprove)
    }

    @Test func consentResultWording() throws {
        func summary(_ decision: String, _ state: String) throws -> VaultApprovalResult {
            try JSONDecoder().decode(VaultApprovalResult.self, from: Data(Self.consentResult(decision, state).utf8))
        }
        #expect(try summary("approved", "succeeded").consentStage == "카드 입력 허용됨")
        #expect(try summary("approved", "failed").consentStage == "전달 실패")
        #expect(try summary("approved", "unknown").consentStage == "확인 불가")
        #expect(try summary("approved", "running").consentStage == "허용 전달 중")
        #expect(try summary("denied", "not_started").consentStage == "거절됨")
        #expect(try summary("expired", "not_started").consentStage == "만료됨")
        #expect(try summary("approved", "succeeded").summary == "worker · 카드 입력 허용 · 카드 입력 허용됨")
        #expect(try summary("denied", "not_started").summary == "worker · 카드 입력 허용 · 거절됨")
    }

    @Test(arguments: [("worker", "approve", "succeeded", "카드 입력 허용됨"), ("worker", "approve", "failed", "전달 실패"),
                      ("worker", "approve", "unknown", "확인 불가"), ("worker", "deny", "not_started", "거절됨"),
                      ("atlas", "approve", "succeeded", "카드 입력 허용됨"), ("atlas", "deny", "not_started", "거절됨")])
    func consentDecisionSignsOnceAndShowsResult(profile: String, decision: String, execution: String, expected: String) async throws {
        let pending = try Self.consentPending(Self.consentFields(profile: profile))
        let result = Self.consentResult(decision == "approve" ? "approved" : "denied", execution, profile: profile)
        let harness = await TerminalHarness.make { server in
            server.plugin("POST", "/vault") { request in
                switch request.json["action"] {
                case .string("approval.pending"): return .ok(#"{"registered":true,"items":[]}"#)
                case .string("approval.pending.v2"): return .ok(pending)
                case .string("approval.decide.v2"): return .ok(result)
                default: return .error(400, code: "invalid_request")
                }
            }
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        await state.refresh(client: client, head: "atlas")
        let item = try #require(state.items.first)
        #expect(item.consent != nil)
        let choice: VaultApprovalState.Decision = decision == "approve" ? .approve : .deny
        // 연타: 같은 카드를 동시에 두 번 눌러도 서명과 전송은 한 번이다.
        let presses = (0..<3).map { _ in
            Task { @MainActor in await state.decideConsent(item, choice, client: client, head: "atlas") }
        }
        for press in presses { await press.value }
        await state.decideConsent(item, choice, client: client, head: "atlas")
        #expect(await signer.calls == ["create", "read", "consent-\(decision)"])
        let decisions = harness.server.requests.filter { $0.json["action"] == .string("approval.decide.v2") }
        #expect(decisions.count == 1)
        guard case .object(let params)? = decisions.first?.json["params"] else {
            Issue.record("결정 요청 형식 오류")
            return
        }
        #expect(params["decision"] == .string(decision))
        // 비밀은 보내지 않는다.
        #expect(decisions.first?.bodyText.contains("password") == false)
        #expect(state.consentOutcome?.profile == profile)
        #expect(state.consentOutcome?.text == expected)
        #expect(state.outcome == "\(profile) · 카드 입력 허용 · \(expected)")
        // 결정한 카드는 서버가 다시 보여도 열지 않는다.
        #expect(state.items.isEmpty)
        #expect(state.selection == nil)
        // 금고 잠금 상태 조회를 만들지 않는다.
        #expect(!harness.server.requests.contains { $0.json["action"] == .string("sources") })
    }

    @Test func headConsentRechecksRequesterBeforeSigningAndFollowingResults() async throws {
        let original = try Self.consentPending(Self.consentFields(profile: "atlas"))
        let changed = try Self.consentPending(Self.consentFields(profile: "worker"))
        let receipt = Self.consentResult("approved", "running", profile: "atlas")
        let staff = Self.consentResult("approved", "succeeded")
        let own = Self.consentResult("approved", "succeeded", profile: "atlas")
        let page = OSAllocatedUnfairLock(initialState: original)
        let harness = await TerminalHarness.make { server in
            server.plugin("POST", "/vault") { request in
                switch request.json["action"] {
                case .string("approval.pending"): return .ok(#"{"registered":true,"items":[]}"#)
                case .string("approval.pending.v2"): return .ok(page.withLock { $0 })
                case .string("approval.decide.v2"):
                    page.withLock { $0 = #"{"registered":true,"items":[],"results":[\#(staff)]}"# }
                    return .ok(receipt)
                default: return .error(400, code: "invalid_request")
                }
            }
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
        await state.refresh(client: client, head: "atlas")
        let first = try #require(state.items.first)
        page.withLock { $0 = changed }
        await state.decideConsent(first, .approve, client: client, head: "atlas")
        #expect(await signer.calls == ["create", "read"])
        #expect(!harness.server.requests.contains { $0.json["action"] == .string("approval.decide.v2") })
        #expect(state.consentOutcome?.text.contains("변경") == true)

        page.withLock { $0 = original }
        await state.refresh(client: client, head: "atlas")
        let again = try #require(state.items.first)
        await state.decideConsent(again, .approve, client: client, head: "atlas")
        // 결정 직후 자동 조회에서 같은 번호의 직원 결과가 와도 헤드의 응답을 유지한다.
        #expect(state.results.first?.profile == "worker")
        #expect(state.consentOutcome?.profile == "atlas")
        #expect(state.consentOutcome?.text == "허용 전달 중")
        page.withLock { $0 = #"{"registered":true,"items":[],"results":[\#(own)]}"# }
        await state.refresh(client: client, head: "atlas")
        #expect(state.consentOutcome?.profile == "atlas")
        #expect(state.consentOutcome?.text == "카드 입력 허용됨")
    }

    @Test(arguments: ["worker", "atlas"])
    func consentNotSentWhenTouchIDIsCancelledOrCardExpired(profile: String) async throws {
        let pending = try Self.consentPending(Self.consentFields(profile: profile))
        let harness = await TerminalHarness.make { server in
            server.plugin("POST", "/vault") { request in
                switch request.json["action"] {
                case .string("approval.pending"): return .ok(#"{"registered":true,"items":[]}"#)
                case .string("approval.pending.v2"): return .ok(pending)
                default: return .error(400, code: "invalid_request")
                }
            }
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let state = VaultApprovalState(signer: CancellingSigner())
        await state.refresh(client: client, head: "atlas")
        let item = try #require(state.items.first)
        await state.decideConsent(item, .approve, client: client, head: "atlas")
        #expect(!harness.server.requests.contains { $0.json["action"] == .string("approval.decide.v2") })
        #expect(state.consentOutcome?.text.hasPrefix("결정 미전송") == true)
        #expect(state.selection == nil)

        // 만료: 기존 만료 처리로 카드를 닫고 결정을 보내지 않는다.
        await state.refresh(client: client, head: "atlas")
        let again = try #require(state.items.first)
        state.discardExpired(at: again.expires)
        #expect(state.items.isEmpty)
        await state.decideConsent(again, .approve, client: client, head: "atlas")
        #expect(!harness.server.requests.contains { $0.json["action"] == .string("approval.decide.v2") })
    }

    private actor CancellingSigner: VaultSigner {
        func currentKey() -> VaultDeviceKey? {
            VaultDeviceKey(fingerprint: String(repeating: "a", count: 64), publicKey: "sample")
        }
        func createKey() -> VaultDeviceKey { currentKey()! }
        func sign(_ challenge: VaultChallenge, decision: String) throws -> String { throw CancellationError() }
        func signV2(_ challenge: VaultChallengeV2, decision: String) throws -> String { throw CancellationError() }
    }
}

// MARK: - 채팅의 금고 줄과 설정의 승인 창(REQ-CDM-01)

extension VaultApprovalTests {
    /// 헤드 대화를 연 장면. 대기 요청은 직원 worker의 잠금 한 건뿐이고 결정하면 목록에서 사라진다.
    private func singleRequestScene(expiresIn seconds: Int = 60) async throws -> (TerminalModel, MockHejoServer, FakeSigner, () -> Void) {
        let (model, server, signer, _, cleanup) = await pollingScene()
        try #require(await waitUntil { model.vaultApproval.pendingCount == 2 })
        let now = Int(Date().timeIntervalSince1970)
        let pending = Self.lockRequest().replacingOccurrences(of: "atlas", with: "default")
            .replacingOccurrences(of: #""expires":[0-9]+"#, with: "\"expires\":\(now + seconds)", options: .regularExpression)
        let empty = #"{"registered":true,"items":[]}"#
        let decided = OSAllocatedUnfairLock(initialState: false)
        server.plugin("GET", "/head/scope", .ok(Self.scope.replacingOccurrences(of: "atlas", with: "default")))
        server.plugin("POST", "/vault") { request in
            switch request.json["action"] {
            case .string("approval.pending"): return .ok(decided.withLock { $0 } ? empty : pending)
            case .string("approval.pending.v2"): return .ok(empty)
            case .string("prepare"): return .ok(#"{"ticket":"once"}"#)
            case .string("sources"):
                return .ok(#"{"sources":[{"name":"bitwarden","installed":true,"enabled":true,"unlocked":false}]}"#)
            case .string("approval.decide"):
                decided.withLock { $0 = true }
                let approved = request.bodyText.contains("approve\"")
                return .ok(#"{"decision":"\#(approved ? "approve" : "deny")","locked":\#(approved)}"#)
            default: return .error(400, code: "invalid_request")
            }
        }
        #expect(await model.enterHead())
        let client = try #require(model.pluginClient)
        await model.vaultApproval.refresh(client: client, head: "default")
        try #require(model.vaultApproval.items.map(\.id) == ["request"])
        return (model, server, signer, cleanup)
    }

    private func button(_ window: NSWindow, _ title: String) -> AXNode? {
        RowInteraction.nodes(window).first { $0.role == "AXButton" && ($0.title == title || $0.label == title) }
    }

    /// 창(또는 그 창의 시트)에서 글자가 `title`인 버튼을 찾아 누른다.
    private func press(_ title: String, in target: NSWindow, of window: NSWindow) async throws {
        try #require(await waitUntil(timeout: .seconds(10)) { self.button(window, title) != nil }, "\(title) 버튼")
        try await Task.sleep(for: .milliseconds(400))  // 카드가 바뀌며 움직이는 버튼의 자리가 정해진 뒤 누른다.
        await RowInteraction.click(target, try #require(button(window, title)))
    }

    /// 식별자가 `identifier`인 버튼을 눌러 승인 창을 연다. 바쁜 환경에서 첫 누름이 전달되지 않으면 다시 누른다.
    private func openSheet(_ window: NSWindow, _ identifier: String) async throws -> NSWindow {
        for _ in 0..<3 where window.attachedSheet == nil {
            try #require(await waitUntil(timeout: .seconds(10)) { !RowInteraction.find(window, identifier: identifier).isEmpty }, "\(identifier)")
            try await Task.sleep(for: .milliseconds(300))
            await RowInteraction.click(window, try #require(RowInteraction.find(window, identifier: identifier).first))
            _ = await waitUntil(timeout: .seconds(3)) { window.attachedSheet != nil }
        }
        return try #require(window.attachedSheet, "\(identifier)로 연 승인 창")
    }

    private func entryHeight(_ model: TerminalModel, _ style: VaultApprovalEntry.Style = .requestsOnly) -> CGFloat {
        ViewProbe.fittingHeight(of: VaultApprovalEntry(model: model, style: style), width: 600)
    }

    @Test func chatShowsVaultRowsOnlyForRequests() async throws {
        let (model, server, _, cleanup) = try await singleRequestScene()
        defer { model.shutdown(); cleanup() }
        let state = model.vaultApproval
        typealias Entry = VaultApprovalEntry
        #expect(Entry.rows(style: .requestsOnly, state: state, hasHead: true, showingPanel: false) == [.pending])
        #expect(Entry.rows(style: .full, state: state, hasHead: true, showingPanel: false) == [.actions, .pending, .guide])
        #expect(Entry.rows(style: .requestsOnly, state: state, hasHead: true, showingPanel: true).isEmpty)
        #expect(entryHeight(model) > 30)

        // 카드 입력 허용 요청은 카드로, 처리 결과는 결과 줄로 보인다.
        let consent = try Self.consentPending(Self.consentFields()).replacingOccurrences(of: "atlas", with: "default")
        let result = Self.consentResult("denied", "not_started")
        server.plugin("POST", "/vault") { request in
            switch request.json["action"] {
            case .string("approval.pending"): .ok(#"{"registered":true,"items":[]}"#)
            case .string("approval.pending.v2"): .ok(consent)
            case .string("approval.decide.v2"): .ok(result)
            default: .error(400, code: "invalid_request")
            }
        }
        let client = try #require(model.pluginClient)
        await state.refresh(client: client, head: "default")
        #expect(Entry.rows(style: .requestsOnly, state: state, hasHead: true, showingPanel: false) == [.consents])
        #expect(Entry.rows(style: .requestsOnly, state: state, hasHead: false, showingPanel: false).isEmpty)
        #expect(entryHeight(model) > 60)
        await state.decideConsent(try #require(state.items.first), .deny, client: client, head: "default")
        #expect(Entry.rows(style: .requestsOnly, state: state, hasHead: true, showingPanel: false) == [.result])
        #expect(entryHeight(model) > 10)

        // 요청도 결과도 없으면 채팅에서 자리를 차지하지 않는다. 라이트 팝오버는 그대로다.
        server.plugin("POST", "/vault", .ok(#"{"registered":true,"items":[]}"#))
        await state.refresh(client: client, head: "default")
        #expect(Entry.rows(style: .requestsOnly, state: state, hasHead: true, showingPanel: false).isEmpty)
        #expect(entryHeight(model) == 0)
        #expect(Entry.rows(style: .full, state: state, hasHead: true, showingPanel: false) == [.actions, .guide])
        #expect(entryHeight(model, .full) > 30)
        for (style, count) in [(Entry.Style.requestsOnly, 0), (.full, 1)] {
            let window = RowInteraction.show(VaultApprovalEntry(model: model, style: style).frame(width: 600), size: CGSize(width: 640, height: 200))
            defer { RowInteraction.close(window) }
            if count > 0 {
                #expect(await waitUntil(timeout: .seconds(10)) { !RowInteraction.find(window, identifier: "chat.vault.open").isEmpty })
            } else {
                try await Task.sleep(for: .milliseconds(300))
            }
            #expect(RowInteraction.find(window, identifier: "chat.vault.open").count == count)
            #expect(RowInteraction.find(window, identifier: "chat.vault.limits").count == count)
            #expect(RowInteraction.nodes(window).filter { $0.text == VaultApprovalGuide.text }.count == count)
        }
    }

    @Test func expiredRequestLeavesNoGapInChat() async throws {
        let (model, _, _, cleanup) = try await singleRequestScene(expiresIn: 3)
        defer { model.shutdown(); cleanup() }
        #expect(entryHeight(model) > 30)
        let expires = try #require(model.vaultApproval.items.first).expires
        #expect(await waitUntil(timeout: .seconds(10)) { Date().timeIntervalSince1970 >= Double(expires) })
        #expect(entryHeight(model) == 0)
    }

    /// 마지막 한 건을 처리하는 동안 목록이 먼저 비어도 창이 남고 결과까지 보인다.
    @Test(arguments: ["approve", "deny"])
    func lastRequestKeepsTheSheetWhileProcessing(decision: String) async throws {
        let (model, server, signer, cleanup) = try await singleRequestScene()
        defer { model.shutdown(); cleanup() }
        let state = model.vaultApproval
        let window = RowInteraction.show(VaultApprovalEntry(model: model).frame(width: 600), size: CGSize(width: 640, height: 600))
        defer { RowInteraction.close(window) }
        let sheet = try await openSheet(window, "chat.vault.pending")

        let title = decision == "approve" ? "승인" : "거절"
        try await press(title, in: sheet, of: window)
        try #require(await waitUntil { state.selection != nil })
        let gate = server.gate("POST", "/vault")
        try await press("서명하고 \(title)", in: sheet, of: window)
        try #require(await waitUntil { state.busy && state.items.isEmpty })
        for _ in 0..<20 {
            #expect(window.attachedSheet === sheet && state.busy)
            try await Task.sleep(for: .milliseconds(20))
        }
        gate.open()
        #expect(await waitUntil(timeout: .seconds(10)) { state.outcome != nil && !state.busy })
        #expect(window.attachedSheet === sheet)
        #expect(state.outcome == (decision == "approve" ? "worker · Bitwarden · 잠금 승인 · 잠김 확인" : "worker · Bitwarden · 잠금 거절 · 금고 작업 미시작"))
        #expect(await signer.calls.filter { $0.hasPrefix("request-") } == ["request-\(decision)"])
        #expect(server.sent("POST", "/vault").filter { $0.json["action"] == .string("approval.decide") }.count == 1)
        try await press("닫기", in: sheet, of: window)
        #expect(await waitUntil(timeout: .seconds(10)) { window.attachedSheet == nil })
        #expect(entryHeight(model) == 0)
    }

    /// 카드는 누르는 순간 목록에서 빠져 사라진다. 그래도 결정은 한 번 전송되고, 쉬지 않고 두 번 눌러도 한 번이다.
    @Test(arguments: [("허용", "approve", false, 1), ("거절", "deny", false, 1), ("허용", "approve", false, 2),
                      ("거절", "deny", false, 2), ("허용", "approve", true, 1), ("거절", "deny", true, 1)])
    func consentCardSendsItsDecisionOnce(title: String, decision: String, inSheet: Bool, presses: Int) async throws {
        let (model, server, signer, cleanup) = try await singleRequestScene()
        defer { model.shutdown(); cleanup() }
        let state = model.vaultApproval
        let pending = try Self.consentPending(Self.consentFields(expires: Int(Date().timeIntervalSince1970) + 600))
            .replacingOccurrences(of: "atlas", with: "default")
        let result = Self.consentResult(decision == "approve" ? "approved" : "denied", decision == "approve" ? "succeeded" : "not_started")
        server.plugin("POST", "/vault") { request in
            switch request.json["action"] {
            case .string("approval.pending"): .ok(#"{"registered":true,"items":[]}"#)
            case .string("approval.pending.v2"): .ok(pending)
            case .string("approval.decide.v2"): .ok(result)
            default: .error(400, code: "invalid_request")
            }
        }
        await state.refresh(client: try #require(model.pluginClient), head: "default")
        try #require(state.items.map(\.id) == ["consent"])
        let window = RowInteraction.show(VaultApprovalEntry(model: model, style: inSheet ? .full : .requestsOnly).frame(width: 600),
                                         size: CGSize(width: 640, height: 600))
        defer { RowInteraction.close(window) }
        let target = inSheet ? try await openSheet(window, "chat.vault.limits") : window
        try #require(await waitUntil(timeout: .seconds(10)) { self.button(window, title) != nil }, "\(title) 버튼")
        try await Task.sleep(for: .milliseconds(400))

        // 응답을 붙잡아, 카드가 사라진 뒤에도 보내기가 남아 있는지 본다.
        let gate = server.gate("POST", "/vault")
        let frame = try #require(button(window, title)).frame
        let point = target.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        for _ in 0..<presses {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                target.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: target.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            }
        }
        #expect(await waitUntil(timeout: .seconds(10)) { state.busy && self.button(window, title) == nil })
        gate.open()
        #expect(await waitUntil(timeout: .seconds(10)) { state.consentOutcome != nil && !state.busy })
        #expect(state.consentOutcome?.text == (decision == "approve" ? "카드 입력 허용됨" : "거절됨"))
        #expect(await signer.calls.filter { $0.hasPrefix("consent-") } == ["consent-\(decision)"])
        let sent = server.sent("POST", "/vault").filter { $0.json["action"] == .string("approval.decide.v2") }
        #expect(sent.count == 1)
        guard case .object(let params)? = sent.first?.json["params"] else { Issue.record("결정 요청 형식 오류"); return }
        #expect(params["decision"] == .string(decision))
    }

    @Test func approvalAccessNeedsAllFourConditions() async throws {
        for bits in 0..<16 {
            func on(_ bit: Int) -> Bool { bits & (1 << bit) != 0 }
            #expect(VaultApprovalAccess.isAllowed(connected: on(0), headAssigned: on(1), headSelected: on(2), readOnly: on(3)) == (bits == 0b0111))
        }
        let (model, _, _, cleanup) = try await singleRequestScene()
        defer { model.shutdown(); cleanup() }
        #expect(VaultApprovalAccess.isAllowed(model))
        model.selectProject("proj_a")
        #expect(!VaultApprovalAccess.isAllowed(model))
        let window = RowInteraction.show(VaultApprovalLauncher(model: model).frame(width: 600), size: CGSize(width: 640, height: 200))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil(timeout: .seconds(10)) { !RowInteraction.find(window, identifier: "settings.vault.approvals").isEmpty })
        #expect(RowInteraction.nodes(window).contains { $0.text == VaultApprovalAccess.unavailable })
        await RowInteraction.click(window, try #require(RowInteraction.find(window, identifier: "settings.vault.approvals").first))
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.attachedSheet == nil, "조건이 맞지 않으면 눌리지 않는다")
        #expect(await model.enterHead())
        #expect(await waitUntil(timeout: .seconds(10)) { !RowInteraction.nodes(window).contains { $0.text == VaultApprovalAccess.unavailable } })
        _ = try await openSheet(window, "settings.vault.approvals")
        model.selectProject("proj_a")
        #expect(await waitUntil(timeout: .seconds(10)) { window.attachedSheet == nil }, "조건을 잃으면 창도 닫힌다")
        model.shutdown()
        #expect(!VaultApprovalAccess.isAllowed(model))
    }

    /// 승인 창에서 직원을 고르면 창이 닫힌 뒤 설정 > 금고의 그 직원 보안 화면으로 간다. 채팅과 설정 두 곳에서 같다.
    @Test(arguments: [false, true])
    func choosingAnEmployeeLeavesTheApprovalSheet(fromSettings: Bool) async throws {
        let (model, _, _, cleanup) = try await singleRequestScene()
        defer { model.shutdown(); cleanup() }
        let (defaults, cleanDefaults) = makeDefaults()
        defer { cleanDefaults() }
        let context = navigationFixture(defaults)
        context.vault = model.vault
        context.vaultApprovals = { AnyView(VaultApprovalLauncher(model: model)) }
        model.navigation.context = context
        if fromSettings { model.openVault() }
        let window = RowInteraction.show(TerminalRootView(model: model), size: CGSize(width: 1280, height: 800))
        defer { RowInteraction.close(window) }
        model.navigation.prepareSettings = { [weak window] in window?.attachedSheet == nil }
        let opener = fromSettings ? "settings.vault.approvals" : "chat.vault.pending"
        try #require(await waitUntil(timeout: .seconds(10)) { !RowInteraction.find(window, identifier: opener).isEmpty })
        #expect(RowInteraction.find(window, identifier: "chat.vault.open").isEmpty)
        let sheet = try await openSheet(window, opener)
        #expect(await waitUntil { model.vault.approvalWindow === sheet })
        #expect(model.vault.visible == fromSettings && !model.vault.hasOpenSheet, "승인 창은 금고의 편집 시트로 세지 않는다")

        try await press("이 직원 금고 직접 관리", in: sheet, of: window)
        #expect(await waitUntil(timeout: .seconds(10)) { window.attachedSheet == nil && model.vault.model?.security == true })
        #expect(model.navigation.showingSettings && context.navigation.selected == .vault)
        #expect(model.notice == nil)
        #expect(await waitUntil(timeout: .seconds(10)) { model.vault.visible && model.vault.hostWindow === window })

        // 금고 자체의 편집·확인 시트가 열려 있으면 전처럼 막고 안내한다.
        let editing = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        editing.isReleasedWhenClosed = false
        window.beginSheet(editing, completionHandler: nil)
        try #require(model.vault.hasOpenSheet)
        model.openEmployeeVault("worker")
        #expect(model.notice == "금고에서 진행 중인 편집이나 확인을 마치고 직원을 다시 선택하세요.")
        window.endSheet(editing)
        #expect(await waitUntil { window.attachedSheet == nil })
    }
}

@Suite("카드 입력 허용 찍은 시각과 남은 시간 문구")
struct VaultConsentTimeTextTests {
    @Test func capturedTextIsJustNowThenMinutesAgo() {
        let at = 1_900_000_000
        #expect(VaultApprovalRequest.consentCapturedText(capturedAt: nil, now: at) == nil)
        #expect(VaultApprovalRequest.consentCapturedText(capturedAt: at, now: at) == "화면 찍은 시각: 방금")
        #expect(VaultApprovalRequest.consentCapturedText(capturedAt: at, now: at + 59) == "화면 찍은 시각: 방금")
        // 시계가 어긋나 미래 시각이어도 방금으로 본다.
        #expect(VaultApprovalRequest.consentCapturedText(capturedAt: at + 30, now: at) == "화면 찍은 시각: 방금")
        #expect(VaultApprovalRequest.consentCapturedText(capturedAt: at, now: at + 60) == "화면 찍은 시각: 1분 전")
        #expect(VaultApprovalRequest.consentCapturedText(capturedAt: at, now: at + 599) == "화면 찍은 시각: 9분 전")
        #expect(VaultApprovalRequest.consentCapturedText(capturedAt: at, now: at + 3600) == "화면 찍은 시각: 60분 전")
    }

    @Test func staleWarningAfterTenMinutes() {
        let at = 1_900_000_000
        let warning = "화면이 오래되었습니다. 결제 세션이 끝났을 수 있습니다."
        #expect(VaultApprovalRequest.consentStaleText(capturedAt: nil, now: at + 9999) == nil)
        #expect(VaultApprovalRequest.consentStaleText(capturedAt: at, now: at + 599) == nil)
        #expect(VaultApprovalRequest.consentStaleText(capturedAt: at, now: at + 600) == warning)
        #expect(VaultApprovalRequest.consentStaleText(capturedAt: at, now: at + 3000) == warning)
    }

    @Test func remainingTextUsesMinutes() {
        #expect(VaultApprovalRequest.remainingText(0) == "0초")
        #expect(VaultApprovalRequest.remainingText(59) == "59초")
        #expect(VaultApprovalRequest.remainingText(60) == "1분")
        #expect(VaultApprovalRequest.remainingText(125) == "2분 5초")
        #expect(VaultApprovalRequest.remainingText(599) == "9분 59초")
        #expect(VaultApprovalRequest.remainingText(600) == "10분")
        #expect(VaultApprovalRequest.remainingText(601) == "11분")
        #expect(VaultApprovalRequest.remainingText(3600) == "60분")
    }
}

@MainActor
@Suite("위임 보고 줄의 작업 후 화면")
struct VaultDelegationScreenTests {
    private func link(role: String, screen: String?) -> DelegationLink {
        DelegationLink(id: "dlg_1", role: role, profile: "kite", projectID: "proj_b", topicID: "topic_z",
                       flightCode: "HJ003", title: "결제", screenAttachmentID: screen)
    }

    @Test func screenIsReadFromTheAnswerTopicOnlyForReports() {
        // 사진은 위임 대상 주제가 아니라 그 답의 주제(헤드 주제)에서 읽는다.
        #expect(DelegationLinksView.screenKey(for: link(role: "report", screen: "att_1"), topicID: "topic_head")
                == AttachmentPhotoStore.Key(topicID: "topic_head", attachmentID: "att_1"))
        #expect(DelegationLinksView.screenKey(for: link(role: "sent", screen: "att_1"), topicID: "topic_head") == nil)
        #expect(DelegationLinksView.screenKey(for: link(role: "report", screen: nil), topicID: "topic_head") == nil)
        #expect(DelegationLinksView.screenKey(for: link(role: "report", screen: ""), topicID: "topic_head") == nil)
        #expect(DelegationLinksView.screenKey(for: link(role: "report", screen: "att_1"), topicID: nil) == nil)
    }

    @Test func tileWording() {
        #expect(DelegationScreenTile.title == "작업 후 화면")
        #expect(DelegationScreenTile.failedText == "화면을 불러오지 못했습니다")
        #expect(DelegationScreenTile.label(failed: true) == "작업 후 화면, 화면을 불러오지 못했습니다")
        #expect(DelegationScreenTile.label(failed: false) == "작업 후 화면")
    }
}
