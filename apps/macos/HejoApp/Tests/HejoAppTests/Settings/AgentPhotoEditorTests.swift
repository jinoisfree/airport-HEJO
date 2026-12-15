import AppKit
import HejoCore
import Testing
@testable import HejoApp

@MainActor
private final class PhotoTestKeys: AgentPhotoKeys {
    var items = [String: Data]()
    var denyRead = false
    var denyInsert = false

    func read(account: String) async throws -> Data? {
        if denyRead { throw PhotoFailure.keychain }
        return items[account]
    }

    func insert(_ key: Data, account: String) async throws {
        guard !denyInsert, items[account] == nil else { throw PhotoFailure.keychain }
        items[account] = key
    }
}

@MainActor
private final class PhotoTestServer: AgentPhotoService {
    nonisolated let studioServerID = "one"
    var items = [Data: Data]()
    var reads = 0
    var offline = false
    /// 지정하면 저장·삭제·읽기가 이 오류를 던진다.
    var error: (any Error)?
    var beforeReply: (() -> Void)?

    func readAgentPhoto(profile: String, access: Data) async throws -> Data? {
        reads += 1
        beforeReply?()
        if let error { throw error }
        return items[access]
    }

    func putAgentPhoto(profile: String, access: Data, sealed: Data) async throws {
        if offline { throw URLError(.timedOut) }
        if let error { throw error }
        items[access] = sealed
    }

    func deleteAgentPhoto(profile: String, access: Data) async throws {
        if offline { throw URLError(.timedOut) }
        if let error { throw error }
        items[access] = nil
    }
}

@MainActor
struct AgentPhotoEditorTests {
    private let server = PhotoTestServer()
    private let keys = PhotoTestKeys()
    private let session = AgentPhotoSession()

