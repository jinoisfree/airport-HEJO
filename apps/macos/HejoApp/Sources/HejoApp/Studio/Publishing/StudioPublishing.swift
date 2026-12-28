import Foundation
import CryptoKit
import SwiftUI
import HejoCore

struct StudioPublication: Equatable, Sendable {
    /// 논리 대상 키(tool, skill). 화면에는 StudioTargets.label만 쓴다.
    let target: String
    /// 소유자 정책에서 읽은 실제 저장소 이름. 로컬 작업 사본 폴더 이름으로만 쓴다.
    let repository: String
    let remote: String
    let commit: String
    let sha256: String
    var pending = false

    static func pendingRef(_ commit: String) -> String {
        "refs/hejo-studio/pending/" + commit
    }
}

/// 로컬 git·gh는 조회·검사·후보 커밋 작성에만 쓴다. 이 형식에는 원격으로 보내는(push) 경로가 없다.
/// 실제 푸시는 사용자가 최종 버튼을 눌러 이 맥이 서명한 /studio/approvals로만 일어난다.
struct StudioPublisher: Sendable {
    enum Block: Error { case unavailable, privacy, scope, changed, destination, policy }
    typealias Command = @Sendable (URL, [String]) throws -> Data
    let root: URL
    let owner: String
    /// 논리 키(tool, skill) → 소유자 정책의 실제 저장소 이름. 없으면 Block.policy로 차단한다.
    var targets: [String: String] = [:]
    var run: Command = Self.command
    var effectiveURL: @Sendable (URL, Bool) throws -> Data = { folder, push in
        try Self.readEffectiveURL(folder, push: push, environment: ProcessInfo.processInfo.environment)
    }

    // 설정을 상속하는 프로세스는 주소 조회만 허용한다. 전송과 인증은 수행하지 않는다.
    static func readEffectiveURL(_ folder: URL, push: Bool, environment: [String: String]) throws -> Data {
        let args = ["git", "remote", "get-url", "--all"] + (push ? ["--push"] : []) + ["origin"]
        var env = environment.filter { key, _ in
            ["HOME", "XDG_CONFIG_HOME", "GIT_CONFIG", "GIT_CONFIG_PARAMETERS"].contains(key)
                || key.hasPrefix("GIT_CONFIG_")
        }
        env["PATH"] = "/usr/bin:/bin"
        env["GIT_TERMINAL_PROMPT"] = "0"
        return try execute(folder, args, environment: env)
    }

    static func command(_ folder: URL, _ args: [String]) throws -> Data {
        try command(folder, args, index: nil)
    }

    static func command(_ folder: URL, _ args: [String], index: URL?) throws -> Data {
        try Task.checkCancellation()
        var environment = [
            "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(),
            "GH_PROMPT_DISABLED": "1", "GH_HOST": "github.com", "GIT_TERMINAL_PROMPT": "0",
            "GIT_NO_REPLACE_OBJECTS": "1", "GIT_NO_LAZY_FETCH": "1",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_OPTIONAL_LOCKS": "0", "GIT_AUTHOR_NAME": "HEJO", "GIT_COMMITTER_NAME": "HEJO",
            "GIT_AUTHOR_EMAIL": "user@example.com", "GIT_COMMITTER_EMAIL": "user@example.com"
        ]
        environment["GIT_INDEX_FILE"] = index?.path
        return try execute(folder, args, environment: environment)
    }

    /// 원격에 쓰는 명령은 실행하지 않는다. gh는 GET 조회와 repo view만, git은 전송 명령을 거절한다.
    static func readOnly(_ args: [String]) -> Bool {
        guard let tool = args.first, args.count > 1 else { return false }
        switch tool {
        case "git":
            let verb = args[1]
            return !["push", "send-pack", "http-push", "receive-pack", "fetch", "pull", "clone", "submodule",
                     "-c", "--exec-path", "-C", "--git-dir", "--work-tree"].contains(verb)
                && !verb.hasPrefix("-") && !args.dropFirst().contains("push")
        case "gh":
            return args.prefix(4) == ["gh", "api", "--method", "GET"] || args.prefix(3) == ["gh", "repo", "view"]
        default:
            return false
        }
    }

