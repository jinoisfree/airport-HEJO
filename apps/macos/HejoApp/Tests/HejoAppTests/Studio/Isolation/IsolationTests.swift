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
                       reasoning: "high", mode: "full-access", files: [:], assignment: UUID())
    let data = try JSONEncoder().encode(job)
    #expect(throws: IsolationError.self) { _ = try GuestJob.parse(data) }
}

@Test func isolationValidatesTheWholeAttachmentBatch() throws {
    var job = GuestJob(id: UUID(), phase: "plan", prompt: "demo", model: "demo",
                       reasoning: "high", mode: "read-only", files: [:], assignment: UUID())
    let encoder = JSONEncoder()
    let valid = Data("참고".utf8)
    job.attachments = ["input-1.txt": valid]
    let parsed = try GuestJob.parse(encoder.encode(job))
    #expect(parsed.attachments == job.attachments)
    #expect(parsed.files.isEmpty)
    for invalid in [Data(), Data([255]), Data("ｔｏｋｅｎ".utf8), Data(repeating: 32, count: 65537)] {
        job.attachments = ["input-1.txt": valid, "input-2.txt": invalid]
        #expect(throws: IsolationError.self) { try GuestJob.parse(encoder.encode(job)) }
    }
    for name in ["input-2.txt", "input-1.md", "a/input-1.txt", "INPUT-1.TXT"] {
        job.attachments = [name: valid]
        #expect(throws: IsolationError.self) { try GuestJob.parse(encoder.encode(job)) }
    }
    job.attachments = Dictionary(uniqueKeysWithValues: (1...5).map {
        ("input-\($0).txt", Data(repeating: 32, count: 65536))
    })
    #expect(throws: IsolationError.self) { try GuestJob.parse(encoder.encode(job)) }
}

@Test func isolationRejectsStaleOrCopiedResults() throws {
    let job = GuestJob(id: UUID(), phase: "implement", prompt: "demo", model: "demo",
                       reasoning: "high", mode: "approval", files: [:], assignment: UUID(),
                       attachments: ["input-1.txt": Data("sample data".utf8)])
    func response(_ assignment: UUID, _ path: String, _ content: String) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": job.id.uuidString, "assignment": assignment.uuidString, "passed": true,
            "output": "done", "files": [path: Data(content.utf8).base64EncodedString()]
        ])
        return try StudioVM.checkedReply(data, job: job)
    }
    let result = try response(job.assignment, "file.txt", "new")
    let decoded = try #require(JSONSerialization.jsonObject(with: result) as? [String: Any])
    #expect(Set(decoded.keys) == ["id", "passed", "output", "files"])
    #expect(throws: IsolationError.self) { try response(UUID(), "file.txt", "new") }
    #expect(throws: IsolationError.self) { try response(job.assignment, "dir/Input-1.txt", "new") }
    #expect(throws: IsolationError.self) { try response(job.assignment, "file.txt", "# sample data\n") }
}
