import Foundation
import Testing

@testable import HejoCore

@Suite("직원 사진 전송")
struct AgentPhotoTests {
    private let access = Data(repeating: 0xff, count: 32)

    @Test("추가·재조회·교체·삭제 요청은 선택한 직원과 기기 접근값을 사용한다")
    func lifecycle() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let second = Data(repeating: 0xfb, count: 32)
        let firstPhoto = Data(repeating: 1, count: 29)
        let replacement = Data(repeating: 0xff, count: 524_288)
        let ok = MockOutcome.json(200, #"{"ok":true}"#)
        let empty = MockOutcome.json(200, #"{"sealed":null}"#)
        server.stub(ok)
        try await client.putAgentPhoto(profile: "atlas", access: access, sealed: firstPhoto)
        server.stub(.json(200, #"{"sealed":"\#(firstPhoto.base64EncodedString())"}"#))
        #expect(try await client.readAgentPhoto(profile: "atlas", access: access) == firstPhoto)
        server.stub(empty)
        #expect(try await client.readAgentPhoto(profile: "atlas", access: second) == nil)
        #expect(try await client.readAgentPhoto(profile: "mira", access: access) == nil)
        server.stub(ok)
        try await client.putAgentPhoto(profile: "atlas", access: access, sealed: replacement)
        server.stub(.json(200, #"{"sealed":"\#(replacement.base64EncodedString())"}"#))
        #expect(try await client.readAgentPhoto(profile: "atlas", access: access) == replacement)
        server.stub(ok)
        try await client.deleteAgentPhoto(profile: "atlas", access: access)
        server.stub(empty)
        #expect(try await client.readAgentPhoto(profile: "atlas", access: access) == nil)

        let requests = server.requests
        try #require(requests.count == 8)
        let atlas = "/api/plugins/hejo_app/agents/atlas/photo"
        let mira = "/api/plugins/hejo_app/agents/mira/photo"
        #expect(requests.map(\.path) == [atlas, atlas + "/read", atlas + "/read", mira + "/read",
                                        atlas, atlas + "/read", atlas, atlas + "/read"])
        #expect(requests.map(\.method) == ["PUT", "POST", "POST", "POST", "PUT", "POST", "DELETE", "POST"])
        for (index, request) in requests.enumerated() {
            let device = index == 2 ? second : access
            var fields = ["access": JSONValue.string(device.base64EncodedString())]
            if index == 0 { fields["sealed"] = .string(firstPhoto.base64EncodedString()) }
            if index == 4 { fields["sealed"] = .string(replacement.base64EncodedString()) }
            #expect(request.body.count <= 720_896)
            #expect(request.bodyJSON == .object(fields))
            #expect(request.url.query == nil)
            #expect(!request.headers.values.contains(device.base64EncodedString()))
        }
    }

    @Test("잘못된 크기는 전송하지 않는다")
    func rejectInvalidLengths() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        for size in [31, 33] {
            await #expect(throws: HejoError.invalidValue(.init(code: "invalid_value", details: ["field": .string("access")]))) {
                try await client.deleteAgentPhoto(profile: "atlas", access: Data(count: size))
            }
        }
        for size in [28, 524_289] {
            await #expect(throws: HejoError.invalidValue(.init(code: "invalid_value", details: ["field": .string("sealed")]))) {
                try await client.putAgentPhoto(profile: "atlas", access: access, sealed: Data(count: size))
            }
        }
        #expect(server.requests.isEmpty)
    }

    @Test("깨진 조회 응답을 미등록으로, 실패 응답을 변경 성공으로 처리하지 않는다")
    func invalidResponse() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let oversized = Data(count: 524_289).base64EncodedString()
        for body in ["{}", #"{"sealed":false}"#, #"{"sealed":"!?"}"#, #"{"sealed":"QQ=="}"#,
                     #"{"sealed":"\#(oversized)"}"#] {
            server.stub(.json(200, body))
            await #expect(throws: HejoError.decoding("직원 사진 응답 형식 오류")) {
                try await client.readAgentPhoto(profile: "atlas", access: access)
            }
        }
        server.stub(.json(200, #"{"ok":false}"#))
        await #expect(throws: HejoError.self) {
            try await client.putAgentPhoto(profile: "atlas", access: access, sealed: Data(count: 32))
        }
        server.stub(.json(200, "{}"))
        await #expect(throws: HejoError.self) {
            try await client.deleteAgentPhoto(profile: "atlas", access: access)
        }
        server.stub(.failure(.timedOut))
        await #expect(throws: HejoError.connectionFailed(.timeout)) {
            try await client.readAgentPhoto(profile: "atlas", access: access)
        }
    }
}
