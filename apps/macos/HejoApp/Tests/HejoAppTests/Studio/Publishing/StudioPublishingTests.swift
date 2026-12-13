import Foundation
import Testing
@testable import HejoApp

struct StudioPublishingTests {
    private let files = ["manifest.json": Data(#"{"kind":"tool"}"#.utf8)]

    private func fake(_ fault: String = "") -> StudioPublisher {
        StudioPublisher(root: URL(fileURLWithPath: "/"), owner: "example") { folder, args in
            let head = String(repeating: fault == "changed" ? "c" : "a", count: 40)
            let past = String(repeating: "b", count: 40)
            let response: String
            switch args[1] {
            case "repo":
                guard args[0] == "gh", args[2] == "view" else { throw StudioPublisher.Block.scope }
                let id = args[3]
                let visibility = fault == "public" && id.contains("skills") ? "PUBLIC" : "PRIVATE"
                response = #"{"nameWithOwner":"\#(id)","visibility":"\#(visibility)","url":"https://github.com/\#(id)"}"#
            case "remote":
                let repo = fault == "remote" && args.contains("--push") ? "other" : folder.lastPathComponent
                response = "https://github.com/example/\(repo).git\n"
            case "rev-parse": response = args.last == "--is-shallow-repository" ? "false\n" : head
            case "rev-list": response = head + "\n" + past
            case "ls-tree":
                let path = fault == "path" ? ".env" : "manifest.json"
                response = "100644 blob \(args.last!)\t\(path)\0"
            case "cat-file":
                if args[2] == "commit" {
                    let address = fault == "identity" ? "private" + "@example.com" : "user@example.com"
                    response = "author HEJO <\(address)> 0 +0000\ncommitter HEJO <user@example.com> 0 +0000\n\nmessage"
                }
                else if fault == "history" && args.last == past { response = "Bearer " + String(repeating: "x", count: 32) }
                else { response = #"{"kind":"tool"}"# }
            default: throw StudioPublisher.Block.scope
            }
            return Data(response.utf8)
        }
    }

    @Test func publicationBoundToApprovalAndVerifiedFiles() throws {
        let prepared = try fake().prepare(files)
        #expect(prepared.repository == "HEJO-tools-private")
        #expect(try fake().revalidate(files, approved: prepared) == prepared)
        #expect(throws: StudioPublisher.Block.self) { try fake().revalidate(files, approved: nil) }
        #expect(throws: StudioPublisher.Block.self) { try fake("changed").revalidate(files, approved: prepared) }
        #expect(throws: StudioPublisher.Block.self) { try fake().prepare(files.merging(["README.md": Data()]) { a, _ in a }) }
        for fault in ["public", "remote", "history", "path", "identity"] {
            #expect(throws: StudioPublisher.Block.self) { try fake(fault).prepare(files) }
        }
    }
}
