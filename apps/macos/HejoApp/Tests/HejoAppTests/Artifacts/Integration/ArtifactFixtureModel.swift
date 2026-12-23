import Foundation
import HejoCore
import Observation
import Testing
@testable import HejoApp

/// 화면 시험용 모델. 고정 자료를 돌려주고 불린 동작을 `calls`에 적는다. 값은 시험이 마음대로 바꾼다.
@MainActor @Observable
final class ArtifactFixtureModel: ArtifactScreenModel {
    /// 시험의 '지금'. 자료의 시각은 모두 이보다 앞이다.
    static let now = ArtifactDate.parse("2026-12-22T08:14:00Z")!

    static func artifact(
        _ id: String, _ title: String, _ kind: ArtifactKind, version: Int = 1, opened: Int? = nil,
        project: String = "prj_2", flight: String = "HJ041", profile: String = "mira", preview: String = "",
        file: ArtifactFile? = nil, match: String? = nil, pinned: Bool = false, protected: Bool = false, daily: Bool = false,
        collections: [String] = [], trashed: String? = nil, updated: String = "2026-12-22T08:10:00Z"
    ) -> Artifact {
        Artifact(
            id: id, topicID: "top_\(flight)", projectID: project, projectName: project == "prj_1" ? "관제실" : "여행", flightCode: flight,
            profile: profile, slug: id, kind: kind, title: title, version: version, openedVersion: opened ?? version,
            preview: preview, file: file, match: match, pinned: pinned, protected: protected, daily: daily,
            collectionIDs: collections, trashedAt: trashed, createdAt: updated, updatedAt: updated)
    }

    static let document = "# 제주 3박 4일 일정표\n\n어른 둘, 렌터카 기준입니다.\n\n## 미리 할 일\n\n- 렌터카 예약 확인\n- 숲길 입장 시간 예약\n"
    static let table = "모델,무게,가격\nA 14형,1.4kg,219만\nB 13형,1.1kg,168만\n"

    static var standardItems: [Artifact] {
        [
            artifact("art_jeju", "제주 3박 4일 일정표", .document, version: 3, preview: document, pinned: true, collections: ["acol_1"]),
            artifact("art_laptop", "노트북 4종 비교", .table, flight: "HJ039", profile: "nova", preview: table, updated: "2026-12-22T07:42:00Z"),
            artifact("art_spend", "반년 지출 흐름", .web, flight: "HJ038", profile: "atlas", daily: true, updated: "2026-12-21T23:00:00Z"),
            artifact("art_room", "거실 배치도", .image, flight: "HJ031", profile: "atlas", updated: "2026-12-19T03:00:00Z"),
            artifact("art_guide", "숙소 이용 안내", .file, flight: "HJ035",
                     file: ArtifactFile(name: "guide.pdf", mime: "application/pdf", size: 1_200_000), updated: "2026-11-02T03:00:00Z"),
        ]
    }

    static func request(_ id: String, _ title: String, _ state: ArtifactRequest.State, mode: ArtifactRequest.Mode = .create,
                        artifactID: String? = nil, profile: String = "nova") -> ArtifactRequest {
        ArtifactRequest(
            messageID: id, topicID: "top_HJ042", projectID: "prj_2", projectName: "여행", flightCode: "HJ042", profile: profile,
            deliveryID: "dlv_\(id)", mode: mode, artifactID: artifactID, title: title, state: state, createdAt: "2026-12-22T08:13:00Z")
    }

    static func detail(_ artifact: Artifact, content: String) -> ArtifactDetail {
        ArtifactDetail(
            artifact: artifact,
            versions: (1...artifact.version).reversed().map {
                ArtifactVersion(version: $0, origin: $0 == 1 ? .agent : .user, note: $0 == 1 ? "처음 만듦" : "직접 고침",
                                messageID: nil, size: content.count, createdAt: artifact.updatedAt)
            },
            latest: ArtifactContent(artifactID: artifact.id, version: artifact.version, kind: artifact.kind, content: content,
                                    file: artifact.file, createdAt: artifact.updatedAt))
    }

    var calls: [String] = []

