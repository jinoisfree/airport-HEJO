import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor private final class VirtualPolicyStore: DevicePolicyStore {
    var items: [String: Data] = [:]
    var writes = 0
    var failRead = false
    var failWrite = false

    func read(account: String) throws -> Data? {
        if failRead { throw CocoaError(.fileReadNoPermission) }
        return items[account]
    }

    func write(_ data: Data, account: String) throws {
        if failWrite { throw CocoaError(.fileWriteNoPermission) }
        writes += 1
        items[account] = data
    }
}

@MainActor struct DeviceAccessPolicyTests {
    private func item(_ id: String, profile: String = "a", topic: String = "t", delivery: String = "d",
                      op: String = "read", payload: [String: String] = ["path": "folder/file"],
                      location: String = "local") -> DeviceRequest {
        DeviceRequest(id: id, profile: profile, topicID: topic, deliveryID: delivery,
                      op: op, payload: payload, expiresAt: 60, location: location)
    }

    private func policy(_ store: VirtualPolicyStore = VirtualPolicyStore()) -> DeviceAccessPolicy {
        let access = DeviceAccessPolicy(server: "example.com", store: store, now: { 1 })
        access.setEnabled(true, profile: "a")
        return access
    }

    @Test func settingsWriteOnlyThroughPolicy() {
        let store = VirtualPolicyStore()
        let access = DeviceAccessPolicy(server: "example.com", store: store, now: { 1 })
        let model = DeviceActivityModel()
        model.connect(access)
        #expect(model.profiles.isEmpty)
        #expect(!access.allows(item("off")))
        #expect(!access.authorize(item("off"), decision: .once))
        #expect(store.writes == 0)
        model.setEnabled(true, profile: "a")
        #expect(model.profiles == ["a"])
        #expect(store.writes == 1)
        #expect(!access.allows(item("1")))
        #expect(access.authorize(item("1"), decision: .employee))
        #expect(access.grantCount("a") == 1)
        #expect(access.allows(item("2")))
        model.revoke("a")
        #expect(access.grantCount("a") == 0)
        #expect(store.writes == 3)
        #expect(model.profiles == ["a"])
        #expect(!access.authorize(item("2"), decision: .once))
        #expect(!access.allows(item("3")))
        #expect(access.authorize(item("3"), decision: .employee))
        model.setEnabled(false, profile: "a")
        #expect(model.profiles.isEmpty)
        model.setEnabled(true, profile: "a")
        #expect(!access.allows(item("4")))
    }

    @Test func oneUseBindsOriginalAndChecksDeadline() {
        var time = 1.0
        let access = DeviceAccessPolicy(server: "example.com", store: VirtualPolicyStore(), now: { time })
        access.setEnabled(true, profile: "a")
        #expect(!access.allows(item("1")))
        #expect(!access.authorize(item("1", payload: ["path": "other"]), decision: .once))
        #expect(!access.authorize(item("1"), decision: .once))
        #expect(!access.allows(item("2")))
        #expect(access.authorize(item("2"), decision: .once))
        #expect(!access.allows(item("2")))
        #expect(!access.authorize(item("2"), decision: .once))
        #expect(!access.allows(item("3")))
        time = 60
        #expect(!access.authorize(item("3"), decision: .once))
    }

    @Test func sessionOnlyCoversSameDeliveryAndAction() {
        let access = policy()
        #expect(!access.allows(item("1")))
        #expect(access.authorize(item("1"), decision: .session))
        #expect(access.allows(item("2")))
        #expect(!access.allows(item("3", delivery: "other")))
        #expect(!access.allows(item("4", payload: ["path": "folder/sibling"])))
        access.endSession()
        #expect(!access.authorize(item("2"), decision: .once))
        #expect(!access.allows(item("5")))
    }

    @Test func folderIsReadOnlyAndBounded() {
        let access = policy()
        #expect(!access.allows(item("1")))
        #expect(access.authorize(item("1"), decision: .folder))
        #expect(access.allows(item("2", payload: ["path": "folder/another"])))
        for path in ["folder2/file", "folder/sub/file", "folder/../file", "/folder/file"] {
            #expect(!access.allows(item(path, payload: ["path": path])))
        }
        let write = item("3", op: "write", payload: ["path": "folder/file", "text": "sample"])
        #expect(!access.allows(write))
        #expect(!access.authorize(write, decision: .folder))
    }

    @Test(arguments: [DeviceDecision.topic, .employee])
    func persistenceIsScopedAndOmitsContent(scope: DeviceDecision) throws {
        let store = VirtualPolicyStore()
        let access = policy(store)
        let payload = ["path": "sample-file", "text": "sample-text"]
        let first = item("1", op: "write", payload: payload)
        #expect(!access.allows(first))
        #expect(access.authorize(first, decision: scope))
        let bytes = try #require(store.items.values.first)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("sample-"))
        let restarted = DeviceAccessPolicy(server: "example.com", store: store, now: { 1 })
        #expect(restarted.allows(item("2", delivery: "other", op: "write", payload: payload)))
        let other = item("3", topic: "other", op: "write", payload: payload)
        #expect(restarted.allows(other) == (scope == .employee))
        restarted.setEnabled(true, profile: "b")
        #expect(!restarted.allows(item("4", profile: "b", op: "write", payload: payload)))
        #expect(!restarted.allows(item("5", op: "write", payload: ["path": "sample-file", "text": "other"])))
        #expect(!DeviceAccessPolicy(server: "localhost", store: store, now: { 1 }).enabled("a"))
        access.revoke("a")
        #expect(!restarted.authorize(item("2", delivery: "other", op: "write", payload: payload), decision: .once))
    }

    @Test(arguments: ["observe", "click", "type"], ["desktop", "isolated"])
    func screenAlwaysNeedsSingleUse(op: String, location: String) {
        let access = policy()
        var payload = ["app": "com.example"]
        if op != "observe" { payload["element"] = "field" }
        if op == "type" { payload["text"] = "sample" }
        for decision in DeviceDecision.allCases {
            let request = item(decision.rawValue, op: op, payload: payload, location: location)
            #expect(!access.allows(request))
            #expect(access.authorize(request, decision: decision) == (location == "desktop" && decision == .once))
        }
    }

    @Test func storageFailureBlocksUse() {
        let store = VirtualPolicyStore()
        let access = policy(store)
        #expect(!access.allows(item("1")))
        store.failWrite = true
        #expect(!access.authorize(item("1"), decision: .employee))
        #expect(access.failed)
        #expect(access.profiles.isEmpty)
        let restarted = policy(store)
        #expect(!restarted.allows(item("2")))
        store.failRead = true
        #expect(!restarted.authorize(item("2"), decision: .once))
        #expect(restarted.failed)
        #expect(restarted.profiles.isEmpty)
    }
}
