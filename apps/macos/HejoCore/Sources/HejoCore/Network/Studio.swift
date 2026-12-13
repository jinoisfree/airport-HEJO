import Foundation
import CryptoKit

public struct StudioPackage: Codable, Sendable, Hashable {
    public let kind, name, version, description: String
    public let features, dependencies: [String]
    public let service: String
    public let scopes: [String]
    public let sha256, commit: String
}
public struct StudioGrant: Codable, Sendable, Hashable {
    public let kind, name, version: String
    public let previous: String?

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(kind, forKey: .kind)
        try values.encode(name, forKey: .name)
        try values.encode(version, forKey: .version)
        try values.encode(previous, forKey: .previous)
    }
}
public struct StudioConnection: Codable, Sendable, Hashable {
    public let service: String
    public let scopes: [String]
}
public struct StudioList<Item: Codable & Sendable>: Codable, Sendable {
    public let items: [Item]
    public let revision: Int
}

extension PluginClient {
    /// 서버 주소나 로그인 자격을 키체인 항목 이름에 노출하지 않는다.
    public var studioServerID: String {
        let url = core.baseURL
        let scope = [url.scheme?.lowercased(), url.host?.lowercased(), url.port.map(String.init), url.path]
            .map { $0 ?? "" }.joined(separator: "\u{0}")
        return Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()
    }

    private struct Catalog: Decodable { let items: [StudioPackage] }
    public func studioPackages() async throws -> [StudioPackage] {
        try await core.getJSON(Catalog.self, path: "/studio/packages").items
    }
    public func registerStudioPackage(_ package: StudioPackage) async throws -> [StudioPackage] {
        try await core.sendJSON(Catalog.self, method: "POST", path: "/studio/packages", body: package).items
    }
    private func studioPath(_ profile: String, _ endpoint: String) -> String {
        "/agents/" + pathSegment(profile) + "/studio/" + endpoint
    }
    public func studioGrants(profile: String) async throws -> StudioList<StudioGrant> {
        try await core.getJSON(StudioList<StudioGrant>.self, path: studioPath(profile, "grants"))
    }
    public func changeStudioGrant(profile: String, package: StudioPackage, action: String, revision: Int) async throws -> StudioList<StudioGrant> {
        struct Body: Encodable { let kind, name, version, action: String; let revision: Int }
        return try await core.sendJSON(StudioList<StudioGrant>.self, method: "PUT", path: studioPath(profile, "grants"),
            body: Body(kind: package.kind, name: package.name, version: package.version, action: action, revision: revision))
    }
    public func studioConnections(profile: String) async throws -> StudioList<StudioConnection> {
        try await core.getJSON(StudioList<StudioConnection>.self, path: studioPath(profile, "connections"))
    }
    public func changeStudioConnection(profile: String, service: String, scopes: [String]?, revision: Int) async throws -> StudioList<StudioConnection> {
        struct Body: Encodable { let service: String; let scopes: [String]?; let revision: Int }
        return try await core.sendJSON(StudioList<StudioConnection>.self, method: scopes == nil ? "DELETE" : "PUT",
            path: studioPath(profile, "connections"), body: Body(service: service, scopes: scopes, revision: revision))
    }
}
