import Foundation
import Testing
import WorkspaceProtocol
@testable import WorkspaceWindow

@Test func originMatchesHostSchemeAndEffectivePort() throws {
    let origin = try #require(Origin(URL(string: "https://example.com/a")))
    #expect(origin == Origin(URL(string: "https://EXAMPLE.COM:443/b")))
    #expect(origin != Origin(URL(string: "https://example.com:444/b")))
    #expect(origin != Origin(URL(string: "https://www.example.com")))
    #expect(Origin(URL(string: "http://127.0.0.1:12345/")) != nil)
    for address in ["http://example.com", "http://127.0.0.1", "https://user@example.com",
                    "file:///index.html", "data:text/html,hello", "https://example.com:99999"] {
        #expect(Origin(URL(string: address)) == nil)
    }
}

@Test func subresourceFilterRequiresWholeOrigin() throws {
    let origin = try #require(Origin(URL(string: "https://example.com/path")))
    let rules = try JSONDecoder().decode([[String: [String: String]]].self, from: Data(origin.rules().utf8))
    let filter = try #require(rules.last?["trigger"]?["url-filter"])
    #expect("https://example.com/a".range(of: filter, options: .regularExpression) != nil)
    for url in ["https://example.com.example.com/", "https://exampleXcom/", "https://example.com:444/",
                "https://example.com@www.example.com/", "http://example.com/"] {
        #expect(url.range(of: filter, options: .regularExpression) == nil)
    }
}

@Test @MainActor func wrongOperationAndUnknownTargetCannotCreateWindow() async throws {
    let controller = Controller()
    defer { controller.close() }
    let deadline = Date().timeIntervalSince1970 + 10
    for request in [
        WindowRequest(sequence: 1, op: "frame", payload: [:], deadline: deadline),
        WindowRequest(sequence: 1, op: "open", payload: ["app": "test", "url": "file:///"], deadline: deadline),
        WindowRequest(sequence: 2, op: "observe", payload: ["app": "test"], deadline: deadline)
    ] {
        let reply = try await controller.run(request)
        #expect(!reply.ok)
        #expect(reply.error == "denied")
        #expect(reply.jpeg == nil)
    }
}
