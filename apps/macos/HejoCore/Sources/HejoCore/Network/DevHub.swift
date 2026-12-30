import Foundation

public struct HubItem: Decodable, Sendable, Identifiable, Equatable {
    public let server_id, agent_id, name, updated_at: String
    public var state: String
    public let permissions, questions: Int
    public var id: String { server_id + "/" + agent_id }
}

public struct HubList: Decodable, Sendable {
    public let state: String
    public let items: [HubItem]
    public let skipped: Int?
}

public struct HubReceipt: Decodable, Sendable {
    public let state: String
    public let prior_unknown: Bool?
}

extension PluginClient {
    public func hubList() async throws -> HubList {
        try await core.sendJSON(HubList.self, method: "POST", path: "/studio/jobs", body: ["command": "hub_list"])
    }

    public func hubMessage(to item: HubItem, text: String, requestID: String) async throws -> HubReceipt {
        try await core.sendJSON(HubReceipt.self, method: "POST", path: "/studio/jobs", body: [
            "command": "hub_message", "server_id": item.server_id, "agent_id": item.agent_id,
            "text": text, "request_id": requestID
        ])
    }
}