    private static func execute(_ folder: URL, _ args: [String], environment: [String: String]) throws -> Data {
        guard readOnly(args) else { throw Block.scope }
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: args[0] == "gh" ? "/opt/homebrew/bin/gh" : "/usr/bin/git")
        task.arguments = Array(args.dropFirst())
        task.currentDirectoryURL = folder
        task.environment = environment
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
    /// 실제 저장소 이름은 소스에 두지 않고 소유자 관리 정책(StudioTargetDirectory)에서만 읽는다.
    static func local(root: URL, directory: any StudioTargetDirectory = StudioTargets.directory) throws -> Self {
        let targets = StudioTargets.packageKeys.reduce(into: [String: String]()) { $0[$1] = directory.repositoryName(for: $1) }
        let publisher = Self(root: root, owner: "", targets: targets)
        _ = try publisher.packageTargets()
        let data = try command(root, ["gh", "api", "--method", "GET", "user", "--jq", ".login"])
        let login = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        return Self(root: root, owner: login, targets: targets)
    }

    /// 두 비공개 패키지 대상(skill, tool 순)의 실제 저장소 이름. 하나라도 없거나 겹치면 차단한다.
    func packageTargets() throws -> [(key: String, repository: String)] {
        let pairs = try StudioTargets.packageKeys.map { key in
            guard let name = targets[key], StudioTargets.isRepositoryName(name) else { throw Block.policy }
            return (key: key, repository: name)
        }
        guard Set(pairs.map(\.repository)).count == pairs.count else { throw Block.policy }
        return pairs
    }

