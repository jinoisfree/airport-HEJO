import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 서버 대역. 결과물을 메모리에 두고 계약대로 답한다. `hold`에 걸린 응답은 `release`할 때까지 붙잡아 둔다
/// (답은 요청이 온 때의 상태로 만들므로, 늦게 풀면 '늦게 온 옛 응답'이 된다).
@MainActor
final class LibraryServerDouble: ArtifactServing {
    var stored: [Artifact] = []
    /// 판마다의 내용. 없으면 `내용 <id> <판>`.
    var texts: [String: String] = [:]
    var requests: [ArtifactRequest] = []
    var collections: [ArtifactCollection] = []
    var blocks: [String: ArtifactReviseBlock] = [:]
    var workingDetails: [String: ArtifactRequest] = [:]
    var file = (file: ArtifactFile(name: "a.pdf", mime: "application/pdf", size: 3), data: Data([1, 2, 3]))
    /// 이 말로 시작하는 요청은 이 오류로 답한다.
    var failures: [String: HejoError] = [:]
    var hold: (String) -> Bool = { _ in false }
    private(set) var calls: [String] = []
    private var waiting: [(call: String, resume: CheckedContinuation<Void, Never>)] = []

    static let notFound = HejoError.http(status: 404, ServerMessage(code: "artifact_not_found"))
    static let unsupported = HejoError.http(status: 404, ServerMessage(message: "Not Found"))
    static let offline = HejoError.connectionFailed(.refused)
    static let expired = HejoError.cursorExpired(reason: .ttl, ServerMessage(code: "cursor_expired"))
    static let broken = HejoError.internalError(ServerMessage(code: "internal_error"))
    /// 실제 409는 분류를 거쳐 `.conflict(.other, …)`로 온다.
    static func conflict(_ code: String, _ details: [String: JSONValue] = [:]) -> HejoError {
        .conflict(.other, ServerMessage(code: code, details: details))
    }

    func count(_ prefix: String) -> Int { calls.filter { $0.hasPrefix(prefix) }.count }
    func forgetCalls() { calls = [] }
    func isHolding(_ call: String) -> Bool { waiting.contains { $0.call == call } }

    func release(_ call: String) {
        guard let index = waiting.firstIndex(where: { $0.call == call }) else {
            Issue.record("붙잡아 둔 요청이 없다: \(call)")
            return
        }
        waiting.remove(at: index).resume.resume()
    }

    private func answer<Value: Sendable>(_ call: String, _ make: () throws -> Value) async throws -> Value {
        calls.append(call)
        let failure = failures.first { call.hasPrefix($0.key) }?.value
        let result = Result<Value, any Error> {
            if let failure { throw failure }
            return try make()
        }
        if hold(call) {
            await withCheckedContinuation { waiting.append((call, $0)) }
        }
        return try result.get()
    }

    private func item(_ id: String) throws -> Artifact {
        guard let item = stored.first(where: { $0.id == id }) else { throw Self.notFound }
        return item
    }

    private func content(_ artifact: Artifact, _ version: Int) -> ArtifactContent {
        ArtifactContent(
            artifactID: artifact.id, version: version, kind: artifact.kind,
            content: texts["\(artifact.id) \(version)"] ?? "내용 \(artifact.id) \(version)",
            file: artifact.file, createdAt: artifact.updatedAt)
    }

    private func detail(_ id: String) throws -> ArtifactDetail {
        let artifact = try item(id)
        return ArtifactDetail(
            artifact: artifact,
            versions: (1...artifact.version).reversed().map {
                ArtifactVersion(version: $0, origin: .agent, note: "", messageID: nil, size: 1, createdAt: artifact.updatedAt)
            },
            latest: content(artifact, artifact.version), reviseBlock: blocks[id], working: workingDetails[id])
    }

