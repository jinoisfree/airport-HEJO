import Foundation
import HejoCore

struct StudioDevelopmentBase: Equatable, Sendable {
    let packages: [StudioPackage]
    let owner: String
    // 키가 없으면 두 번 확인한 빈 원격이다. 조회 오류는 빈 원격으로 취급하지 않는다.
    let heads: [String: String]
}

extension StudioPublisher {
    static func developmentBase() async throws -> StudioDevelopmentBase {
        try await readLocal { try $0.startDevelopment() }
    }

    func startDevelopment() throws -> StudioDevelopmentBase {
        let baseline = try catalogSnapshot()
        try checkCopies(baseline, publishing: false)
        return baseline
    }

    private func checkCopies(_ baseline: StudioDevelopmentBase, publishing: Bool = true) throws {
        guard owner == baseline.owner else { throw Block.destination }
        for name in Self.destinations.values.sorted() {
            let folder = root.appendingPathComponent(name)
            if publishing { _ = try verify(name) }
            guard try remoteHead(name) == baseline.heads[name] else { throw Block.changed }
            try cleanMain(folder, expected: baseline.heads[name])
        }
    }

    private func cleanMain(_ folder: URL, expected: String?) throws {
        func git(_ args: String...) throws -> String {
            String(decoding: try run(folder, ["git"] + args), as: UTF8.self)
        }
        let metadata = folder.appending(path: ".git")
        let manager = FileManager.default
        guard folder.resolvingSymlinksInPath().deletingLastPathComponent().path == root.resolvingSymlinksInPath().path,
              folder.resolvingSymlinksInPath().lastPathComponent == folder.lastPathComponent,
              try metadata.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isDirectory == true,
              metadata.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().appending(path: ".git").path,
              try git("rev-parse", "--show-prefix") == "\n",
              try git("symbolic-ref", "HEAD") == "refs/heads/main\n",
              try git("for-each-ref", "--format=%(objectname)", "refs/heads/main") == (expected.map { $0 + "\n" } ?? "")
        else { throw Block.changed }
        for marker in ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-apply", "rebase-merge",
                       "index.lock", "info/grafts", "info/sparse-checkout"] {
            guard !manager.fileExists(atPath: metadata.appending(path: marker).path) else { throw Block.changed }
        }
        // No local command dispatch through filters, fsmonitor, hooks or an alternate work tree.
        let keys = try git("config", "--local", "--name-only", "--list").lowercased().split(separator: "\n")
        guard !keys.contains(where: {
            ["core.hookspath", "core.fsmonitor", "core.worktree", "core.sparsecheckout",
             "commit.gpgsign", "include.path"].contains(String($0))
                || $0.hasPrefix("filter.") || $0.hasPrefix("includeif.")
        }) else { throw Block.scope }
        let hooks = metadata.appending(path: "hooks")
        if manager.fileExists(atPath: hooks.path) {
            let entries = try manager.contentsOfDirectory(atPath: hooks.path)
            guard entries.allSatisfy({ $0.hasSuffix(".sample") }) else { throw Block.scope }
        }
        guard try git("status", "--porcelain=v1", "--untracked-files=all", "--ignored").isEmpty,
              try git("ls-files", "-v").split(separator: "\n").allSatisfy({ $0.hasPrefix("H ") })
        else { throw Block.changed }
    }

    private static func objectID(_ data: Data) throws -> String {
        let id = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        guard id.wholeMatch(of: /[a-f0-9]{40}/) != nil else { throw Block.scope }
        return id
    }

    func commit(_ files: [String: Data], from baseline: StudioDevelopmentBase) throws -> StudioPublication {
        let artifact = try Self.artifact(files)
        guard let name = Self.destinations[artifact.kind] else { throw Block.scope }
        for (path, data) in files {
            try Self.inspect(Data(path.utf8))
            try Self.inspect(data)
        }
        try checkCopies(baseline)
        let parent = baseline.heads[name]
        let folder = root.appendingPathComponent(name)
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appending(path: UUID().uuidString)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: scratch) }
        let index = scratch.appending(path: "index")
        let input = scratch.appending(path: "content")
        func staged(_ args: String...) throws -> Data {
            try Self.command(folder, ["git"] + args, index: index)
        }
        // A temporary empty index excludes the developer's staging area and all guest inputs.
        for path in files.keys.sorted() {
            guard let bytes = files[path] else { throw Block.scope }
            try bytes.write(to: input, options: .atomic)
            let blob = try Self.objectID(staged("hash-object", "-w", "--no-filters", "--", input.path))
            _ = try staged("update-index", "--add", "--cacheinfo", "100644", blob, path)
        }
        let tree = try Self.objectID(staged("write-tree"))
        if let parent, try Self.objectID(run(folder, ["git", "rev-parse", parent + "^{tree}"])) == tree {
            let result = try prepare(files)
            guard result.commit == parent else { throw Block.changed }
            try checkCopies(baseline)
            return result
        }
        let parents = parent.map { ["-p", $0] } ?? []
        let id = try Self.objectID(run(folder, ["git", "commit-tree", tree] + parents + ["-m", "HEJO publication"]))
        _ = try history(folder, kind: artifact.kind, commit: id, expected: files)
        try checkCopies(baseline)
        try Task.checkCancellation()
        // Retain only a candidate ref. Cancellation or a failed CAS cannot change main or the working tree.
        let ref = StudioPublication.pendingRef(id)
        let existing = try run(folder, ["git", "for-each-ref", "--format=%(objectname)", ref])
        if existing.isEmpty {
            _ = try run(folder, ["git", "update-ref", "--no-deref", ref, id, String(repeating: "0", count: 40)])
        } else if existing != Data((id + "\n").utf8) {
            throw Block.changed
        }
        let result = try prepare(files, candidate: id)
        try checkCopies(baseline)
        return result
    }

    func approvalTarget(_ files: [String: Data], snapshot: StudioPublication,
                        baseline: StudioDevelopmentBase) throws -> StudioPublication {
        let checked = try revalidate(files, against: snapshot)
        try checkCopies(baseline)
        let parent = baseline.heads[checked.repository]
        if checked.pending {
            let folder = root.appendingPathComponent(checked.repository)
            let lineage = try run(folder, ["git", "rev-list", "--parents", "-n", "1", checked.commit])
            let expected = checked.commit + (parent.map { " " + $0 } ?? "") + "\n"
            guard lineage == Data(expected.utf8) else { throw Block.changed }
        } else if checked.commit != parent {
            throw Block.changed
        }
        return checked
    }
}
