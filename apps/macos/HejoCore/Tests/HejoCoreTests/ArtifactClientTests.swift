import Foundation
import Testing
@testable import HejoCore

/// 예시 재생(`ContractExampleTests`)이 다루지 않는 요청 모양과 모르는 값·오류 처리.
struct ArtifactClientTests {
    private let server = MockServer()
    private var api: PluginClient {
        PluginClient(baseURL: URL(string: "https://example.com")!,
                     credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
    }

    @Test func listSendsOnlyChosenFilters() async throws {
        let empty = #"{"items":[],"page":{"limit":24,"after":null,"bytes_capped":false},"total":0,"counts":{"all":0,"unread":0,"pinned":0,"daily":0,"trash":0,"kinds":{},"projects":[]},"collections":[],"requests":[]}"#
        server.stub(.json(200, empty))
        server.stub(.json(200, empty))
        _ = try await api.artifacts(ArtifactQuery(profiles: ["mira"]))
        _ = try await api.artifacts(
            ArtifactQuery(projectID: "p", topicIDs: ["t1", "t2"], kind: .web, scope: .pinned, collectionID: "c",
                          search: "여행", profiles: ["mira", "atlas"], sort: .title), limit: 1, after: "cur")
        #expect(server.requests[0].queryItems.isEmpty)  // 검색어가 없으면 직원 이름도 보내지 않는다
        #expect(server.requests[1].queryItems == [
            "project_id": "p", "topic_id": "t1,t2", "kind": "web", "view": "pinned", "collection_id": "c",
            "q": "여행", "profiles": "mira,atlas", "sort": "title", "limit": "1", "after": "cur",
        ])
    }

    @Test func unfilteredIgnoresOnlySort() {
        #expect(ArtifactQuery(sort: .title).isUnfiltered)
        for query in [ArtifactQuery(projectID: "p"), .init(topicIDs: ["t"]), .init(kind: .table), .init(scope: .daily),
                      .init(collectionID: "c"), .init(search: "글")] {
            #expect(!query.isUnfiltered)
        }
    }

    @Test func unknownValuesDoNotBreakTheScreen() throws {
        let decoder = JSONDecoder()
        #expect(try decoder.decode([ArtifactKind].self, from: Data(#"["table","slides"]"#.utf8)) == [.table, .unknown])
        #expect(try decoder.decode([ArtifactOrigin].self, from: Data(#"["revert","robot"]"#.utf8)) == [.revert, .unknown])
        #expect(try decoder.decode([ArtifactReviseBlock].self, from: Data(#"["not_member","x"]"#.utf8)) == [.notMember, .unknown])
        let preview = try decoder.decode(ArtifactFilePreview.self, from: Data(#"{"paragraphs":["가"]}"#.utf8))
        #expect(preview == .paragraphs(["가"]))
    }

    /// 아티팩트 키가 없는 옛 서버의 답은 그대로 읽히고, 다시 적어도 키가 생기지 않는다.
    @Test func messageWithoutArtifactsStaysWithout() throws {
        let old = #"{"id":"m","topic_id":"t","seq":1,"author_kind":"agent","text":"답","state":"completed","cleared":false,"created_at":"2026-01-01T00:00:00Z","activities":[],"activities_truncated":false}"#
        let message = try JSONDecoder().decode(Message.self, from: Data(old.utf8))
        #expect(message.artifacts == nil)
        #expect(!String(decoding: try JSONEncoder().encode(message), as: UTF8.self).contains("artifacts"))
    }

    @Test(arguments: [
        (404, "artifact_not_found", ArtifactErrorCode.notFound), (404, "collection_not_found", .collectionNotFound),
        (409, "artifact_version_conflict", .versionConflict), (409, "artifact_busy", .busy), (409, "artifact_unavailable", .unavailable),
    ])
    func errorCodes(status: Int, code: String, expected: ArtifactErrorCode) async {
        server.stub(.json(status, #"{"error":{"code":"\#(code)","message":"","details":{"version":3}}}"#))
        let error = await #expect(throws: HejoError.self) { try await api.artifact(id: "a") }
        #expect(error?.artifactCode == expected && error?.isUnsupportedByServer == false)
    }

    @Test func oldServerIsUnsupported() async {
        server.stub(.json(404, #"{"detail":"Not Found"}"#))
        let error = await #expect(throws: HejoError.self) { try await api.artifacts() }
        #expect(error?.isUnsupportedByServer == true && error?.artifactCode == nil)
    }

    @Test func fileSizeMustMatchItsBytes() async {
        server.stub(.json(200, #"{"name":"a.csv","mime":"text/csv","size":9,"data_base64":"YSxi"}"#))
        await #expect(throws: HejoError.self) { try await api.artifactFile(id: "a", version: 1) }
    }
}
