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

public struct HubDetail: Decodable, Sendable {
    public struct Line: Decodable, Sendable {
        public let kind, text: String
        public let masked, truncated: Bool
    }
    public let state: String
    public let questions: [HubRequest]
    public let timeline: [Line]
}

public struct HubRequest: Decodable, Identifiable, Sendable {
    public struct Action: Decodable, Identifiable, Sendable {
        public let id, label, behavior: String
    }
    public struct Question: Decodable, Sendable {
        public struct Option: Decodable, Sendable {
            public let label: String
            public let description: String?
        }
        public let header, question: String
        public let multi_select: Bool
        public let options: [Option]
    }
    public let id, title, kind, detail, fingerprint, blocked: String
    public let masked: Bool
    public let actions: [Action]
    public let questions: [Question]
}

extension PluginClient {
    public func hubDetail(_ item: HubItem) async throws -> HubDetail {
        try await core.sendJSON(HubDetail.self, method: "POST", path: "/studio/jobs", body: [
            "command":"hub_detail", "agent_id":item.agent_id, "server_id":item.server_id
        ])
    }

    public func hubAnswer(_ item: HubItem, request: HubRequest, action: String?, answers: [String:String]?) async throws -> HubReceipt {
        struct Body: Encodable {
            let command = "hub_answer"
            let request_id = UUID().uuidString
            let server_id, agent_id, question_id, fingerprint: String
            let action_id: String?
            let answers: [String:String]?
        }
        let body = Body(server_id: item.server_id, agent_id: item.agent_id, question_id: request.id,
                        fingerprint: request.fingerprint, action_id: action, answers: answers)
        return try await core.sendJSON(HubReceipt.self, method: "POST", path: "/studio/jobs", body: body)
    }
}