    private func run(_ action: AgentPhotoSession.Action, device: PhotoTestKeys? = nil) async {
        await session.run(action, profile: "atlas", keys: device ?? keys, service: { server }, current: { true })
    }

    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try AgentPhotoCryptoTests.fixture().write(to: url)
        return url
    }

    @Test func openAvatarsFollowOnlySuccessfulWritesInTheirScope() async throws {
        let store = AgentPhotoStore(keys: keys)
        let scope = AgentPhotoScope(serverID: "one", profile: "atlas")
        let general = store.session(for: scope)
        let finance = store.session(for: scope)
        let elsewhere = store.session(for: AgentPhotoScope(serverID: "two", profile: "atlas"))
        let colleague = store.session(for: AgentPhotoScope(serverID: "one", profile: "nova"))
        let device = AgentPhotoStore(keys: PhotoTestKeys())
        let remote = device.session(for: scope)
        let url = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        func edit(_ action: AgentPhotoSession.Action) async {
            await store.edit(action, session: session, profile: "atlas", service: { server }, current: { true })
        }
        await edit(.save(url))
        let original = try #require(general.preview)
        #expect(finance.preview === original)
        await remote.loadAvatar(profile: "atlas", keys: device.keys, client: server)
        #expect(remote.preview == nil && elsewhere.preview == nil && colleague.preview == nil)
        let fresh = AgentPhotoStore(keys: keys)
        let reopened = fresh.session(for: scope)
        await reopened.loadAvatar(profile: "atlas", keys: keys, client: server)
        await fresh.session(for: scope).loadAvatar(profile: "atlas", keys: keys, client: server)
        #expect(reopened.preview != nil && server.reads == 1)
        server.offline = true
        await edit(.remove)
        #expect(general.preview === original)
        server.offline = false
        await edit(.save(url))
        #expect(finance.preview != nil && finance.preview !== original)
        await edit(.remove)
        #expect(general.preview == nil && finance.preview == nil)
    }

    @Test func restartReplacementAndIndependentDevices() async throws {
        let url = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        await run(.save(url))
        try #require(session.preview != nil)
        let stored = server.items
        let root = try #require(keys.items.values.first)
        #expect(root.count == 32)
        #expect(stored[root] == nil)
        let reopened = AgentPhotoSession()
        await reopened.run(.load, profile: "atlas", keys: keys, service: { server }, current: { true })
        #expect(reopened.preview != nil)
        #expect(server.reads == 1)
        await run(.save(url))
        #expect(server.items.count == 1)
        #expect(server.items != stored)
        let replaced = server.items
        let other = PhotoTestKeys()
        await run(.load, device: other)
        #expect(session.preview == nil)
        #expect(server.reads == 1)
        await run(.save(url), device: other)
        #expect(server.items.count == 2)
        await run(.remove, device: other)
        #expect(session.preview == nil)
        #expect(server.items == replaced)
        keys.items.removeAll()
        await run(.load)
        #expect(server.reads == 1)
        await run(.save(url))
        #expect(server.items.count == 2)
    }

    @Test func failureAndCancelNeverReplacePreview() async throws {
        let url = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        keys.denyInsert = true
        await run(.save(url))
        #expect(session.failure == .keychain)
        #expect(server.items.isEmpty)
        keys.denyInsert = false
        await run(.save(url))
        let original = try #require(session.preview)
        let stored = server.items
        await run(.save(nil))
        #expect(session.failure == nil)
        #expect(session.preview === original)
        server.offline = true
        await run(.save(url))
        #expect(session.failure == .connection)
        #expect(session.preview === original)
        await run(.remove)
        #expect(session.failure == .connection)
        #expect(session.preview === original)
        try Data([1]).write(to: url)
        await run(.save(url))
        #expect(session.failure == .image)
        #expect(session.preview === original)
        #expect(server.items == stored)
        keys.denyRead = true
        await run(.load)
        #expect(session.failure == .keychain)
        #expect(server.reads == 0)
    }

    @Test func lateRepliesAndTampering() async throws {
        let url = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        await run(.save(url))
        var selected = true
        server.beforeReply = { selected = false }
        await session.run(.load, profile: "atlas", keys: keys, service: { server }, current: { selected })
        #expect(!selected)
        #expect(session.preview == nil)
        var connected = true
        server.beforeReply = { connected = false }
        await session.run(.load, profile: "atlas", keys: keys,
                          service: { connected ? server : nil }, current: { true })
        #expect(session.preview == nil)
        #expect(session.failure == .connection)
        server.beforeReply = nil
        let access = try #require(server.items.keys.first)
        var damaged = try #require(server.items[access])
        damaged[12] ^= 1
        server.items[access] = damaged
        await run(.load)
        #expect(session.failure == .integrity)
        #expect(session.preview == nil)
    }

    @Test func errorsMapToOneFailureKind() {
        let none = ServerMessage()
        let cases: [(any Error, PhotoFailure)] = [
            (HejoError.http(status: 404, none), .unsupported),
            (HejoError.http(status: 404, ServerMessage(message: "Not Found")), .unsupported),
            (HejoError.http(status: 405, ServerMessage(message: "Method Not Allowed")), .unsupported),
            (HejoError.notFound(.profile, ServerMessage(code: "profile_not_found", message: "m")), .missingAgent),
            (HejoError.invalidValue(ServerMessage(code: "invalid_value")), .input),
            (HejoError.invalidRequest(ServerMessage(code: "invalid_request")), .input),
            (HejoError.internalError(ServerMessage(code: "internal_error")), .server),
            (HejoError.hermesUnavailable(ServerMessage(code: "hermes_unavailable")), .server),
            (HejoError.decoding("m"), .server),
            (HejoError.unauthorized(none), .auth),
            (HejoError.forbidden(none), .auth),
            (HejoError.http(status: 500, none), .server),
            (HejoError.http(status: 404, ServerMessage(code: "future_not_found", message: "m")), .server),
            (HejoError.connectionFailed(.timeout), .connection),
            (HejoError.connectionFailed(.refused), .connection),
            (URLError(.timedOut), .connection),
            (PhotoFailure.keychain, .keychain),
            (PhotoFailure.image, .image),
            (PhotoFailure.integrity, .integrity),
        ]
        for (error, kind) in cases {
            #expect(PhotoFailure(error) == kind)
        }
        #expect(PhotoFailure.allBlocking == [.keychain, .connection])
    }

    @Test func onlyConnectionAndKeychainFailuresBlockAdding() async throws {
        let url = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        server.error = HejoError.http(status: 404, ServerMessage(message: "Not Found"))
        await run(.save(url))
        #expect(session.failure == .unsupported)
        #expect(session.failure?.blocksAdding == false)
        #expect(server.items.isEmpty)
        let reasons: [(any Error, PhotoFailure)] = [
            (HejoError.invalidValue(ServerMessage(code: "invalid_value")), .input),
            (HejoError.notFound(.profile, ServerMessage(code: "profile_not_found")), .missingAgent),
            (HejoError.internalError(ServerMessage(code: "internal_error")), .server),
            (HejoError.forbidden(ServerMessage(code: "forbidden")), .auth),
        ]
        for (error, kind) in reasons {
            server.error = error
            await run(.save(url))
            #expect(session.failure == kind)
            #expect(session.failure?.blocksAdding == false)
        }
        // 401(로그인 만료)로 저장이 실패하면 로그인 안내를 보이고 "사진 추가"는 켜 둔다.
        server.error = HejoError.unauthorized(ServerMessage())
        await run(.save(url))
        #expect(session.failure == .auth)
        #expect(session.failure?.blocksAdding == false)
        #expect(server.items.isEmpty)
        server.error = nil
        await run(.save(url))
        #expect(session.failure == nil)
        #expect(session.preview != nil)
        #expect(server.items.count == 1)
        server.offline = true
        await run(.save(url))
        #expect(session.failure == .connection)
        #expect(session.failure?.blocksAdding == true)
        server.offline = false
        let denied = PhotoTestKeys()
        denied.denyInsert = true
        await run(.save(url), device: denied)
        #expect(session.failure == .keychain)
        #expect(session.failure?.blocksAdding == true)
    }

    @Test func screensShowUnsupportedNoticeOnlyForCodelessNotFound() {
        let notice = "서버가 이 기능을 아직 지원하지 않아요(HTTP 404). 서버의 Hermes와 hejo_app 플러그인을 최신으로 업데이트해 주세요."
        let old = "HTTP 500: 오류"
        let missing = HejoError.http(status: 404, ServerMessage())
        let broken = HejoError.http(status: 500, ServerMessage())
        #expect(PluginSettingsAPI.map(missing) == .failed(message: notice))
        #expect(PluginSettingsAPI.map(broken) == .failed(message: old))
        #expect(TerminalErrorText.text(missing) == notice)
        #expect(TerminalErrorText.text(broken) == old)
        #expect(AppUpdater.message(for: missing) == notice)
        #expect(AppUpdater.message(for: broken) == old)
    }
}

private extension PhotoFailure {
    static let every: [PhotoFailure] = [.keychain, .image, .integrity, .connection, .unsupported, .missingAgent, .input, .auth, .server]
    static var allBlocking: [PhotoFailure] { every.filter(\.blocksAdding) }
}
