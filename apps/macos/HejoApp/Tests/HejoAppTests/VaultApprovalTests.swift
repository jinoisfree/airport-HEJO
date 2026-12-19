import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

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

    private func pollingScene(link: DroppableStreamServer? = nil) async -> (TerminalModel, MockHejoServer, FakeSigner, VaultWindow, () -> Void) {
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
        var dependencies = TerminalDependencies(connector: connector)
        dependencies.approvalSigner = signer
        let window = VaultWindow()
        let (settings, _, cleanup) = TestDefaults.make("vault-lock")
        let model = TerminalModel(dependencies: dependencies, settingsDefaults: settings, vaultWindow: window)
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
        let now = Int(Date().timeIntervalSince1970)
        let unlocks = Self.unlockRequest(expires: now + 30)
        let locks = Self.lockRequest()
        let harness = await TerminalHarness.make { server in
            server.plugin("POST", "/vault") { request in
                request.json["action"] == .string("approval.pending") ? .ok(locks) : .ok(unlocks)
            }
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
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
        let deadline = Int(Date().timeIntervalSince1970) + 20
        let locks = Self.lockRequest()
        let unlock = Self.unlockRequest(expires: deadline)
        let harness = await TerminalHarness.make { server in
            server.plugin("POST", "/vault") { request in
                request.json["action"] == .string("approval.pending") ? .ok(locks) : .ok(unlock)
            }
        }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let signer = FakeSigner()
        _ = await signer.createKey()
        let state = VaultApprovalState(signer: signer)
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

    @Test(arguments: ["fill", "execute"])
    func paymentCardsDistinguishInputAndExecutionWithoutGrantingEither(operation: String) throws {
        let execute = operation == "execute"
        let fields: [String: Any] = [
            "server": "example.com", "device": "d", "session": "session", "head": "atlas", "profile": "worker",
            "requester": "topic", "topicRef": "t", "deliveryRef": "delivery", "generation": 1, "sourceRef": "source",
            "action": "payment.use", "manager": "local", "id": "payment", "nonce": "n", "expires": 1,
            "origin": "https://example.com", "instrumentRef": "opaque-card", "last4": "1234",
            "operation": operation, "targetDigest": String(repeating: "a", count: 64),
            "pendingRef": execute ? "pending" : "", "payee": execute ? "merchant" : "",
            "product": execute ? "item" : "", "currency": execute ? "KRW" : "", "amountMinor": execute ? "49000" : ""
        ]
        let data = try JSONSerialization.data(withJSONObject: fields)
        let item = VaultApprovalRequest.request(try JSONDecoder().decode(VaultChallengeV2.self, from: data))
        #expect(!item.canApprove)
        #expect(item.title == (execute ? "결제 실행" : "카드 정보 입력"))
        let notice = try #require(item.paymentNotice)
        #expect(notice.contains("https://example.com · 카드 •••• 1234"))
        #expect(!notice.contains("opaque-card"))
        #expect(notice.contains(execute ? "주문 원본" : "결제는 별도 승인"))
        #expect(notice.contains("수취인 merchant\n상품 item\n금액 49,000 KRW") == execute)
        #expect(!notice.contains("pending"))
        if execute {
            var unsafe = fields
            unsafe["currency"] = "UNSUPPORTED"
            let raw = try JSONSerialization.data(withJSONObject: unsafe)
            let blocked = VaultApprovalRequest.request(try JSONDecoder().decode(VaultChallengeV2.self, from: raw))
            let warning = try #require(blocked.paymentNotice)
            #expect(!blocked.canApprove)
            #expect(warning.contains("주문 조건을 표시할 수 없습니다."))
            #expect(!warning.contains("merchant"))
            #expect(!warning.contains("UNSUPPORTED"))
        }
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

        // 금고 창 자체는 대역으로 바꿔 실제 창이나 관리자에 접근하지 않는다.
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
