import Foundation
import CryptoKit
import SwiftUI

struct StudioPublication: Equatable, Sendable {
    let repository: String
    let remote: String
    let commit: String
    let sha256: String
}

struct StudioPublisher: Sendable {
    enum Block: Error { case unavailable, privacy, scope, changed }
    typealias Command = @Sendable (URL, [String]) throws -> Data
    let root: URL
    let owner: String
    var run: Command = Self.command

    private static func command(_ folder: URL, _ args: [String]) throws -> Data {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: args[0] == "gh" ? "/opt/homebrew/bin/gh" : "/usr/bin/git")
        task.arguments = Array(args.dropFirst())
        task.currentDirectoryURL = folder
        task.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(),
                            "GH_PROMPT_DISABLED": "1", "GH_HOST": "github.com",
                            "GIT_NO_REPLACE_OBJECTS": "1", "GIT_NO_LAZY_FETCH": "1",
                            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        try task.run()
        defer { if task.isRunning { task.terminate() } }
        let timer = Task {
            try await Task.sleep(for: .seconds(15))
            if task.isRunning { task.terminate() }
        }
        defer { timer.cancel() }
        var data = Data()
        while let bytes = try pipe.fileHandleForReading.read(upToCount: 65536), !bytes.isEmpty {
            guard data.count + bytes.count <= 2_097_152 else { throw Block.scope }
            data.append(bytes)
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Block.unavailable }
        return data
    }

    /// 소유자 이름은 번들·설정에 넣지 않고 로그인된 계정과 두 원격을 대조한다.
    static func local(root: URL) throws -> Self {
        let data = try command(root, ["gh", "api", "--method", "GET", "user", "--jq", ".login"])
        let login = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        return Self(root: root, owner: login)
    }

    static func inspect(_ data: Data) throws {
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else { throw Block.scope }
        let patterns = [
            #"/(?:Users|home)/[^/]+/"#, #"[\w.+%-]+@[\w.-]+\.[A-Za-z]{2,}"#,
            #"\b(?:10|192\.168|172\.(?:1[6-9]|2\d|3[01])|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d+\."#,
            #"(?i)(?:gh[pousr]_|github_pat_|glpat-|sk-|xox[baprs]-|AKIA|ASIA|AIza|npm_|[srp]k_(?:live|test)_|eyJ)[\w.-]{10,}"#,
            #"(?i)Bearer\s+\S+|BEGIN [A-Z ]*PRIVATE KEY|(?:password|token|cookie|secret|api[_-]?key|authorization)["']?\s*[:=]\s*\S+"#
        ]
        for pattern in patterns where text.range(of: pattern, options: .regularExpression) != nil {
            throw Block.privacy
        }
    }

    private func verify(_ name: String) throws -> String {
        let folder = root.appendingPathComponent(name)
        let id = owner + "/" + name
        let remote = "https://github.com/" + id + ".git"
        for options in [[], ["--push"]] {
            let value = try run(folder, ["git", "remote", "get-url", "--all"] + options + ["origin"])
            guard value == Data((remote + "\n").utf8) else { throw Block.scope }
        }
        struct Repo: Decodable { let nameWithOwner, visibility, url: String }
        let response = try run(root, ["gh", "repo", "view", id, "--json", "nameWithOwner,visibility,url"])
        let info = try JSONDecoder().decode(Repo.self, from: response)
        guard info.nameWithOwner == id, info.visibility == "PRIVATE", info.url + ".git" == remote else {
            throw Block.unavailable
        }
        return remote
    }

    func prepare(_ files: [String: Data]) throws -> StudioPublication {
        struct Manifest: Decodable { let kind: String }
        guard owner.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,38}/) != nil,
              let manifest = files["manifest.json"] else { throw Block.scope }
        let kind = try JSONDecoder().decode(Manifest.self, from: manifest).kind
        let destinations = ["tool": "HEJO-tools-private", "skill": "HEJO-skills-private"]
        guard let name = destinations[kind] else { throw Block.scope }
        let folder = root.appendingPathComponent(name)
        func git(_ args: String...) throws -> Data { try run(folder, ["git"] + args) }
        func head() throws -> String {
            let ref = try git("rev-parse", "--verify", "refs/heads/main")
            let value = String(decoding: ref, as: UTF8.self).trimmingCharacters(in: .newlines)
            guard value.wholeMatch(of: /[a-f0-9]{40}/) != nil else { throw Block.scope }
            return value
        }
        let commit = try head()
        guard try git("rev-parse", "--is-shallow-repository") == Data("false\n".utf8) else { throw Block.scope }
        let history = try git("rev-list", commit)
        let revisions = String(decoding: history, as: UTF8.self).split(separator: "\n").map(String.init)
        guard revisions.first == commit else { throw Block.scope }
        var seen = Set<String>()
        for revision in revisions {
            try Task.checkCancellation()
            guard revision.wholeMatch(of: /[a-f0-9]{40}/) != nil else { throw Block.scope }
            let raw = try git("cat-file", "commit", revision)
            guard let metadata = String(data: raw, encoding: .utf8) else { throw Block.scope }
            try Self.inspect(Data(metadata.replacingOccurrences(
                of: #"(?m)^((?:author|committer) [^<>\r\n]+) <user@example\.com> "#,
                with: "$1 ", options: .regularExpression
            ).utf8))
            let tree = try git("ls-tree", "-rz", revision)
            var paths = Set<String>()
            for entry in tree.split(separator: 0) {
                guard let line = String(data: entry, encoding: .utf8),
                      let match = line.wholeMatch(of: /100(?:644|755) blob ([a-f0-9]{40})\t(.+)/) else {
                    throw Block.scope
                }
                let hash = String(match.1), path = String(match.2)
                guard path.wholeMatch(of: /(?:manifest\.json|README\.md|SKILL\.md|(?:src|tests\/fake|docs)\/(?:[\w-]+\/)*[\w-]+\.(?:py|js|ts|swift|md))/) != nil,
                      paths.insert(path).inserted else { throw Block.scope }
                try Self.inspect(Data(path.utf8))
                if seen.insert(hash).inserted || revision == commit {
                    let data = try git("cat-file", "blob", hash)
                    try Self.inspect(data)
                    if revision == commit && files[path] != data { throw Block.changed }
                }
            }
            if revision == commit && paths != Set(files.keys) { throw Block.changed }
        }
        var remote = ""
        for repo in destinations.values.sorted() {
            let address = try verify(repo)
            if repo == name { remote = address }
        }
        guard try head() == commit else { throw Block.changed }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let digest = SHA256.hash(data: try encoder.encode(files)).map { String(format: "%02x", $0) }.joined()
        return StudioPublication(repository: name, remote: remote, commit: commit, sha256: digest)
    }

    func revalidate(_ files: [String: Data], approved: StudioPublication?) throws -> StudioPublication {
        guard let approved, try prepare(files) == approved else { throw Block.changed }
        return approved
    }
}

struct StudioPublishingView: View {
    let files: [String: Data]
    @SettingsLocal private var status = ""
    @SettingsLocal private var checking = false
    @SettingsLocal private var generation = UUID()

    var body: some View {
        if !files.isEmpty {
            VStack(alignment: .leading) {
                Button("비공개 저장소와 게시 파일 검사") {
                    let id = UUID()
                    generation = id
                    checking = true
                    status = "커밋과 과거 이력을 검사하고 있어요."
                    let root = URL.applicationSupportDirectory.appending(path: "HEJO/Studio/Repositories")
                    Task {
                        let result = await Task.detached { [files] in try? StudioPublisher.local(root: root).prepare(files) }.value
                        guard generation == id else { return }
                        checking = false
                        if let result {
                            status = "\(result.repository) · main · \(result.commit)\n검사 통과 · 게시 플러그인에서 별도 승인 필요 · 미전송"
                        } else {
                            status = "저장소 설정, 비공개 상태 또는 파일 검사를 확인할 수 없어 게시가 차단됐어요."
                        }
                    }
                }.disabled(checking)
                Text(verbatim: status).textSelection(.enabled)
            }
            .onChange(of: files) { generation = UUID(); status = ""; checking = false }
        }
    }
}