    var phase: ArtifactPhase = .ready
    var query = ArtifactQuery() { didSet { if query != oldValue { calls.append("query") } } }
    var items: [Artifact] = ArtifactFixtureModel.standardItems
    var total = 5
    var belt = ArtifactBelt()
    var counts = ArtifactCounts(
        all: 5, unread: 0, pinned: 1, daily: 1, trash: 0,
        kinds: ["document": 1, "table": 1, "web": 1, "image": 1, "file": 1],
        projects: [.init(projectID: "prj_1", name: "관제실", count: 0), .init(projectID: "prj_2", name: "여행", count: 5)])
    var collections = [ArtifactCollection(id: "acol_1", name: "제주 여행", count: 1, createdAt: "2026-12-01T00:00:00Z")]
    var hasMore = false
    var selection: Set<String>?
    var notice: ArtifactNotice?
    var gates = [ArtifactGate(id: "prj_1", code: "TWR", name: "관제실"), ArtifactGate(id: "prj_2", code: "G1", name: "여행")]
    var peopleByProject = [
        "prj_1": [ArtifactPerson(profile: "nova", name: "노바")],
        "prj_2": [ArtifactPerson(profile: "mira", name: "미라"), ArtifactPerson(profile: "atlas", name: "아틀라스")],
    ]
    var topics = [ArtifactTopicChoice(id: "top_1", projectID: "prj_2", flightCode: "HJ036", title: "분기 업무 보고", projectName: "여행")]
    var opened: ArtifactDetail?
    var shownVersion: ArtifactContent?
    var openingID: String?
    var openError: String?
    var quote: String?
    var working: ArtifactRequest?
    var reviseLock: String?
    var editing: ArtifactEditDraft?
    var leavePending = false
    /// 판별 내용. 없으면 던진다.
    var contents: [Int: ArtifactContent] = [:]
    var files: [Int: (file: ArtifactFile, data: Data)] = [:]
    var saveResult = ArtifactSaveResult.saved
    /// 이름 바꾸기·묶음·만들기·쓰기의 결과.
    var succeeds = true

    /// 하나를 열어 둔 모델.
    static func viewing(_ artifact: Artifact, content: String) -> ArtifactFixtureModel {
        let model = ArtifactFixtureModel()
        let detail = detail(artifact, content: content)
        model.opened = detail
        model.shownVersion = detail.latest
        for version in 1...artifact.version {
            var old = detail.latest
            old.version = version
            model.contents[version] = old
        }
        return model
    }

    func people(in projectID: String) -> [ArtifactPerson] { peopleByProject[projectID] ?? [] }
    func personName(_ profile: String) -> String { ["mira": "미라", "nova": "노바", "atlas": "아틀라스"][profile] ?? profile }
    func topicChoices() async -> [ArtifactTopicChoice] { topics }
    func canStep(_ offset: Int) -> Bool {
        guard let id = opened?.artifact.id, let index = items.firstIndex(where: { $0.id == id }) else { return false }
        return items.indices.contains(index + offset)
    }