    func repository(for key: String) throws -> String {
        guard let pair = try packageTargets().first(where: { $0.key == key }) else { throw Block.scope }
        return pair.repository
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

    func verify(_ name: String, publishing: Bool = true) throws -> String {
        guard owner.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,38}/) != nil else { throw Block.scope }
        let folder = root.appendingPathComponent(name)
        let id = owner + "/" + name
        let remote = "https://github.com/" + id + ".git"
        for options in publishing ? [[], ["--push"]] : [[String]()] {
            let value = try run(folder, ["git", "remote", "get-url", "--all"] + options + ["origin"])
            guard value == Data((remote + "\n").utf8),
                  try effectiveURL(folder, options.contains("--push")) == value else { throw Block.destination }
        }
        struct Repo: Decodable { let nameWithOwner, visibility, url: String }
        let response = try run(root, ["gh", "repo", "view", id, "--json", "nameWithOwner,visibility,url"])
        let info = try JSONDecoder().decode(Repo.self, from: response)
        guard info.nameWithOwner == id, info.visibility == "PRIVATE", info.url + ".git" == remote else {
            throw Block.unavailable
        }
        return remote
    }

    private static func allowedPath(_ path: String) -> Bool {
        path.utf8.count <= 240 && path.utf8.allSatisfy { $0 < 128 }
            && path.wholeMatch(of: /(?:manifest\.json|README\.md|SKILL\.md|(?:src|tests\/fake|docs)\/(?:[\w-]+\/)*[\w-]+\.(?:py|js|ts|swift|md))/) != nil
    }

    private static func manifestKind(_ data: Data) throws -> String {
        let name = #"[A-Za-z0-9][A-Za-z0-9_.-]{0,99}"#
        let version = #"[0-9]{1,12}(?:\.[0-9]{1,12}){2}"#
        func matches(_ value: String, _ pattern: String) -> Bool {
            value.range(of: #"\A"# + pattern + #"\z"#, options: .regularExpression) != nil
        }
        func validList(_ values: [String], _ check: (String) -> Bool) -> Bool {
            values.count <= 256 && Set(values.map { Data($0.utf8) }).count == values.count
                && values.allSatisfy(check)
        }
        // JSONSerialization은 중복 키를 합친다. 객체가 하나뿐인 규격이라 문자열 밖의
        // 키 구분자 수와 파싱한 키 수를 대조하면 이스케이프한 중복 키도 걸러진다.
        var quoted = false, escaped = false, separators = 0
        for byte in data {
            if escaped { escaped = false }
            else if byte == 0x5c { escaped = true }
            else if byte == 0x22 { quoted.toggle() }
            else if byte == 0x3a && !quoted { separators += 1 }
        }
        // commit과 sha256은 게시본을 검사한 뒤에만 결정된다.
        guard !data.starts(with: [0xef, 0xbb, 0xbf]),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              separators == fields.count,
              fields.count == 8, let kind = fields["kind"] as? String,
              let package = fields["name"] as? String, matches(package, name),
              let release = fields["version"] as? String, matches(release, version),
              let description = fields["description"] as? String,
              description.unicodeScalars.count <= 4096, !description.utf8.contains(0),
              let features = fields["features"] as? [String],
              validList(features, { (1...256).contains($0.unicodeScalars.count) && !$0.utf8.contains(0) }),
              let dependencies = fields["dependencies"] as? [String],
              validList(dependencies, { matches($0, "(?:tool|skill):" + name + "@" + version) }),
              !dependencies.contains("\(kind):\(package)@\(release)"),
              let service = fields["service"] as? String, let scopes = fields["scopes"] as? [String],
              validList(scopes, { matches($0, name) }),
              service.isEmpty ? scopes.isEmpty : matches(service, name) else { throw Block.scope }
        try inspect(JSONSerialization.data(withJSONObject: fields, options: .withoutEscapingSlashes))
        return kind
    }

    static func artifact(_ files: [String: Data]) throws -> (kind: String, digest: String) {
        guard files.count <= 128, let manifest = files["manifest.json"] else { throw Block.scope }
        var paths = Set<String>()
        var canonical = Data("{".utf8)
        var hasSource = false, hasSkill = false
        // bridge._canonical의 키 순서는 숫자 비교나 로케일을 적용하지 않는다.
        // 허용된 ASCII 경로와 base64에는 JSON 이스케이프가 필요한 문자가 없다.
        for path in files.keys.sorted() {
            guard allowedPath(path), paths.insert(path.lowercased()).inserted,
                  let data = files[path], data.count <= 512 * 1024 else { throw Block.scope }
            if path == "SKILL.md" || (path.hasPrefix("src/") && !path.hasSuffix(".md")),
               let text = String(data: data, encoding: .utf8),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if path == "SKILL.md" { hasSkill = true } else { hasSource = true }
            }
            if paths.count > 1 { canonical.append(0x2c) }
            canonical.append(contentsOf: #""\#(path)":"\#(data.base64EncodedString())""#.utf8)
            guard canonical.count < 1024 * 1024 else { throw Block.scope }
        }
        canonical.append(0x7d)
        let kind = try manifestKind(manifest)
        guard (kind == "skill" && hasSkill) || (kind == "tool" && hasSource) else {
            throw Block.scope
        }
        return (kind, SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined())
    }

    private static var repositories: URL {
        URL.applicationSupportDirectory.appending(path: "HEJO/Studio/Repositories")
    }

    func prepare(_ files: [String: Data], candidate: String? = nil) throws -> StudioPublication {
        guard owner.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,38}/) != nil else { throw Block.scope }
        let (kind, digest) = try Self.artifact(files)
        let name = try repository(for: kind)
        let folder = root.appendingPathComponent(name)
        func git(_ args: String...) throws -> Data { try run(folder, ["git"] + args) }
        if let candidate, candidate.wholeMatch(of: /[a-f0-9]{40}/) == nil { throw Block.scope }
        let source = candidate.map(StudioPublication.pendingRef) ?? "refs/heads/main"
        func head() throws -> String {
            let ref = try git("rev-parse", "--verify", source)
            let value = String(decoding: ref, as: UTF8.self).trimmingCharacters(in: .newlines)
            guard value.wholeMatch(of: /[a-f0-9]{40}/) != nil else { throw Block.scope }
            return value
        }
        let commit = try head()
        if let candidate, commit != candidate { throw Block.changed }
        _ = try history(folder, kind: kind, commit: commit, expected: files)
        var remote = ""
        for target in try packageTargets() {
            let address = try verify(target.repository)
            if target.key == kind { remote = address }
        }
        guard try head() == commit else { throw Block.changed }
        return StudioPublication(target: kind, repository: name, remote: remote, commit: commit, sha256: digest,
                                 pending: candidate != nil)
    }

    func history(_ folder: URL, kind: String, commit: String,
                         expected files: [String: Data]?) throws -> [StudioPackage] {
        func git(_ args: String...) throws -> Data { try run(folder, ["git"] + args) }
        var packages = [StudioPackage]()
        guard try git("rev-parse", "--is-shallow-repository") == Data("false\n".utf8) else { throw Block.scope }
        let history = try git("rev-list", commit)
        let revisions = String(decoding: history, as: UTF8.self).split(separator: "\n").map(String.init)
        guard revisions.first == commit, files != nil || revisions.count <= 512 else { throw Block.scope }
        let included = Set(revisions)
        var seen = Set<String>()
        for revision in revisions {
            try Task.checkCancellation()
            guard revision.wholeMatch(of: /[a-f0-9]{40}/) != nil else { throw Block.scope }
            let raw = try git("cat-file", "commit", revision)
            guard let metadata = String(data: raw, encoding: .utf8),
                  let split = metadata.range(of: "\n\n") else { throw Block.scope }
            let headers = metadata[..<split.lowerBound].split(separator: "\n")
            for parent in headers where parent.hasPrefix("parent ") {
                guard included.contains(String(parent.dropFirst(7))) else { throw Block.scope }
            }
            for role in ["author", "committer"] {
                let values = headers.filter { $0.hasPrefix(role + " ") }
                guard values.count == 1,
                      values[0].dropFirst(role.count + 1).wholeMatch(of: /HEJO <user@example\.com> [0-9]+ [+-][0-9]{4}/) != nil
                else { throw Block.privacy }
            }
            let other = headers.filter { !$0.hasPrefix("author ") && !$0.hasPrefix("committer ") }
            try Self.inspect(Data((other.joined(separator: "\n") + metadata[split.lowerBound...]).utf8))
            let tree = try git("ls-tree", "-rz", revision)
            var paths = Set<String>()
            var bundle = [String: Data]()
            var size = 0
            for entry in tree.split(separator: 0) {
                guard let line = String(data: entry, encoding: .utf8),
                      let match = line.wholeMatch(of: /100(?:644|755) blob ([a-f0-9]{40})\t(.+)/) else {
                    throw Block.scope
                }
                let hash = String(match.1), path = String(match.2)
                guard Self.allowedPath(path), paths.insert(path).inserted else { throw Block.scope }
                try Self.inspect(Data(path.utf8))
                if files == nil || seen.insert(hash).inserted || revision == commit || path == "manifest.json" {
                    let data = try git("cat-file", "blob", hash)
                    try Self.inspect(data)
                    if path == "manifest.json", try Self.manifestKind(data) != kind { throw Block.scope }
                    if let files {
                        if revision == commit && files[path] != data { throw Block.changed }
                    } else {
                        size += data.count
                        guard size <= 1 << 20, paths.count <= 128 else { throw Block.scope }
                        bundle[path] = data
                    }
                }
            }
            if let files {
                if revision == commit && paths != Set(files.keys) { throw Block.changed }
            } else if !bundle.isEmpty {
                packages.append(try Self.package(bundle, commit: revision))
            }
        }
        return packages
    }

    private static func package(_ files: [String: Data], commit: String) throws -> StudioPackage {
        let artifact = try artifact(files)
        guard let data = files["manifest.json"],
              var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Block.scope }
        fields["commit"] = commit
        fields["sha256"] = artifact.digest
        return try JSONDecoder().decode(StudioPackage.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    // 검색어와 프로필은 원격으로 보내지 않는다. 원격에 있는 객체가 로컬에 없으면 조회 실패다.
    func remoteHead(_ name: String) throws -> String? {
        _ = try verify(name, publishing: false)
        let endpoint = "repos/" + owner + "/" + name
        func read(_ suffix: String) throws -> Data {
            try run(root, ["gh", "api", "--method", "GET", endpoint + suffix])
        }
        struct Branch: Decodable { let name: String }
        if try JSONDecoder().decode([Branch].self, from: read("/branches?per_page=1")).isEmpty { return nil }
        struct Ref: Decodable {
            struct Object: Decodable { let type, sha: String }
            let ref: String
            let object: Object
        }
        let result = try JSONDecoder().decode(Ref.self, from: read("/git/ref/heads/main"))
        guard result.ref == "refs/heads/main", result.object.type == "commit",
              result.object.sha.wholeMatch(of: /[a-f0-9]{40}/) != nil else { throw Block.destination }
        return result.object.sha
    }

    func catalog() throws -> [StudioPackage] {
        try catalogSnapshot().packages
    }

    func catalogSnapshot() throws -> StudioDevelopmentBase {
        var items = [StudioPackage]()
        // heads의 키는 논리 대상(tool, skill)이다.
        var heads = [(String, String?)]()
        let targets = try packageTargets()
        for (kind, name) in targets {
            try Task.checkCancellation()
            let head = try remoteHead(name)
            heads.append((kind, head))
            if let head {
                items += try history(root.appendingPathComponent(name), kind: kind, commit: head, expected: nil)
            }
        }
        for ((_, name), (_, head)) in zip(targets, heads) {
            guard try remoteHead(name) == head else { throw Block.changed }
        }
        return StudioDevelopmentBase(packages: items, owner: owner,
                                     heads: Dictionary(uniqueKeysWithValues: heads).compactMapValues { $0 })
    }

    static func readLocal<T: Sendable>(_ action: @escaping @Sendable (Self) throws -> T) async throws -> T {
        try Task.checkCancellation()
        let worker = Task.detached { try action(local(root: repositories)) }
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: { worker.cancel() }
    }

    static func remoteCatalog() async throws -> [StudioPackage] {
        try await readLocal { try $0.catalog() }
    }

    func published(_ files: [String: Data], snapshot: StudioPublication) throws -> StudioPackage {
        let checked = try revalidate(files, against: snapshot)
        let ref = "refs/heads/main"
        let response = try run(root.appendingPathComponent(checked.repository),
                               ["git", "ls-remote", "origin", ref])
        guard response == Data("\(checked.commit)\t\(ref)\n".utf8),
              try remoteHead(checked.repository) == checked.commit else { throw Block.changed }
        return try Self.package(files, commit: checked.commit)
    }

    static func publishedPackage(_ files: [String: Data], snapshot: StudioPublication) async throws -> StudioPackage {
        try await readLocal { try $0.published(files, snapshot: snapshot) }
    }

    func revalidate(_ files: [String: Data], approved: StudioPublication?) throws -> StudioPublication {
        guard let approved else { throw Block.changed }
        return try revalidate(files, against: approved)
    }

    func revalidate(_ files: [String: Data], against snapshot: StudioPublication) throws -> StudioPublication {
        guard try prepare(files, candidate: snapshot.pending ? snapshot.commit : nil) == snapshot else {
            throw Block.changed
        }
        return snapshot
    }
}

