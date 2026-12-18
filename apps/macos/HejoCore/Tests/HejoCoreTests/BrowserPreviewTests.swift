import Foundation
import Testing
@testable import HejoCore

@Suite("헤드 브라우저 미리보기")
struct BrowserPreviewTests {
    private let server = MockServer()

    private func preview(_ json: String) async throws -> Data? {
        server.stub { _ in .json(200, json) }
        let api = PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
        return try await api.browserPreview(topicID: "t1", deliveryID: "d2")
    }

    private func jpegEnvelope(size: Int) -> Data {
        Data([0xff, 0xd8, 0xff]) + Data(count: size - 5) + Data([0xff, 0xd9])
    }

    @Test func authenticatedRequestAndEmptyFrame() async throws {
        let data = jpegEnvelope(size: 512 * 1024)
        let result = try await preview(#"{"frame":"\#(data.base64EncodedString())"}"#)
        #expect(result == data)
        let request = try #require(server.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/plugins/hejo_app/topics/t1/deliveries/d2/browser-preview")
        #expect(request.queryItems.isEmpty)
        #expect(request.header("Cookie") == "hermes_session_at=sample")
        let empty = try await preview(#"{"frame":null}"#)
        #expect(empty == nil)
    }

    @Test func rejectsInvalidFrames() async {
        for frame in ["!", "YWJj", jpegEnvelope(size: 512 * 1024 + 1).base64EncodedString()] {
            do {
                _ = try await preview(#"{"frame":"\#(frame)"}"#)
                Issue.record("잘못된 미리보기 수락")
            } catch HejoError.decoding {
            } catch {
                Issue.record(error)
            }
        }
    }
}
