import Foundation
import HejoCore
import Testing
@testable import HejoApp

private actor SecurityTransport: HTTPTransport {
    private(set) var actions: [String] = []
    private var unlocked = false
    enum Scenario {
        case recovery, lockRejected, unlockFailed, lockMismatch, missing, staleSetting, queryFailure, delayed
        case delayedUnlock, disabledAfterUnlock, partialList, expired, emptyList, delayedList
        case failedRecheck, unauthorized, delayedRecheck
    }
    private let failingManager: VaultManager?
    private let scenario: Scenario
    nonisolated let firstRequest = AsyncStream<Void>.makeStream()
    nonisolated let release = AsyncStream<Void>.makeStream()

    init(_ scenario: Scenario = .recovery, failingManager: VaultManager? = nil) {
        self.scenario = scenario
        self.failingManager = failingManager
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        if request.url?.lastPathComponent == "agents" {
            return HTTPResponse(status: 200, body: Data(#"{"items":[{"profile":"atlas","display_name":"Atlas","role":null,"avatar_version":null}]}"#.utf8))
        }
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let action = try #require(body["action"] as? String)
        let params = try #require(body["params"] as? [String: Any])
        #expect((params["password"] != nil) == (action == "unlock"))
        #expect(body["profile"] as? String == "atlas")
        actions.append(action)
        let json: String
        switch action {
        case "prepare":
            json = #"{"ticket":"sample"}"#
        case "list" where scenario == .expired:
            if actions.filter({ $0 == "list" }).count > 1 { return HTTPResponse(status: 502) }
            json = #"{"items":[{"id":"bw:item","backend":"bitwarden","kind":"login","label":"Example","origin":""}]}"#
        case "sources" where scenario == .expired:
            let valid = actions.filter { $0 == "sources" }.count < 3 && !actions.contains("lock")
            json = #"{"sources":[{"name":"onepassword","enabled":true,"installed":true,"unlocked":true},{"name":"bitwarden","enabled":true,"installed":true,"unlocked":\#(valid)}]}"#
        case "list" where scenario == .partialList:
            json = #"{"items":[{"id":"bw:item","backend":"bitwarden","kind":"login","label":"Example","origin":""}]}"#
        case "list" where scenario == .emptyList || scenario == .delayedList:
            if scenario == .delayedList {
                firstRequest.continuation.finish()
                for await _ in release.stream {}
            }
            json = #"{"items":[]}"#
        case "sources" where scenario == .partialList || scenario == .emptyList || scenario == .delayedList:
            json = #"{"sources":[{"name":"onepassword","enabled":true,"installed":true,"unlocked":true},{"name":"bitwarden","enabled":true,"installed":true,"unlocked":true}]}"#
        case "sources":
            let firstQuery = actions.filter { $0 == "sources" }.count == 1
            if scenario == .disabledAfterUnlock {
                json = #"{"sources":[{"name":"bitwarden","enabled":false,"installed":true,"unlocked":true}]}"#
                break
            }
            if let failingManager {
                if scenario == .failedRecheck && actions.filter({ $0 == "sources" }).count == 2 {
                    return HTTPResponse(status: 502)
                }
                if !firstQuery && scenario == .delayedRecheck {
                    firstRequest.continuation.finish()
                    for await _ in release.stream {}
                }
                let other = failingManager == .onepassword ? "bitwarden" : "onepassword"
                let peerOpen = firstQuery || scenario == .unlockFailed
                json = #"{"sources":[{"name":"\#(failingManager.rawValue)","enabled":true,"installed":true,"unlocked":false},{"name":"\#(other)","enabled":true,"installed":true,"unlocked":\#(peerOpen)}]}"#
                break
            }
            if scenario == .delayed && firstQuery {
                firstRequest.continuation.finish()
                for await _ in release.stream {}
                json = #"{"sources":[{"name":"bitwarden","enabled":true,"installed":true,"unlocked":true}]}"#
                break
            }
            if (scenario == .recovery && firstQuery) || (scenario == .queryFailure && !firstQuery) {
                return HTTPResponse(status: 502)
            }
            if scenario == .missing && !firstQuery {
                json = #"{"sources":[]}"#
                break
            }
            json = #"{"sources":[{"name":"bitwarden","enabled":true,"installed":true,"unlocked":\#(unlocked)}]}"#
        case "unlock":
            if scenario == .delayedUnlock {
                firstRequest.continuation.finish()
                for await _ in release.stream {}
            }
            if scenario == .unauthorized { return HTTPResponse(status: 401) }
            if scenario == .unlockFailed || scenario == .failedRecheck || scenario == .delayedRecheck {
                return HTTPResponse(status: 502)
            }
            unlocked = true
            json = #"{"name":"bitwarden","unlocked":true}"#
        case "lock":
            if scenario == .lockRejected { return HTTPResponse(status: 502) }
            if scenario != .lockMismatch { unlocked = false }
            json = #"{"locked":true}"#
        case "source.set":
            json = #"{"name":"bitwarden","enabled":false}"#
        default:
            throw URLError(.unsupportedURL)
        }
        return HTTPResponse(status: 200, body: Data(json.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}

private actor LockAllTransport: HTTPTransport {
    private(set) var locks: [String] = []
    func send(_ request: URLRequest) async throws -> HTTPResponse {
        if request.url?.lastPathComponent == "agents" {
            return HTTPResponse(status: 200, body: Data(#"{"items":[{"profile":"atlas","display_name":"Atlas"},{"profile":"nova","display_name":"Nova"}]}"#.utf8))
        }
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let profile = try #require(body["profile"] as? String)
        let json: String
        switch body["action"] as? String {
        case "prepare": json = #"{"ticket":"sample"}"#
        case "lock":
            let params = try #require(body["params"] as? [String: String])
            let manager = try #require(params["name"])
            locks.append(profile + "/" + manager)
            if profile == "atlas", manager == "onepassword" { return HTTPResponse(status: 502) }
            json = #"{"locked":true}"#
        case "sources":
            json = #"{"sources":[{"name":"onepassword","enabled":true,"installed":true,"unlocked":false},{"name":"bitwarden","enabled":true,"installed":true,"unlocked":\#(profile == "nova")}]}"#
        default: throw URLError(.unsupportedURL)
        }
        return HTTPResponse(status: 200, body: Data(json.utf8))
    }
    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}

@MainActor struct VaultSecurityTests {
    @Test func lockAllRequiresAcknowledgementAndRecheckPerManager() async {
        let server = LockAllTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        await model.loadAgents()
        let batch = VaultLockAll(profiles: model.agents.map(\.profile))
        await batch.run(model)
        await batch.run(model)
        #expect(await server.locks == ["atlas/onepassword", "atlas/bitwarden", "nova/onepassword", "nova/bitwarden"])
        #expect(batch.results["atlas"] == "1Password · 잠금 확인 실패   Bitwarden · 잠김 확인")
        #expect(batch.results["nova"] == "1Password · 잠김 확인   Bitwarden · 잠금 확인 실패")
        #expect(!model.isChangingSecurity("atlas") && !model.isChangingSecurity("nova"))
        let missing = VaultSource(name: "onepassword", enabled: true, installed: false, unlocked: false)
        #expect(!VaultSecurityChange.lock(.onepassword).confirmed(by: [missing]))
    }

    @Test func protectedInputEndsOnCancellationOrConsumption() {
        var input = VaultUnlockInput()
        input.password = "  "
        #expect(input.consume() == nil)
        input.password = " sample "
        input.discard()
        #expect(input.password.isEmpty)
        #expect(input.consume() == nil)
        var submitted = VaultUnlockInput()
        submitted.password = " sample "
        #expect(submitted.consume() == " sample ")
        #expect(submitted.password.isEmpty)
        #expect(submitted.consume() == nil)
    }

    @Test func consentAndCancellationKeepEmptyResponseDistinctFromNoLookup() async throws {
        for scenario in [SecurityTransport.Scenario.emptyList, .delayedList] {
            let server = SecurityTransport(scenario)
            let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                      credential: .sessionCookie("sample"), transport: server)
            let model = VaultCoordinator(client: client, head: nil)
            let state = VaultSecurityState()
            await model.loadAgents()
            model.profile = "atlas"
            model.security = true
            await state.run(model, profile: "atlas", recheck: .bitwarden)
            let dismissed = try #require(model.requestList(for: "atlas"))
            model.dismissList(dismissed)
            #expect(!model.confirmList(dismissed))
            #expect(state.employeeListSummary(model: model, profile: "atlas") == "atlas · 목록 미조회")
            let ticket = try #require(model.requestList(for: "atlas"))
            #expect(await server.actions == ["prepare", "sources"])
            #expect(model.confirmList(ticket))
            #expect(state.employeeListSummary(model: model, profile: "atlas") == "atlas · 목록 조회 중")
            if scenario == .delayedList {
                for await _ in server.firstRequest.stream {}
                model.cancel("atlas")
                server.release.continuation.finish()
                #expect(state.employeeListSummary(model: model, profile: "atlas") == "atlas · 목록 미조회")
                #expect(state.listSummary(for: .bitwarden, model: model, profile: "atlas") == nil)
            } else {
                for _ in 0..<200 where !model.loading.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
                #expect(state.employeeListSummary(model: model, profile: "atlas") == "atlas · 빈 목록 응답 (0건)")
                for manager in VaultManager.allCases {
                    #expect(state.listSummary(for: manager, model: model, profile: "atlas")?.contains("0건") == true)
                }
                await state.run(model, profile: "atlas", recheck: .bitwarden)
                #expect(state.employeeListSummary(model: model, profile: "atlas") == "atlas · 목록 미조회")
            }
            #expect(await server.actions.filter { $0 == "list" }.count == 1)
        }
    }

    @Test func ownerRecheckDropsOldListAndKeepsPeerStatus() async {
        let server = SecurityTransport(.expired)
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        let state = VaultSecurityState()
        await model.loadAgents()
        model.profile = "atlas"
        await state.run(model, profile: "atlas")
        model.loadConfirmed("atlas")
        for _ in 0..<200 where !model.loading.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(state.listSummary(for: .bitwarden, model: model, profile: "atlas") == "최근 조회 1건")
        await state.run(model, profile: "atlas", recheck: .bitwarden)
        #expect(model.items["atlas"] == nil)
        #expect(state.recheckSummary(for: .bitwarden, model: model, profile: "atlas")?.contains("잠금 해제됨") == true)
        #expect(state.recheckSummary(for: .onepassword, model: model, profile: "atlas") == nil)
        model.loadConfirmed("atlas")
        for _ in 0..<200 where !model.loading.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(state.listSummary(for: .bitwarden, model: model, profile: "atlas")?.contains("조회 실패") == true)
        #expect(state.employeeListSummary(model: model, profile: "atlas")?.contains("atlas · 목록 조회 실패") == true)
        #expect(state.recheckSummary(for: .bitwarden, model: model, profile: "atlas") == nil)
        await state.run(model, profile: "atlas", recheck: .bitwarden)
        let status = state.recheckSummary(for: .bitwarden, model: model, profile: "atlas")
        #expect(status?.contains("잠금 해제됨 → 잠김") == true)
        #expect(status?.contains("계정 인증 미확인") == true)
        #expect(state.listSummary(for: .bitwarden, model: model, profile: "atlas") == nil)
        #expect(VaultManager.onepassword.status(in: state.sources) == .unlocked)
        model.requestSecurity(for: "nova")
        model.profile = "atlas"
        #expect(state.recheckSummary(for: .bitwarden, model: model, profile: "atlas") == nil)
        #expect(await server.actions.filter { $0 != "prepare" } == ["sources", "list", "sources", "list", "sources"])
    }

    @Test func lockingOneManagerClearsRecheckAndPreservesPeer() async {
        let server = SecurityTransport(.expired)
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        let state = VaultSecurityState()
        model.profile = "atlas"
        await state.run(model, profile: "atlas", recheck: .bitwarden)
        await state.run(model, profile: "atlas", change: .lock(.bitwarden))
        #expect(state.recheckSummary(for: .bitwarden, model: model, profile: "atlas") == nil)
        #expect(VaultManager.bitwarden.status(in: state.sources) == .locked)
        #expect(VaultManager.onepassword.status(in: state.sources) == .unlocked)
    }

    @Test func partialListDoesNotConfirmBothManagersOrRetry() async {
        let server = SecurityTransport(.partialList)
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        let state = VaultSecurityState()
        await model.loadAgents()
        model.profile = "atlas"
        await state.run(model, profile: "atlas")
        #expect(state.listSummary(for: .bitwarden, model: model, profile: "atlas") == nil)
        model.loadConfirmed("atlas")
        for _ in 0..<200 where !model.loading.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        await state.run(model, profile: "atlas")
        #expect(state.listSummary(for: .onepassword, model: model, profile: "atlas")?.contains("조회에 실패") == true)
        #expect(state.employeeListSummary(model: model, profile: "atlas") == "atlas · 목록 수신 1건")
        #expect(state.listSummary(for: .bitwarden, model: model, profile: "atlas") == "최근 조회 1건")
        model.profile = "nova"
        #expect(state.employeeListSummary(model: model, profile: "atlas") == nil)
        #expect(state.employeeListSummary(model: model, profile: "nova") == nil)
        #expect(state.listSummary(for: .bitwarden, model: model, profile: "atlas") == nil)
        #expect(state.listSummary(for: .bitwarden, model: model, profile: "nova") == nil)
        #expect(await server.actions == ["prepare", "sources", "prepare", "list", "prepare", "sources"])
    }

    @Test func openingAnotherEmployeeDiscardsOutstandingChangeEvenAfterReturn() async {
        let server = SecurityTransport(.delayedUnlock)
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        let state = VaultSecurityState()
        model.profile = "atlas"
        let old = Task {
            await state.run(model, profile: "atlas", change: .unlock(.bitwarden), password: "sample")
        }
        for await _ in server.firstRequest.stream {}
        model.requestSecurity(for: "nova")
        model.profile = "atlas"
        server.release.continuation.finish()
        await old.value
        #expect(await server.actions == ["prepare", "unlock"])
        #expect(state.sources.isEmpty && state.errorMessage == nil)
        #expect(!state.busy && !model.isChangingSecurity("atlas"))
    }

    @Test func unlockAcknowledgementRequiresIndependentStatusCheck() async {
        for scenario in [SecurityTransport.Scenario.disabledAfterUnlock, .queryFailure] {
            let server = SecurityTransport(scenario)
            let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                      credential: .sessionCookie("sample"), transport: server)
            let model = VaultCoordinator(client: client, head: nil)
            let state = VaultSecurityState()
            model.profile = "atlas"
            await state.run(model, profile: "atlas")
            await state.run(model, profile: "atlas", change: .unlock(.bitwarden), password: "sample")
            #expect(await server.actions == ["prepare", "sources", "prepare", "unlock", "prepare", "sources"])
            if scenario == .disabledAfterUnlock {
                #expect(VaultManager.bitwarden.diagnostics(in: state.sources) == "CLI 설치됨 · 사용 안 함 · 잠금 해제됨")
                #expect(state.errorMessage?.contains("사용 켜기") == true)
            } else {
                #expect(state.sources.isEmpty)
                #expect(state.errorMessage?.contains("상태 조회에 실패") == true)
            }
        }
    }

    @Test func failedChangeAndFailedRecheckKeepOnlyHistoricalStatus() async {
        for manager in VaultManager.allCases {
            let other: VaultManager = manager == .onepassword ? .bitwarden : .onepassword
            let server = SecurityTransport(.failedRecheck, failingManager: manager)
            let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                      credential: .sessionCookie("sample"), transport: server)
            let model = VaultCoordinator(client: client, head: nil)
            model.profile = "atlas"
            let state = VaultSecurityState()
            await state.run(model, profile: "atlas")
            #expect(manager.status(in: state.sources) == .locked)
            #expect(other.status(in: state.sources) == .unlocked)
            await state.run(model, profile: "atlas", change: .unlock(manager), password: "private-input")
            #expect(state.sources.isEmpty)
            #expect(state.previousStatus(for: manager) == nil)
            #expect(state.previousStatus(for: other) == .unlocked)
            #expect(state.errorMessage?.contains("private-input") == false)
            #expect(state.errorMessage?.contains("상태 조회에 실패") == true)
            await state.run(model, profile: "atlas")
            #expect(state.previousStatus(for: other) == nil)
            #expect(other.status(in: state.sources) == .locked)
            #expect(state.errorMessage == nil)
            #expect(await server.actions.filter { $0 != "prepare" } == ["sources", "unlock", "sources", "sources"])
        }
    }

    @Test func expiredAppSessionStopsFailureRecovery() async {
        let server = SecurityTransport(.unauthorized)
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        model.profile = "atlas"
        let state = VaultSecurityState()
        await state.run(model, profile: "atlas", change: .unlock(.bitwarden), password: "sample")
        #expect(model.profile == nil)
        #expect(state.sources.isEmpty && state.errorMessage == nil)
        #expect(await server.actions == ["prepare", "unlock"])
    }

    @Test func lateFailureRecoveryAfterHeadLockIsDiscarded() async {
        let server = SecurityTransport(.delayedRecheck, failingManager: .bitwarden)
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        model.profile = "atlas"
        let state = VaultSecurityState()
        await state.run(model, profile: "atlas")
        let request = Task {
            await state.run(model, profile: "atlas", change: .unlock(.bitwarden), password: "sample")
        }
        for await _ in server.firstRequest.stream {}
        model.headLockChanged("atlas")
        server.release.continuation.finish()
        await request.value
        #expect(state.sources.isEmpty && state.errorMessage == nil)
        #expect(state.previousStatus(for: .onepassword) == nil)
        #expect(!model.isChangingSecurity("atlas"))
        #expect(await server.actions == ["prepare", "sources", "prepare", "unlock", "prepare", "sources"])
    }

    @Test func testLateResponseAfterReturningToProfile() async {
        let server = SecurityTransport(.delayed)
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("hermes_session_at=sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        let state = VaultSecurityState()
        model.profile = "atlas"
        let old = Task { await state.run(model, profile: "atlas") }
        for await _ in server.firstRequest.stream {}
        model.profile = "nova"
        state.discard()
        model.profile = "atlas"
        await state.run(model, profile: "atlas")
        server.release.continuation.finish()
        await old.value
        #expect(state.sources.first?.unlocked == false)
        #expect(state.errorMessage == nil)
    }

    @Test func uncertainUnlockDoesNotRetryOrBlamePassword() async {
        for manager in VaultManager.allCases {
            let other: VaultManager = manager == .onepassword ? .bitwarden : .onepassword
            let server = SecurityTransport(.unlockFailed, failingManager: manager)
            let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                      credential: .sessionCookie("sample"), transport: server)
            let model = VaultCoordinator(client: client, head: nil)
            model.profile = "atlas"
            let state = VaultSecurityState()
            await state.run(model, profile: "atlas", change: .unlock(manager), password: "sample")
            #expect(await server.actions == ["prepare", "unlock", "prepare", "sources"])
            #expect(state.errorMessage?.contains(manager.title) == true)
            #expect(state.errorMessage?.contains("실행 경로") == true)
            #expect(state.errorMessage?.contains("sample") == false)
            #expect(manager.status(in: state.sources) == .locked)
            #expect(other.status(in: state.sources) == .unlocked)
        }
    }

    @Test func ownerCheckUsesOnlyTheSelectedEmployeeAndManager() {
        let op = VaultManager.onepassword.ownerCheck(profile: "atlas")
        #expect(op?.command == "python3 -I scripts/vault/managers/check_manager.py atlas onepassword")
        #expect(op?.verify == "python3 -I scripts/vault/managers/check_manager.py atlas onepassword --verify-owner")
        #expect(op?.environment.contains("OP_CONFIG_DIR은 $HERMES_HOME/onepassword") == true)
        let bw = VaultManager.bitwarden.ownerCheck(profile: "nova-2")
        #expect(bw?.command == "python3 -I scripts/vault/managers/check_manager.py nova-2 bitwarden")
        #expect(bw?.verify == "python3 -I scripts/vault/managers/check_manager.py nova-2 bitwarden --verify-owner")
        #expect(bw?.environment.contains("profiles/nova-2") == true)
        #expect(bw?.environment.contains("BITWARDENCLI_APPDATA_DIR은 $HERMES_HOME/bitwarden") == true)
        for name in ["", "-x", "../atlas", "atlas\n", "atlas nova", "$(id)", "atlas;id",
                     "K", String(repeating: "a", count: 65)] {
            #expect(VaultManager.bitwarden.ownerCheck(profile: name) == nil)
        }
    }

    @Test func accountCheckIsSeparateFromEmployeeUnlock() {
        for manager in VaultManager.allCases {
            let text = manager.accountGuidance
            #expect(text.contains("인증 미확인"))
            #expect(text.contains(manager.title))
            #expect(text.contains("직접 인증"))
            #expect(text.contains("로컬 터미널"))
            #expect(text.contains(manager == .onepassword ? "user_uuid" : "userId"))
            #expect(text.contains(manager == .onepassword ? "op whoami" : "bw status"))
        }
    }

    @Test func testManagerDiagnostics() {
        for manager in [VaultManager.onepassword, .bitwarden] {
            func source(_ installed: Bool, _ enabled: Bool, _ unlocked: Bool) -> VaultSource {
                VaultSource(name: manager.rawValue, enabled: enabled, installed: installed, unlocked: unlocked)
            }
            let open = source(true, true, true)
            #expect(manager.status(in: []) == .unknown)
            #expect(manager.status(in: [open, open]) == .unknown)
            #expect(manager.status(in: [source(false, true, false)]) == .missing)
            #expect(manager.status(in: [source(true, false, true)]) == .disabled)
            #expect(manager.status(in: [source(true, true, false)]) == .locked)
            #expect(manager.status(in: [open]) == .unlocked)
            #expect(manager.guidance(for: .missing).contains(manager.title))
            #expect(manager.guidance(for: .disabled).contains("사용 켜기"))
            #expect(manager.guidance(for: .locked).contains("로그인"))
            #expect(manager.guidance(for: .unlocked).contains("동의"))
            #expect(manager.guidance(for: .unknown).contains("다시 확인"))
        }
    }

    @Test func testUnconfirmedChangesAndRechecks() async {
        for scenario in [SecurityTransport.Scenario.lockRejected, .lockMismatch, .missing, .staleSetting, .queryFailure] {
            let server = SecurityTransport(scenario)
            let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                      credential: .sessionCookie("hermes_session_at=sample"), transport: server)
            let model = VaultCoordinator(client: client, head: nil)
            model.profile = "atlas"
            let state = VaultSecurityState()
            await state.run(model, profile: "atlas", change: .unlock(.bitwarden), password: "sample")
            #expect(state.sources.first?.unlocked == true)
            model.favorites.insert("example")
            switch scenario {
            case .staleSetting:
                await state.run(model, profile: "atlas", change: .configure(.bitwarden, false))
                #expect(state.sources.first?.enabled == true)
            case .queryFailure:
                await state.run(model, profile: "atlas")
                #expect(state.sources.isEmpty)
            default:
                await state.run(model, profile: "atlas", change: .lock(.bitwarden))
                if scenario == .lockMismatch || scenario == .lockRejected {
                    #expect(state.sources.first?.unlocked == true)
                } else {
                    #expect(state.sources.isEmpty)
                }
            }
            #expect(state.errorMessage != nil)
            #expect(model.favorites.isEmpty)
            #expect(!model.isChangingSecurity("atlas"))
            let actions = await server.actions
            #expect(!actions.contains("list"))
            state.discard()
            #expect(state.sources.isEmpty)
            #expect(state.errorMessage == nil)
        }
    }

    @Test func testProfileUnlockWarning() {
        for manager in [VaultManager.onepassword, .bitwarden] {
            let warning = manager.unlockWarning(profile: "atlas")
            #expect(warning.contains("atlas"))
            #expect(warning.contains("다른 세션"))
            #expect(warning.contains("browser_vault"))
            #expect(warning.contains("HEJO 승인 없이"))
            #expect(warning.contains("업무가 끝나거나 연결이 끊겨도"))
            #expect(warning.contains("자동으로 다시 잠그지 않습니다"))
            #expect(warning.contains("관리자의 만료 정책"))
            #expect(VaultSecurityChange.unlock(manager).needsPassword)
        }
    }

    @Test func testRecoveryRecheck() async {
        let server = SecurityTransport()
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("hermes_session_at=sample"), transport: server)
        let model = VaultCoordinator(client: client, head: nil)
        model.profile = "atlas"
        let state = VaultSecurityState()
        await state.run(model, profile: "atlas")
        #expect(state.sources.isEmpty)
        #expect(state.errorMessage != nil)
        await state.run(model, profile: "atlas")
        #expect(state.errorMessage == nil)
        #expect(state.sources.first?.unlocked == false)
        #expect(await server.actions == ["prepare", "sources", "prepare", "sources"])

        await state.run(model, profile: "atlas", change: .unlock(.bitwarden), password: "sample")
        #expect(state.sources.first?.unlocked == true)
        model.favorites.insert("example")
        await state.run(model, profile: "atlas", change: .lock(.bitwarden))
        #expect(model.favorites.isEmpty)
        #expect(state.sources.first?.unlocked == false)
        model.profile = "nova"
        await state.run(model, profile: "atlas", change: .unlock(.bitwarden), password: "sample")
        #expect(await server.actions.filter { $0 != "prepare" } ==
            ["sources", "sources", "unlock", "sources", "lock", "sources"])
    }
}