    func refresh() async { calls.append("refresh") }
    func reconnect() async { calls.append("reconnect") }
    func artifacts(_ ids: [String]) async -> [Artifact] { loadedArtifacts(ids) }
    func loadMore() async { calls.append("loadMore") }
    func open(_ id: String, version: Int?) async { calls.append("open \(id)" + (version.map { " \($0)" } ?? "")) }
    func close() { calls.append("close") }
    func step(_ offset: Int) async { calls.append("step \(offset)") }
    func show(version: Int) async {
        calls.append("show \(version)")
        if let content = contents[version] { shownVersion = content }
    }
    func content(_ id: String, version: Int) async throws -> ArtifactContent {
        guard let content = contents[version] else { throw CancellationError() }
        return content
    }
    func file(_ id: String, version: Int) async throws -> (file: ArtifactFile, data: Data) {
        guard let file = files[version] else { throw CancellationError() }
        return file
    }
    func resolveLeave(discard: Bool) async {
        calls.append("resolveLeave \(discard)")
        leavePending = false
        if discard { editing = nil }
    }
    func beginEditing() {
        calls.append("beginEditing")
        guard let shownVersion else { return }
        editing = ArtifactEditDraft(artifactID: shownVersion.artifactID, kind: shownVersion.kind, baseVersion: shownVersion.version,
                                    original: shownVersion.content, text: shownVersion.content)
    }
    func cancelEditing() {
        calls.append("cancelEditing")
        if editing?.isDirty == true { leavePending = true } else { editing = nil }
    }
    func saveEdit() async -> ArtifactSaveResult {
        calls.append("saveEdit")
        if saveResult == .saved { editing = nil }
        return saveResult
    }
    func revert(to version: Int) async { calls.append("revert \(version)") }
    func perform(_ action: ArtifactBatchAction, ids: [String], collectionID: String?) async {
        calls.append("\(action.rawValue) \(ids.sorted().joined(separator: ","))" + (collectionID.map { " \($0)" } ?? ""))
    }
    func acknowledgeAll() async { calls.append("acknowledgeAll") }
    func rename(_ id: String, to title: String) async -> Bool { calls.append("rename \(id) \(title)"); return succeeds }
    func setDaily(_ id: String, on: Bool) async { calls.append("daily \(id) \(on)") }
    func makeCollection(_ name: String, adding ids: [String]) async -> Bool {
        calls.append("makeCollection \(name) \(ids.sorted().joined(separator: ","))")
        return succeeds
    }
    func renameCollection(_ id: String, to name: String) async -> Bool { calls.append("renameCollection \(id) \(name)"); return succeeds }
    func deleteCollection(_ id: String) async { calls.append("deleteCollection \(id)") }
    func create(_ draft: ArtifactCreateDraft) async -> Bool {
        calls.append("create \(draft.projectID ?? "-") \(draft.profile ?? "-") \(draft.text)")
        return succeeds
    }
    func use(_ id: String, in target: ArtifactUseTarget) async -> Bool {
        switch target {
        case .topic(let topic): calls.append("use \(id) \(topic.id)")
        case .newTopic(let projectID): calls.append("use \(id) new \(projectID)")
        }
        return succeeds
    }
    func retry(_ request: ArtifactRequest) async { calls.append("retry \(request.deliveryID)") }
    func stopRevising() async { calls.append("stopRevising") }
    func goToTopic(_ topicID: String) async { calls.append("goToTopic \(topicID)") }
}

/// 이벤트를 줄에 넣는 일(`postEvent`, `AXUIElementPerformAction`)은 돌고 있는 실행 루프를 멈춘다.
/// 시험의 주 실행 루프가 멈추면 시험 프로세스가 조용히 0으로 끝나므로, 안쪽 루프에서 불러 그 루프만 멈추게 한다.
@MainActor
func inNestedRunLoop<T>(_ body: @escaping @MainActor () -> T) -> T {
    let box = LoopResult<T>()
    RunLoop.main.perform { MainActor.assumeIsolated { box.value = body() } }
    while box.value == nil { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 1)) }
    return box.value!
}

@MainActor
private final class LoopResult<T> { var value: T? }

/// 창을 띄우는 시험이 맨 처음 부른다. 창이 받은 이벤트(키보드 종류 바뀜, 마우스 등)는 주 실행 루프를 멈추고,
/// 그러면 시험 프로세스가 남은 시험을 돌리지 않은 채 0으로 끝난다. 그렇게 끝나려 할 때만 루프를 다시 돌린다.
/// 시험이 다 끝나 부르는 종료는 비동기 작업 안에서 오므로 구별된다.
@MainActor
func keepTestLoopRunning() { _ = testLoopKeeper }

@MainActor
private let testLoopKeeper: Void = {
    atexit {
        while Thread.isMainThread, withUnsafeCurrentTask(body: { $0 == nil }) { CFRunLoopRun() }
    }
}()

/// 창을 눌러 보는 시험을 묶음이 달라도 한 번에 하나만 돌린다.
/// 어느 창이든 단추를 누르고 있는 동안에는 macOS가 다른 창의 ⌘ 단축키를 버리고, 키 창이 바뀌면 누르기가 사라진다.
struct OneWindowTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { testCase == nil ? nil : self }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await OneWindowLock.shared.take()
        do { try await function() } catch {
            await OneWindowLock.shared.release()
            throw error
        }
        await OneWindowLock.shared.release()
    }
}

extension Trait where Self == OneWindowTrait {
    static var oneWindow: Self { OneWindowTrait() }
}

private actor OneWindowLock {
    static let shared = OneWindowLock()
    private var taken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func take() async {
        if !taken { taken = true } else { await withCheckedContinuation { waiting.append($0) } }
    }

    func release() {
        if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() }
    }
}