    func artifacts(_ query: ArtifactQuery, limit: Int?, after: String?) async throws -> ArtifactPage {
        var call = "list"
        if let project = query.projectID { call += " project=\(project)" }
        if let kind = query.kind { call += " kind=\(kind.rawValue)" }
        if let scope = query.scope { call += " view=\(scope.rawValue)" }
        if let collection = query.collectionID { call += " collection=\(collection)" }
        if !query.search.isEmpty { call += " q=\(query.search)" }
        if !query.profiles.isEmpty { call += " profiles=\(query.profiles.joined(separator: ","))" }
        if query.sort != .recent { call += " sort=\(query.sort.rawValue)" }
        if limit != 40 { call += " limit=\(limit.map(String.init) ?? "-")" }
        if let after { call += " after=\(after)" }
        return try await answer(call) {
            let live = stored.filter { $0.trashedAt == nil }
            var found = query.scope == .trash ? stored.filter { $0.trashedAt != nil } : live
            if query.scope == .unread { found = found.filter(\.isUnread) }
            if query.scope == .pinned { found = found.filter(\.pinned) }
            if let kind = query.kind { found = found.filter { $0.kind == kind } }
            if !query.search.isEmpty { found = found.filter { $0.title.contains(query.search) } }
            let start = after.flatMap(Int.init) ?? 0
            let end = min(found.count, start + (limit ?? 20))
            return ArtifactPage(
                items: start < end ? Array(found[start..<end]) : [],
                page: .init(limit: limit ?? 20, after: end < found.count ? String(end) : nil), total: found.count,
                counts: ArtifactCounts(all: live.count, unread: live.filter(\.isUnread).count),
                collections: collections, requests: requests)
        }
    }

    func artifact(id: String) async throws -> ArtifactDetail {
        try await answer("detail \(id)") { try detail(id) }
    }

    func artifactContent(id: String, version: Int) async throws -> ArtifactContent {
        try await answer("content \(id) \(version)") { content(try item(id), version) }
    }

    func artifactFile(id: String, version: Int) async throws -> (file: ArtifactFile, data: Data) {
        try await answer("file \(id) \(version)") { file }
    }

    func updateArtifact(id: String, title: String?, daily: Bool?) async throws -> ArtifactDetail {
        try await answer("update \(id)" + (title.map { " title=\($0)" } ?? "") + (daily.map { " daily=\($0)" } ?? "")) {
            change(id) {
                if let title { $0.title = title }
                if let daily { $0.daily = daily }
            }
            return try detail(id)
        }
    }

    func addArtifactVersion(id: String, baseVersion: Int, edit: ArtifactEdit) async throws -> ArtifactDetail {
        let what = switch edit {
        case .content(let text): "content=\(text)"
        case .revert(let version): "revert=\(version)"
        }
        return try await answer("write \(id) base=\(baseVersion) \(what)") {
            let next = try item(id).version + 1
            switch edit {
            case .content(let text): texts["\(id) \(next)"] = text
            case .revert(let version): texts["\(id) \(next)"] = content(try item(id), version).content
            }
            change(id) { $0.version = next; $0.openedVersion = next }
            return try detail(id)
        }
    }

    func batchArtifacts(_ action: ArtifactBatchAction, ids: [String], collectionID: String?) async throws -> [String] {
        let names = ids.count > 3 ? "\(ids.count)개" : ids.joined(separator: ",")
        return try await answer("batch \(action.rawValue) \(names)" + (collectionID.map { " \($0)" } ?? "")) {
            if action == .dismiss {
                requests.removeAll { ids.contains($0.messageID) && $0.state != .working }
                return ids
            }
            for id in ids {
                change(id) {
                    switch action {
                    case .open: $0.openedVersion = $0.version
                    case .pin: $0.pinned = true
                    case .unpin: $0.pinned = false
                    case .trash: $0.trashedAt = "2026-12-22T08:00:00Z"
                    case .restore: $0.trashedAt = nil
                    case .collect, .uncollect, .dismiss: break
                    }
                }
            }
            return ids.filter { id in stored.contains { $0.id == id } }
        }
    }

    func createArtifactCollection(name: String) async throws -> ArtifactCollection {
        try await answer("collection new \(name)") {
            let new = ArtifactCollection(id: "acol_new", name: name, count: 0, createdAt: "2026-12-22T08:00:00Z")
            collections.append(new)
            return new
        }
    }

    func renameArtifactCollection(id: String, name: String) async throws -> ArtifactCollection {
        try await answer("collection rename \(id) \(name)") {
            ArtifactCollection(id: id, name: name, count: 0, createdAt: "2026-12-22T08:00:00Z")
        }
    }

    func deleteArtifactCollection(id: String) async throws -> DeletedResource {
        try await answer("collection delete \(id)") {
            collections.removeAll { $0.id == id }
            return DeletedResource(id: id, deleted: true)
        }
    }

    func change(_ id: String, _ edit: (inout Artifact) -> Void) {
        guard let index = stored.firstIndex(where: { $0.id == id }) else { return }
        edit(&stored[index])
    }
}

