import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor private final class SettingsPolicyStore: DevicePolicyStore {
    var writes: [Data] = []
    func read(account: String) throws -> Data? { writes.last }
    func write(_ data: Data, account: String) throws { writes.append(data) }
}

@MainActor struct DeviceSettingsTests {
    private func request(_ op: String, _ payload: [String: String], location: String = "local") -> DeviceRequest {
        DeviceRequest(id: "req", profile: "staff", topicID: "topic", deliveryID: "delivery",
                      op: op, payload: payload, expiresAt: 60, location: location)
    }

    @Test func settingsUsePolicyStore() {
        let store = SettingsPolicyStore()
        let policy = DeviceAccessPolicy(server: "example.com", store: store, now: { 0 })
        let ui = DeviceActivityModel()
        ui.connect(policy)
        #expect(ui.profiles.isEmpty)
        #expect(ui.workspace == "auto")
        #expect(store.writes.isEmpty)
        ui.setEnabled(true, profile: "staff")
        #expect(ui.profiles == ["staff"])
        ui.setWorkspace("isolated")
        #expect(ui.workspace == "isolated")
        ui.setWorkspace("desktop")
        #expect(ui.workspace == "desktop")
        #expect(store.writes.count == 1)
        let read = request("read", ["path": "note.txt"])
        #expect(!policy.allows(read))
        ui.onDecision = { item, decision in
            let allowed = policy.authorize(item, decision: decision)
            #expect(allowed)
        }
        ui.present(read)
        ui.decide(.topic)
        #expect(ui.grantCount("staff") == 1)
        ui.revoke("staff")
        #expect(ui.grantCount("staff") == 0)
        #expect(policy.enabled("staff"))
        #expect(store.writes.count == 3)
        ui.setEnabled(false, profile: "staff")
        #expect(!policy.enabled("staff"))
        #expect(store.writes.count == 4)
        #expect(SettingsSearch.results(for: "내 Mac 접근").first == .approval)
    }

    @Test func scopesAndPayload() {
        let read = request("read", ["path": "note.txt"])
        #expect(DeviceApprovalView.scopes(read, replaces: false) == [.session, .topic, .folder, .employee])
        let text = String(repeating: "가", count: 4090) + "\n끝"
        let write = request("write", ["path": "note.txt", "text": text])
        #expect(DeviceApprovalView.scopes(write, replaces: false) == [.session, .topic, .employee])
        #expect(DeviceApprovalView.scopes(write, replaces: true).isEmpty)
        let details = DeviceApprovalView.details(write, folder: URL(fileURLWithPath: "/workspace"))
        #expect(details.contains("note.txt"))
        #expect(details.contains("/workspace"))
        #expect(details.contains(text.debugDescription))
        let screen = request("type", ["app": "example.com", "element": "title", "text": "hello"], location: "desktop")
        #expect(DeviceApprovalView.scopes(screen, replaces: false).isEmpty)
        let window = request("click", ["app": "sample", "element": "save"], location: "isolated")
        #expect(DeviceApprovalView.scopes(window, replaces: false).isEmpty)
        let target = DeviceApprovalView.details(window, folder: nil)
        #expect(target.contains("서버 전용 창"))
        #expect(target.contains("save"))
        #expect(!target.contains("isolated"))
    }
}