struct StudioPublishingView: View {
    @ObservedObject var model: AgentSettingsModel
    let files: [String: Data]
    var baseline: StudioDevelopmentBase? = nil
    @SettingsLocal private var status = ""
    @SettingsLocal private var checking = false
    @SettingsLocal private var generation = UUID()
    @SettingsLocal private var snapshot: StudioPublication? = nil
    @SettingsLocal private var worker: Task<Void, Never>? = nil

    var body: some View {
        if !files.isEmpty {
            VStack(alignment: .leading) {
                Button(snapshot == nil ? (baseline == nil ? "기존 게시본 검사" : "검사 후 로컬 후보 커밋 만들기") : "승인 전 게시 대상 다시 검사") {
                    let id = UUID()
                    generation = id
                    checking = true
                    status = "커밋과 과거 이력을 검사하고 있어요."
                    worker = Task { [files, baseline, snapshot] in
                        let result: Result<StudioPublication, Error>
                        do {
                            result = .success(try await StudioPublisher.readLocal { publisher in
                                if let baseline {
                                    if let snapshot {
                                        return try publisher.approvalTarget(files, snapshot: snapshot, baseline: baseline)
                                    }
                                    return try publisher.commit(files, from: baseline)
                                }
                                if let snapshot { return try publisher.revalidate(files, against: snapshot) }
                                return try publisher.prepare(files)
                            })
                        } catch { result = .failure(error) }
                        guard generation == id, !Task.isCancelled else { return }
                        checking = false
                        self.snapshot = nil
                        switch result {
                        case .success(let checked):
                            self.snapshot = checked
                            status = "\(StudioTargets.label(for: checked.target) ?? checked.target) · \(checked.remote) · main · \(checked.commit)\nSHA-256  \(checked.sha256)\n검사 통과 · 공식 승인 플러그인 연결을 확인할 수 없어 미전송"
                        case .failure(StudioPublisher.Block.policy):
                            status = "소유자 정책에 게시 대상 저장소가 지정되지 않아 게시를 차단했어요."
                        case .failure(StudioPublisher.Block.destination):
                            status = "Git의 실제 조회 또는 푸시 주소가 지정된 저장소와 달라 게시를 차단했어요."
                        case .failure(StudioPublisher.Block.changed):
                            status = "작업 사본이나 원격이 개발 기준과 달라졌어요. 미커밋 변경과 main 동기화 상태를 확인해 주세요."
                        case .failure:
                            status = "저장소 설정, 비공개 상태 또는 파일 검사를 확인할 수 없어 게시가 차단됐어요."
                        }
                    }
                }.disabled(checking)
                Text(verbatim: status).textSelection(.enabled)
                if let snapshot {
                    StudioRegistrationView(model: model, files: files, snapshot: snapshot)
                        .id(model.selection)
                        .disabled(checking)
                }
            }
            .onChange(of: files) { reset() }
            .onChange(of: baseline) { reset() }
            .onChange(of: model.selection) { reset() }
            .onDisappear { reset() }
        }
    }

    private func reset() {
        worker?.cancel()
        worker = nil
        generation = UUID()
        status = ""
        checking = false
        snapshot = nil
    }
}
