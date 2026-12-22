import Foundation
import HejoCore
import Observation

/// 아티팩트 화면의 상태 하나. 메모리에만 두고 연결이 바뀌면 비운다.
@MainActor @Observable
final class ArtifactLibrary: ArtifactScreenModel {
    @ObservationIgnored weak var host: (any ArtifactHost)?

    init(host: (any ArtifactHost)?) { self.host = host }

    private(set) var phase: ArtifactPhase = .loading
    var query = ArtifactQuery()
    private(set) var items: [Artifact] = []
    private(set) var total = 0
    private(set) var belt = ArtifactBelt()
    private(set) var counts = ArtifactCounts()
    private(set) var collections: [ArtifactCollection] = []
    private(set) var hasMore = false
    var selection: Set<String>?
    var notice: ArtifactNotice?
    var gates: [ArtifactGate] { host?.artifactGates ?? [] }
    private(set) var opened: ArtifactDetail?
    private(set) var shownVersion: ArtifactContent?
    private(set) var openingID: String?
    private(set) var openError: String?
    var quote: String?
    private(set) var working: ArtifactRequest?
    var reviseLock: String? { nil }
    var editing: ArtifactEditDraft?
    private(set) var leavePending = false

    func people(in projectID: String) -> [ArtifactPerson] { host?.artifactPeople(in: projectID) ?? [] }
    func personName(_ profile: String) -> String { host?.artifactPersonName(profile) ?? profile }
    func topicChoices() async -> [ArtifactTopicChoice] { await host?.artifactTopicChoices() ?? [] }
    func canStep(_ offset: Int) -> Bool { false }
    func refresh() async {}
    func loadMore() async {}
    func open(_ id: String, version: Int?) async {}
    func close() {}
    func step(_ offset: Int) async {}
    func show(version: Int) async {}
    func content(_ id: String, version: Int) async throws -> ArtifactContent { throw CancellationError() }
    func file(_ id: String, version: Int) async throws -> (file: ArtifactFile, data: Data) { throw CancellationError() }
    func resolveLeave(discard: Bool) async {}
    func beginEditing() {}
    func cancelEditing() {}
    func saveEdit() async -> ArtifactSaveResult { .failed("") }
    func revert(to version: Int) async {}
    func perform(_ action: ArtifactBatchAction, ids: [String], collectionID: String?) async {}
    func acknowledgeAll() async {}
    func rename(_ id: String, to title: String) async -> Bool { false }
    func setDaily(_ id: String, on: Bool) async {}
    func makeCollection(_ name: String, adding ids: [String]) async -> Bool { false }
    func renameCollection(_ id: String, to name: String) async -> Bool { false }
    func deleteCollection(_ id: String) async {}
    func create(_ draft: ArtifactCreateDraft) async -> Bool { false }
    func use(_ id: String, in target: ArtifactUseTarget) async -> Bool { false }
    func retry(_ request: ArtifactRequest) async {}
    func stopRevising() async {}
    func goToTopic(_ topicID: String) async {}

    // MARK: 터미널이 부르는 것

    /// 연결 상태나 서버가 바뀌었다. `artifactServerKey`가 달라졌으면 비우고 다시 읽는다.
    func connectionChanged() async {}

    /// 서버 이벤트. 직원 답이 끝나면 목록을, 열린 것의 답이면 상세도 다시 읽는다.
    func handle(_ event: HejoEvent) {}

    /// 아티팩트 화면에서 보내는 글에 붙일 맥락과 받는 직원. 붙일 것이 없으면 `nil`.
    func outgoing(topicID: String) -> (context: ArtifactContext, profile: String)? { nil }

    /// `outgoing`을 붙인 글이 서버에 닿았다: 고른 부분을 비우고 '고치는 중'을 읽는다.
    func sent(topicID: String) {}

    /// 화면이 나타나 있는가. 보이지 않을 때도 배지 수는 맞게 둔다.
    var isVisible = false
}