/// 터미널 대역. 불린 동작을 적는다.
@MainActor
final class LibraryHostDouble: ArtifactHost {
    var server: LibraryServerDouble? = LibraryServerDouble()
    var artifactServerKey: String? = "서버 1"
    var isArtifactOnline = true
    var artifactGates = [ArtifactGate(id: "prj_1", code: "TWR", name: "관제실"), ArtifactGate(id: "prj_2", code: "G1", name: "여행")]
    var names = ["mira": "미라", "nova": "노바", "atlas": "아틀라스"]
    /// 새 대화를 시작하지 못했을 때의 글.
    var startProblem: String?
    var succeeds = true
    private(set) var calls: [String] = []
    private(set) var attached: [(file: PendingFile, target: ArtifactUseTarget)] = []

    var artifactServer: (any ArtifactServing)? { isArtifactOnline ? server : nil }

    func artifactPeople(in projectID: String) -> [ArtifactPerson] {
        (projectID == "prj_1" ? ["nova"] : ["mira", "nova"]).map { ArtifactPerson(profile: $0, name: names[$0] ?? $0) }
    }
    func artifactPersonName(_ profile: String) -> String { names[profile] ?? profile }
    func artifactTopicChoices() async -> [ArtifactTopicChoice] { [] }
    func showArtifactTopic(_ topicID: String) async -> Bool { calls.append("show \(topicID)"); return true }
    func leaveToTopic(_ topicID: String) async -> Bool { calls.append("leave \(topicID)"); return succeeds }
    func reconnectArtifacts() { calls.append("reconnect") }
    func startArtifactTopic(projectID: String, profile: String, text: String) async -> String? {
        calls.append("start \(projectID) \(profile) \(text)")
        return startProblem
    }
    func attachArtifact(_ file: PendingFile, to target: ArtifactUseTarget) async -> Bool {
        attached.append((file, target))
        return succeeds
    }
    func retryArtifactDelivery(_ deliveryID: String) async -> Bool { calls.append("retry \(deliveryID)"); return succeeds }
    func stopArtifactReply(topicID: String, profile: String) async -> Bool {
        calls.append("stop \(topicID) \(profile)")
        return succeeds
    }
}

/// 기다리기 대역. `pass`할 때까지 멈춘다.
@MainActor
final class LibraryPauseDouble {
    private(set) var asked: [Duration] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait(_ duration: Duration) async {
        asked.append(duration)
        await withCheckedContinuation { waiting.append($0) }
    }

    func pass() {
        let all = waiting
        waiting = []
        for one in all { one.resume() }
    }
}

/// 시험 하나의 묶음: 대역 둘과 진짜 모델.
@MainActor
struct LibraryBench {
    let host = LibraryHostDouble()
    let pauses = LibraryPauseDouble()
    let library: ArtifactLibrary
    var server: LibraryServerDouble { host.server! }

    /// `heldPauses`면 검색·이벤트의 기다림을 시험이 끝낸다.
    init(_ stored: [Artifact] = [], heldPauses: Bool = false) {
        let held = pauses
        library = ArtifactLibrary(host: host, pause: { if heldPauses { await held.wait($0) } })
        host.server!.stored = stored
    }

    /// 화면을 보이고 처음 읽기를 끝낸다.
    func appear() async {
        library.isVisible = true
        #expect(await waitUntil { library.phase == .ready })
        await settle()
        server.forgetCalls()
    }

    /// 뒤에서 도는 일이 끝나게 둔다: 새 요청이 한동안 없을 때까지.
    func settle() async {
        var last = -1
        var quiet = 0
        while quiet < 4 {
            quiet = last == server.calls.count ? quiet + 1 : 0
            last = server.calls.count
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    static func artifact(_ id: String, unread: Bool = false, version: Int = 1, kind: ArtifactKind = .document,
                         profile: String = "mira", protected: Bool = false) -> Artifact {
        var artifact = ArtifactFixtureModel.artifact(
            id, "제목 \(id)", kind, version: version, opened: unread ? version - 1 : version, profile: profile, protected: protected)
        artifact.topicID = "top_\(id)"
        return artifact
    }

    static func many(_ count: Int) -> [Artifact] { (1...count).map { artifact("a\($0)") } }

    static func completed(topic: String, artifacts: [MessageArtifact]? = nil) -> HejoEvent {
        .messageCompleted(MessageCompletedData(
            topicID: topic,
            message: Message(id: "msg_1", topicID: topic, seq: 2, authorKind: .agent, authorProfile: "mira", text: "됐어요",
                             state: .completed, createdAt: "2026-12-22T08:13:00Z", artifacts: artifacts),
            delivery: Delivery(id: "dlv_1", messageID: "msg_0", recipientProfile: "mira", topicSessionID: "ses_1", state: .done)))
    }

    static func made(_ id: String, version: Int) -> MessageArtifact {
        MessageArtifact(artifactID: id, version: version, slug: id, kind: .document, title: id)
    }
}
