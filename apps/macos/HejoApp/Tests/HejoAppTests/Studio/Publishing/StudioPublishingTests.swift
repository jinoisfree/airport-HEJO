import Foundation
import Testing
@testable import HejoApp

struct StudioPublishingTests {
    private let manifest = #"{"kind":"tool","name":"demo","version":"1.0.0","description":"","features":[],"dependencies":[],"service":"","scopes":[]}"#
    private var files: [String: Data] {
        ["manifest.json": Data(manifest.utf8), "src/a10.py": Data("print(10)".utf8),
         "src/a2.py": Data("print(2)".utf8), "src/Z.py": Data("print(3)".utf8)]
    }

    private func fake(_ fault: String = "") -> StudioPublisher {
        let blobs = Dictionary(uniqueKeysWithValues: files.keys.sorted().enumerated().map {
            (String(repeating: String($0.offset), count: 40), $0.element)
        })
        return StudioPublisher(root: URL(fileURLWithPath: "/"), owner: "example", run: { folder, args in
            let head = String(repeating: fault == "changed" ? "c" : "a", count: 40)
            let past = String(repeating: "b", count: 40)
            let response: String
            switch args[1] {
            case "api":
                guard args.prefix(4) == ["gh", "api", "--method", "GET"], let path = args.last,
                      path.hasPrefix("repos/example/HEJO-") else { throw StudioPublisher.Block.scope }
                if path.hasSuffix("/branches?per_page=1") {
                    if fault == "offline" && path.contains("skills") { throw StudioPublisher.Block.unavailable }
                    response = (path.contains("skills") && fault != "both") || fault == "empty" ? "[]" : #"[{"name":"main"}]"#
                } else if path.hasSuffix("/git/ref/heads/main") {
                    let sha = fault == "ref" ? past : head
                    response = #"{"ref":"refs/heads/main","object":{"type":"commit","sha":"\#(sha)"}}"#
                } else { throw StudioPublisher.Block.scope }
            case "ls-remote":
                guard args == ["git", "ls-remote", "origin", "refs/heads/main"] else {
                    throw StudioPublisher.Block.scope
                }
                response = (fault == "unpublished" ? past : head) + "\trefs/heads/main\n"
            case "repo":
                guard args[0] == "gh", args[2] == "view" else { throw StudioPublisher.Block.scope }
                let id = args[3]
                let visibility = fault == "public" && id.contains("skills") ? "PUBLIC" : "PRIVATE"
                response = #"{"nameWithOwner":"\#(id)","visibility":"\#(visibility)","url":"https://github.com/\#(id)"}"#
            case "remote":
                let repo = fault == "remote" && args.contains("--push") ? "other" : folder.lastPathComponent
                response = "https://github.com/example/\(repo).git\n"
            case "rev-parse": response = args.last == "--is-shallow-repository" ? "false\n" : head
            case "rev-list": response = fault == "omitted" ? head : head + "\n" + past
            case "ls-tree":
                if fault == "missingObject" { throw StudioPublisher.Block.unavailable }
                if folder.lastPathComponent.contains("skills") {
                    return Data("100644 blob \(head)\tmanifest.json\0100644 blob \(past)\tSKILL.md\0".utf8)
                }
                let path = fault == "path" ? ".env" : "manifest.json"
                response = args.last == past ? "100644 blob \(past)\t\(path)\0" + "100644 blob \(head)\tsrc/old.py\0" :
                    blobs.map { "100644 blob \($0.key)\t\($0.value)\0" }.joined()
            case "cat-file":
                if args[2] == "commit" {
                    let address = fault == "identity" ? "private" + "@example.com" : "user@example.com"
                    let author = fault == "personal" && args.last == past ? "Private Name" : "HEJO"
                    let parent = args.last == head ? "parent \(past)\n" : ""
                    response = "\(parent)author \(author) <\(address)> 0 +0000\ncommitter HEJO <user@example.com> 0 +0000\n\nmessage"
                }
                else if folder.lastPathComponent.contains("skills") {
                    response = args.last == head ? manifest.replacingOccurrences(of: "tool", with: "skill") : "guide"
                }
                else if fault == "escaped" && args.last == past {
                    response = manifest.replacingOccurrences(of: #""description":"""#, with: #""description":"private\u0040example.com""#)
                }
                else if fault == "kind" && args.last == past {
                    response = manifest.replacingOccurrences(of: "tool", with: "skill")
                }
                else if fault == "history" && args.last == past { response = "Bearer " + String(repeating: "x", count: 32) }
                else if let path = blobs[args.last!] { return files[path]! }
                else { response = manifest }
            default: throw StudioPublisher.Block.scope
            }
            return Data(response.utf8)
        }, effectiveURL: { folder, push in
            let expected = "https://github.com/example/\(folder.lastPathComponent).git\n"
            if push && fault == "rewrite" && folder.lastPathComponent.contains("skills") {
                return Data(("redirect:" + expected).utf8)
            }
            if !push && fault == "fetch" { return Data() }
            if push && fault == "multiple" { return Data((expected + expected).utf8) }
            if push && fault == "missing" { throw StudioPublisher.Block.unavailable }
            return Data(expected.utf8)
        })
    }

    @Test func canonicalDigestMatchesPythonBridge() throws {
        // Python bridge._digest(_canonical({k: base64.b64encode(v).decode() for k, v in files.items()}))
        let result = try fake().prepare(files)
        #expect(result.sha256 == "4a4834258710c9a002e6af649b3a3dbeca2f20f9b1120e23b2e21412c07fca6d")
    }

    @Test func readOnlyHistoryIncludesUnregisteredVersionsAndFailsClosed() throws {
        let packages = try fake().catalog()
        #expect(packages.map(\.commit) == [String(repeating: "a", count: 40), String(repeating: "b", count: 40)])
        let checked = try fake().prepare(files)
        #expect(packages.first?.sha256 == checked.sha256)
        #expect(try fake("empty").catalog().isEmpty)
        let both = try fake("both").catalog()
        #expect(both.map(\.kind) == ["skill", "skill", "tool", "tool"])
        #expect(try fake("rewrite").catalog() == packages)
        for failure in ["public", "offline", "fetch", "missingObject", "history", "escaped", "kind"] {
            #expect(throws: StudioPublisher.Block.self) { try fake(failure).catalog() }
        }
    }

    @Test func registrationRequiresMatchingPublishedHead() throws {
        let snapshot = try fake().prepare(files)
        let item = try fake().published(files, snapshot: snapshot)
        #expect(item.commit == snapshot.commit && item.sha256 == snapshot.sha256 && item.name == "demo")
        for failure in ["unpublished", "ref", "empty", "rewrite", "changed", "public"] {
            #expect(throws: StudioPublisher.Block.self) { try fake(failure).published(files, snapshot: snapshot) }
        }
    }

    @Test func manifestAndRequiredContent() throws {
        for (original, replacement) in [
            ("}", #","commit":"a"}"#), ("}", #","sha256":"a"}"#),
            ("}", #","k\u0069nd":"tool"}"#),
            ("1.0.0", "1.0"), ("1.0.0", "1234567890123.1.0"),
            (#""scopes":[]"#, #""scopes":["read"]"#),
            (#""dependencies":[]"#, #""dependencies":["tool:demo@1.0.0"]"#),
            (#""features":[]"#, #""features":["a","a"]"#)
        ] {
            var invalid = files
            invalid["manifest.json"] = Data(manifest.replacingOccurrences(of: original, with: replacement).utf8)
            #expect(throws: StudioPublisher.Block.scope) { try StudioPublisher.artifact(invalid) }
        }
        var package = ["manifest.json": Data(manifest.utf8), "src/info.md": Data("doc".utf8)]
        #expect(throws: StudioPublisher.Block.scope) { try StudioPublisher.artifact(package) }
        package["manifest.json"] = Data(manifest.replacingOccurrences(of: "tool", with: "skill").utf8)
        package["SKILL.md"] = Data("  \n".utf8)
        #expect(throws: StudioPublisher.Block.scope) { try StudioPublisher.artifact(package) }
        package["SKILL.md"] = Data("사용법".utf8)
        #expect(try StudioPublisher.artifact(package).kind == "skill")
    }

    @Test func artifactLimitsAndPaths() throws {
        for path in ["src/z.py", "src/한.py", "src/" + String(repeating: "a", count: 234) + ".py"] {
            var invalid = files
            invalid[path] = Data()
            #expect(throws: StudioPublisher.Block.scope) { try StudioPublisher.artifact(invalid) }
        }
        var package = files
        for index in package.count..<128 { package["docs/\(index).md"] = Data() }
        package["docs/5.md"] = Data(repeating: 65, count: 512 * 1024)
        _ = try StudioPublisher.artifact(package)
        package["docs/129.md"] = Data()
        #expect(throws: StudioPublisher.Block.scope) { try StudioPublisher.artifact(package) }
        package["docs/129.md"] = nil
        package["docs/5.md"]?.append(65)
        #expect(throws: StudioPublisher.Block.scope) { try StudioPublisher.artifact(package) }
        package["docs/5.md"] = Data(repeating: 65, count: 400 * 1024)
        package["docs/6.md"] = package["docs/5.md"]
        #expect(throws: StudioPublisher.Block.scope) { try StudioPublisher.artifact(package) }
    }

    @Test func effectiveDestinationMustMatchAtBothChecks() throws {
        let first = try fake().prepare(files)
        for fault in ["rewrite", "fetch", "multiple", "missing"] {
            #expect(throws: StudioPublisher.Block.self) { try fake(fault).prepare(files) }
            #expect(throws: StudioPublisher.Block.self) { try fake(fault).revalidate(files, approved: first) }
        }
    }

    @Test func gitResolvesPushInsteadOfInTemporaryHome() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repo = home.appendingPathComponent("fixture")
        let git = repo.appendingPathComponent(".git")
        defer { try? FileManager.default.removeItem(at: home) }
        for name in ["objects", "refs"] {
            try FileManager.default.createDirectory(at: git.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data("ref: refs/heads/main\n".utf8).write(to: git.appendingPathComponent("HEAD"))
        let address = "https://example.com/demo.git"
        try Data("[remote \"origin\"]\nurl = \(address)\n".utf8).write(to: git.appendingPathComponent("config"))
        let env = ["HOME": home.path]
        let expected = Data((address + "\n").utf8)
        #expect(try StudioPublisher.readEffectiveURL(repo, push: true, environment: env) == expected)
        try Data("[url \"redirect:\"]\npushInsteadOf = https://example.com/\n".utf8)
            .write(to: home.appendingPathComponent(".gitconfig"))
        #expect(try StudioPublisher.readEffectiveURL(repo, push: false, environment: env) == expected)
        #expect(try StudioPublisher.readEffectiveURL(repo, push: true, environment: env) == Data("redirect:demo.git\n".utf8))
    }

    @Test func publicationBoundToApprovalAndVerifiedFiles() throws {
        let prepared = try fake().prepare(files)
        #expect(prepared.repository == "HEJO-tools-private")
        #expect(try fake().revalidate(files, approved: prepared) == prepared)
        #expect(throws: StudioPublisher.Block.self) { try fake().revalidate(files, approved: nil) }
        #expect(throws: StudioPublisher.Block.self) { try fake("changed").revalidate(files, approved: prepared) }
        #expect(throws: StudioPublisher.Block.self) { try fake().prepare(files.merging(["README.md": Data()]) { a, _ in a }) }
        for fault in ["public", "remote", "history", "path", "identity", "personal", "escaped", "kind", "omitted"] {
            #expect(throws: StudioPublisher.Block.self) { try fake(fault).prepare(files) }
        }
    }
}
