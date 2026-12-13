import Foundation
import Testing
@testable import StudioIsolation

@Test func isolationRejectsTraversalAndAliases() throws {
    try GuestJob.check(["src/a.py": Data()])
    for name in ["../file", "/file", "a//b", ".git/config", "a/../file", "a\\b"] {
        #expect(throws: IsolationError.self) { try GuestJob.check([name: Data()]) }
    }
    #expect(throws: IsolationError.self) { try GuestJob.check(["a": Data(), "A": Data()]) }
}

@Test func isolationRejectsFullAccessReview() throws {
    let job = GuestJob(id: UUID(), phase: "result-review", prompt: "demo", model: "demo",
                       reasoning: "high", mode: "full-access", files: [:])
    let data = try JSONEncoder().encode(job)
    #expect(throws: IsolationError.self) { _ = try GuestJob.parse(data) }
}
