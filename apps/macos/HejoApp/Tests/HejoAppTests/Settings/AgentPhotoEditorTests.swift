import AppKit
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
    var beforeReply: (() -> Void)?

    func readAgentPhoto(profile: String, access: Data) async throws -> Data? {
        reads += 1
        beforeReply?()
        return items[access]
    }

    func putAgentPhoto(profile: String, access: Data, sealed: Data) async throws {
        if offline { throw URLError(.timedOut) }
        items[access] = sealed
    }

    func deleteAgentPhoto(profile: String, access: Data) async throws {
        if offline { throw URLError(.timedOut) }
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
}
