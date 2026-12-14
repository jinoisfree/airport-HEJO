import Foundation
import Testing
@testable import HejoApp

struct StudioDevelopmentBaseTests {
    // 가상 저장소 이름(소유자 정책 조회 결과 대역).
    private let tools = "demo-tools-repo"
    private let targets = ["tool": "demo-tools-repo", "skill": "demo-skills-repo"]
    private var files: [String: Data] {
        let manifest = #"{"kind":"tool","name":"demo","version":"1.0.0","description":"","features":[],"dependencies":[],"service":"","scopes":[]}"#
        return ["manifest.json": Data(manifest.utf8), "src/demo.py": Data("print(1)\n".utf8)]
    }

    private func makeCopy(_ root: URL) throws {
        for name in targets.values.sorted() {
            let folder = root.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = try StudioPublisher.command(folder, ["git", "init", "--initial-branch=main"])
        }
    }

    // Only local plumbing reaches Git. Remote responses are immutable and independent of the two copies.
    private func publisher(_ root: URL, remote: String? = nil, redirect: Bool = false) -> StudioPublisher {
        StudioPublisher(root: root, owner: "example", targets: targets, run: { folder, args in
            switch (args[0], args[1]) {
            case ("gh", "repo"):
                let id = args[3]
                return Data(#"{"nameWithOwner":"\#(id)","visibility":"PRIVATE","url":"https://github.com/\#(id)"}"#.utf8)
            case ("gh", "api"):
                guard args[3] == "GET", let endpoint = args.last else { throw StudioPublisher.Block.scope }
                guard let remote, endpoint.contains("tools") else { return Data("[]".utf8) }
                if endpoint.contains("/branches?") { return Data(#"[{"name":"main"}]"#.utf8) }
                return Data(#"{"ref":"refs/heads/main","object":{"type":"commit","sha":"\#(remote)"}}"#.utf8)
            case ("git", "remote"):
                return Data("https://github.com/example/\(folder.lastPathComponent).git\n".utf8)
            case ("git", "ls-remote"):
                return Data((remote.map { "\($0)\trefs/heads/main\n" } ?? "").utf8)
            case ("git", let verb) where ["rev-parse", "rev-list", "ls-tree", "cat-file", "symbolic-ref",
                                          "for-each-ref", "status", "ls-files", "config", "commit-tree",
                                          "update-ref"].contains(verb):
                return try StudioPublisher.command(folder, args)
            default: throw StudioPublisher.Block.scope
            }
        }, effectiveURL: { folder, push in
            if push && redirect { return Data("redirect\n".utf8) }
            return Data("https://github.com/example/\(folder.lastPathComponent).git\n".utf8)
        })
    }

    @Test func twoCopiesRespectMainAndApprovalBoundary() throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let a = temp.appending(path: "a"), b = temp.appending(path: "b")
        try makeCopy(a)
        try makeCopy(b)
        let first = publisher(a), second = publisher(b)
        let start = try first.startDevelopment(), other = try second.startDevelopment()
        #expect(start.packages.isEmpty)
        var unsafe = files
        unsafe["src/demo.py"] = Data(("Bearer " + String(repeating: "x", count: 32)).utf8)
        #expect(throws: StudioPublisher.Block.privacy) { try first.commit(unsafe, from: start) }
        let snapshot = try first.commit(files, from: start)
        #expect(snapshot.target == "tool")
        let folder = a.appending(path: tools)
        let source = folder.appending(path: "src/demo.py")
        #expect(snapshot.pending)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(try first.startDevelopment() == start)
        #expect(try first.approvalTarget(files, snapshot: snapshot, baseline: start) == snapshot)
        #expect(throws: StudioPublisher.Block.changed) { try first.revalidate(files, approved: nil) }
        #expect(throws: StudioPublisher.Block.changed) { try first.published(files, snapshot: snapshot) }
        #expect(throws: StudioPublisher.Block.destination) {
            try publisher(a, redirect: true).approvalTarget(files, snapshot: snapshot, baseline: start)
        }
        #expect(throws: StudioPublisher.Block.changed) {
            try publisher(b, remote: snapshot.commit).commit(files, from: other)
        }
        #expect(try second.startDevelopment() == other)
        let published = publisher(a, remote: snapshot.commit)
        let item = try published.published(files, snapshot: snapshot)
        #expect(item.commit == snapshot.commit)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(throws: StudioPublisher.Block.changed) { try published.startDevelopment() }
        // Simulate external synchronization of the clean fixture after confirmed publication.
        _ = try StudioPublisher.command(folder, ["git", "switch", "-c", "main", snapshot.commit])
        let next = try published.startDevelopment()
        #expect(next.packages == [item])
        #expect(next.heads == ["tool": snapshot.commit])
        var updated = files
        updated["src/demo.py"] = Data("print(2)\n".utf8)
        try Data("local".utf8).write(to: source)
        #expect(throws: StudioPublisher.Block.changed) { try published.commit(updated, from: next) }
        #expect(try Data(contentsOf: source) == Data("local".utf8))
        try files["src/demo.py"]?.write(to: source)
        let followup = try published.commit(updated, from: next)
        let parent = try StudioPublisher.command(folder, ["git", "rev-parse", followup.commit + "^"])
        #expect(parent == Data((snapshot.commit + "\n").utf8))
        #expect(try StudioPublisher.command(folder, ["git", "rev-parse", "HEAD"]) == parent)
        #expect(try Data(contentsOf: source) == files["src/demo.py"])
        #expect(try published.approvalTarget(updated, snapshot: followup, baseline: next) == followup)
        #expect(followup.commit != snapshot.commit)
        #expect(throws: StudioPublisher.Block.changed) { try published.published(updated, snapshot: followup) }
        _ = try StudioPublisher.command(folder, ["git", "update-ref", StudioPublication.pendingRef(followup.commit),
                                                 snapshot.commit, followup.commit])
        #expect(throws: StudioPublisher.Block.changed) {
            try published.approvalTarget(updated, snapshot: followup, baseline: next)
        }
    }
}
