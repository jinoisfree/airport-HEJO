import Foundation

private let claudeMemoryPath = "/head/claude-memory"

extension PluginClient {
    public func claudeMemorySettings() async throws -> ClaudeMemorySettings {
        try await core.getJSON(ClaudeMemorySettings.self, path: claudeMemoryPath)
    }

    public func saveClaudeMemorySettings(
        revision: Int, folders: [ClaudeMemorySelection]
    ) async throws -> ClaudeMemorySettings {
        struct Body: Encodable {
            let revision: Int
            let folders: [ClaudeMemorySelection]
        }
        return try await core.sendJSON(
            ClaudeMemorySettings.self, method: "PUT", path: claudeMemoryPath,
            body: Body(revision: revision, folders: folders))
    }

    public func discoverClaudeMemory(root: String) async throws -> [ClaudeMemoryCandidate] {
        struct Body: Encodable { let root: String }
        struct Result: Decodable { let candidates: [ClaudeMemoryCandidate] }
        return try await core.sendJSON(
            Result.self, method: "POST", path: claudeMemoryPath + "/discover",
            body: Body(root: root)).candidates
    }

    public func claudeMemoryItems(
        folderID: String? = nil, query: String? = nil, limit: Int? = nil, cursor: String? = nil
    ) async throws -> ClaudeMemoryPage {
        try await core.getJSON(
            ClaudeMemoryPage.self, path: claudeMemoryPath + "/items",
            query: [("folder_id", folderID), ("q", query), ("limit", limit.map(String.init)), ("cursor", cursor)])
    }

    public func claudeMemoryItem(id: String) async throws -> ClaudeMemoryItem {
        try await core.getJSON(ClaudeMemoryItem.self, path: claudeMemoryPath + "/items/" + pathSegment(id))
    }
}
