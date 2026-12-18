import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 6절 "보낸 사진 읽기" `GET /topics/{topic_id}/attachments/{attachment_id}`
// → 200 {id, name, mime, size, data_base64}, 404 topic_not_found·attachment_not_found, 400 invalid_request(사진이 아님).

@Suite("보낸 사진 읽기: GET /topics/{topic_id}/attachments/{attachment_id}", .serialized)
struct AttachmentImageTests {
    private let base = "/api/plugins/hejo_app"
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    private func client(_ outcome: MockOutcome) -> (PluginClient, MockServer) {
        let server = MockServer()
        server.stub(outcome)
        return (PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport), server)
    }

    private func okJSON(_ base64: String) -> String {
        #"{"id":"att_1","name":"a.png","mime":"image/png","size":8,"data_base64":"\#(base64)"}"#
    }

    @Test("200: GET 한 번, 인증 헤더, 본문 없음, base64를 풀어 바이트로 돌려준다")
    func decodesImage() async throws {
        let (plugin, server) = client(.json(200, okJSON(png.base64EncodedString())))
        let image = try await plugin.attachmentImage(topicID: "topic_1", attachmentID: "att_1")
        #expect(image == AttachmentImage(id: "att_1", name: "a.png", mime: "image/png", size: 8, data: png))
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "GET")
        #expect(request.path == base + "/topics/topic_1/attachments/att_1")
        #expect(request.queryItems.isEmpty)
        #expect(request.header("Cookie") == "hermes_session_at=tok_example_1")
        #expect(request.body.isEmpty)
    }

    @Test("주제 id와 첨부 id는 경로 조각으로 인코딩된다('/'가 경로를 나누지 않는다)")
    func encodesPathSegments() async throws {
        let (plugin, server) = client(.json(200, okJSON(png.base64EncodedString())))
        _ = try await plugin.attachmentImage(topicID: "topic/1", attachmentID: "att/x y")
        let request = try #require(server.requests.first)
        #expect(request.url.absoluteString.hasSuffix(base + "/topics/topic%2F1/attachments/att%2Fx%20y"))
    }

    @Test("재인코드는 data_base64로 같은 문자열을 낸다")
    func reencodes() throws {
        let image = AttachmentImage(id: "att_1", name: "a.png", mime: "image/png", size: 8, data: png)
        let json = try encodedJSON(image)
        #expect(json == .object([
            "id": .string("att_1"), "name": .string("a.png"), "mime": .string("image/png"),
            "size": .number(8), "data_base64": .string(png.base64EncodedString()),
        ]))
    }

    @Test("base64가 깨졌으면 해석 오류(.decoding)")
    func brokenBase64() async throws {
        let (plugin, _) = client(.json(200, okJSON("@@not base64@@")))
        await #expect {
            _ = try await plugin.attachmentImage(topicID: "topic_1", attachmentID: "att_1")
        } throws: { error in
            if case .decoding = error as? HejoError { return true }
            return false
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(AttachmentImage.self, from: Data(okJSON("@@not base64@@").utf8))
        }
    }

    @Test("404 attachment_not_found → .notFound(.attachment), details.attachment_id가 남는다")
    func attachmentNotFound() async throws {
        let (plugin, _) = client(.json(404, """
            {"error":{"code":"attachment_not_found","message":"첨부를 찾을 수 없습니다.","details":{"attachment_id":"att_missing"}}}
            """))
        await #expect {
            _ = try await plugin.attachmentImage(topicID: "topic_1", attachmentID: "att_missing")
        } throws: { error in
            guard case .notFound(.attachment, let m) = error as? HejoError else { return false }
            return m.details["attachment_id"] == .string("att_missing")
        }
    }

    @Test("404 topic_not_found → .notFound(.topic)")
    func topicNotFound() async throws {
        let (plugin, _) = client(.json(404, #"{"error":{"code":"topic_not_found","message":"없음","details":{}}}"#))
        await #expect {
            _ = try await plugin.attachmentImage(topicID: "topic_missing", attachmentID: "att_1")
        } throws: { error in
            if case .notFound(.topic, _) = error as? HejoError { return true }
            return false
        }
    }

    @Test("400 invalid_request(field attachment_id) → .invalidRequest")
    func notImage() async throws {
        let (plugin, _) = client(.json(400, """
            {"error":{"code":"invalid_request","message":"사진이 아닌 첨부는 읽을 수 없습니다.","details":{"field":"attachment_id"}}}
            """))
        await #expect {
            _ = try await plugin.attachmentImage(topicID: "topic_1", attachmentID: "att_2")
        } throws: { error in
            guard case .invalidRequest(let m) = error as? HejoError else { return false }
            return m.details["field"] == .string("attachment_id")
        }
    }
}
