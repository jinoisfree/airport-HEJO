import Foundation

/// 아티팩트 경로(계약 6절 **아티팩트**). 서버가 이 기능을 모르면 `HejoError.isUnsupportedByServer`이 참인 404다.
extension PluginClient {
    /// 목록 한 쪽. `limit`은 1~40.
    public func artifacts(_ query: ArtifactQuery = .init(), limit: Int? = nil, after: String? = nil) async throws -> ArtifactPage {
        let search = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await core.getJSON(ArtifactPage.self, path: "/artifacts", query: [
            ("project_id", query.projectID),
            ("topic_id", query.topicIDs.isEmpty ? nil : query.topicIDs.joined(separator: ",")),
            ("kind", query.kind?.rawValue),
            ("view", query.scope?.rawValue),
            ("collection_id", query.collectionID),
            ("q", search.isEmpty ? nil : search),
            ("profiles", search.isEmpty || query.profiles.isEmpty ? nil : query.profiles.joined(separator: ",")),
            ("sort", query.sort == .recent ? nil : query.sort.rawValue),
            ("limit", limit.map(String.init)),
            ("after", after),
        ])
    }

    public func artifact(id: String) async throws -> ArtifactDetail {
        try await core.getJSON(ArtifactDetail.self, path: "/artifacts/\(pathSegment(id))")
    }

    public func artifactContent(id: String, version: Int) async throws -> ArtifactContent {
        try await core.getJSON(ArtifactContent.self, path: "/artifacts/\(pathSegment(id))/versions/\(version)")
    }

    /// 파일 종류의 사본 바이트.
    public func artifactFile(id: String, version: Int) async throws -> (file: ArtifactFile, data: Data) {
        struct Reply: Decodable {
            let name: String
            let mime: String
            let size: Int
            let data: Data
            enum CodingKeys: String, CodingKey {
                case name, mime, size
                case data = "data_base64"
            }
        }
        let reply = try await core.getJSON(Reply.self, path: "/artifacts/\(pathSegment(id))/versions/\(version)/file")
        guard reply.data.count == reply.size else { throw HejoError.decoding("ArtifactFile") }
        return (ArtifactFile(name: reply.name, mime: reply.mime, size: reply.size), reply.data)
    }

    /// 이름 바꾸기·매일 새로 만들기. `nil`인 것은 바꾸지 않는다.
    public func updateArtifact(id: String, title: String? = nil, daily: Bool? = nil) async throws -> ArtifactDetail {
        struct Body: Encodable {
            let title: String?
            let daily: Bool?
        }
        return try await core.sendJSON(
            ArtifactDetail.self, method: "PATCH", path: "/artifacts/\(pathSegment(id))", body: Body(title: title, daily: daily))
    }

    /// 새 판 만들기. `baseVersion`이 최신이 아니면 `artifactCode == .versionConflict`.
    public func addArtifactVersion(id: String, baseVersion: Int, edit: ArtifactEdit) async throws -> ArtifactDetail {
        struct Body: Encodable {
            let base: Int
            let content: String?
            let revertTo: Int?
            enum CodingKeys: String, CodingKey {
                case content
                case base = "base_version"
                case revertTo = "revert_to"
            }
        }
        let body = switch edit {
        case .content(let text): Body(base: baseVersion, content: text, revertTo: nil)
        case .revert(let version): Body(base: baseVersion, content: nil, revertTo: version)
        }
        return try await core.sendJSON(
            ArtifactDetail.self, method: "POST", path: "/artifacts/\(pathSegment(id))/versions", body: body)
    }

    /// 여러 개 처리. `dismiss`의 `ids`는 요청의 메시지 id다. 돌려주는 값은 처리한 id들(1~100개씩 보낸다).
    @discardableResult
    public func batchArtifacts(_ action: ArtifactBatchAction, ids: [String], collectionID: String? = nil) async throws -> [String] {
        struct Body: Encodable {
            let action: ArtifactBatchAction
            let ids: [String]
            let collectionID: String?
            enum CodingKeys: String, CodingKey {
                case action, ids
                case collectionID = "collection_id"
            }
        }
        struct Reply: Decodable { let ids: [String] }
        return try await core.sendJSON(
            Reply.self, method: "POST", path: "/artifacts/batch",
            body: Body(action: action, ids: ids, collectionID: collectionID)).ids
    }

    public func createArtifactCollection(name: String) async throws -> ArtifactCollection {
        try await core.sendJSON(ArtifactCollection.self, method: "POST", path: "/artifacts/collections", body: ["name": name])
    }

    public func renameArtifactCollection(id: String, name: String) async throws -> ArtifactCollection {
        try await core.sendJSON(
            ArtifactCollection.self, method: "PATCH", path: "/artifacts/collections/\(pathSegment(id))", body: ["name": name])
    }

    public func deleteArtifactCollection(id: String) async throws -> DeletedResource {
        try await core.sendJSON(DeletedResource.self, method: "DELETE", path: "/artifacts/collections/\(pathSegment(id))")
            .confirmedDeletion(of: id)
    }
}
