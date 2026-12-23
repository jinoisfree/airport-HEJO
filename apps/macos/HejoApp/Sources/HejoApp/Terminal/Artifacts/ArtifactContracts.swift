import AppKit
import HejoCore
import Observation
import SwiftUI

// 아티팩트 화면의 여러 부분이 함께 쓰는 약속. 화면은 `ArtifactScreenModel`만 보고, 실제 구현은 `ArtifactLibrary` 하나다.
// 내용은 메모리에만 둔다(사용자가 저장한 파일 제외).

/// 계약 3절의 한도(글자 수는 유니코드 스칼라로 센다).
enum ArtifactLimits {
    static let content = 100_000
    static let title = 120
    static let collectionName = 60
    static let quote = 4_000
    static let search = 200
    static let batch = 100
    static let trashDays = 30

    static func count(_ text: String) -> Int { text.unicodeScalars.count }
}

/// 결과물이 놓이는 종이. 밝은 화면과 어두운 화면에서 같다(시안의 `.sheet`).
enum ArtifactPaper {
    static let width: CGFloat = 720
    static let padding: CGFloat = 48
    static let background: UInt32 = 0xFBFAF7
    static let ink: UInt32 = 0x23262D
    static let dim: UInt32 = 0x5C626E
    static let rule: UInt32 = 0xDCD9D0
    static let headerFill: UInt32 = 0xF0EEE7
    static let link: UInt32 = 0x2A5DB0
    static let addedFill: UInt32 = 0xD6F0DF
    static let removedFill: UInt32 = 0xF8DAD6
    static let zoomRange: ClosedRange<Int> = 50...200
}

// MARK: 상태

enum ArtifactPhase: Equatable {
    case loading
    case ready
    /// 연결이 끊겼다. 이미 불러온 것은 남아 있다.
    case offline
    /// 서버가 이 기능을 모른다(옛 플러그인).
    case unsupported
    case failed(String)
}

/// 수하물 벨트에 올라온 것. 거르지 않은 전체 보기에서만 채워진다.
struct ArtifactBelt: Equatable {
    /// 아직 안 열어 본 결과물.
    var unread: [Artifact] = []
    /// 만드는 중·실패·결과물 없음.
    var requests: [ArtifactRequest] = []

    var isEmpty: Bool { unread.isEmpty && requests.isEmpty }
}

/// 화면 아래에 잠깐 뜨는 알림. `undo`가 있으면 '되돌리기' 단추가 붙는다.
struct ArtifactNotice: Identifiable {
    let id = UUID()
    var text: String
    var undo: (@MainActor () async -> Void)?

    init(_ text: String, undo: (@MainActor () async -> Void)? = nil) {
        self.text = text
        self.undo = undo
    }
}

enum ArtifactSaveResult: Equatable {
    case saved
    /// 그 사이 새 판이 생겼다. 쓰던 글은 그대로 둔다.
    case conflict(latest: Int)
    /// 직원이 고치는 중이다.
    case busy
    case failed(String)
}

/// 직접 고치는 중인 글. 저장이 실패하거나 목록을 다시 읽어도 남는다.
struct ArtifactEditDraft: Equatable {
    var artifactID: String
    var kind: ArtifactKind
    /// 이 글의 바탕이 된 판.
    var baseVersion: Int
    var original: String
    var text: String

    var isDirty: Bool { text != original }
    var overLimit: Int { max(0, ArtifactLimits.count(text) - ArtifactLimits.content) }
}

/// '새로 만들기' 창의 내용. 창을 닫거나 실패해도 남는다.
struct ArtifactCreateDraft: Equatable {
    var text = ""
    var profile: String?
    var projectID: String?
}

/// GATES의 한 줄.
struct ArtifactGate: Identifiable, Equatable {
    /// 프로젝트 id.
    var id: String
    /// `TWR`, `G1` …
    var code: String
    var name: String
}

struct ArtifactPerson: Identifiable, Equatable {
    var profile: String
    var name: String
    var id: String { profile }
}

/// '어느 대화에서 쓸까요?'의 한 줄.
struct ArtifactTopicChoice: Identifiable, Equatable {
    var id: String
    var projectID: String
    var flightCode: String
    var title: String
    var projectName: String
}

enum ArtifactUseTarget: Equatable {
    case topic(ArtifactTopicChoice)
    case newTopic(projectID: String)
}

// MARK: 화면 모델

/// 아티팩트 화면이 읽고 부르는 것 전부. 결과 문구는 구현이 `notice`에 넣으므로 화면은 다시 알리지 않는다.
@MainActor
protocol ArtifactScreenModel: AnyObject, Observable {
    // 목록
    var phase: ArtifactPhase { get }
    /// 바꾸면 처음부터 다시 읽는다(검색은 입력이 멎은 뒤).
    var query: ArtifactQuery { get set }
    /// 벨트에 있는 것을 뺀 목록. 서버가 준 순서 그대로다.
    var items: [Artifact] { get }
    var total: Int { get }
    var belt: ArtifactBelt { get }
    var counts: ArtifactCounts { get }
    var collections: [ArtifactCollection] { get }
    var hasMore: Bool { get }
    /// `nil`이면 고르는 중이 아니다.
    var selection: Set<String>? { get set }
    var notice: ArtifactNotice? { get set }

    // 이름
    /// GATES 순서(관제실이 앞).
    var gates: [ArtifactGate] { get }
    /// 그 게이트에서 만들기를 맡길 수 있는 직원.
    func people(in projectID: String) -> [ArtifactPerson]
    func personName(_ profile: String) -> String
    /// 다른 대화에서 쓰기의 최근 대화(보관·고객·금융 제외).
    func topicChoices() async -> [ArtifactTopicChoice]

    // 열어 보기
    var opened: ArtifactDetail? { get }
    /// 지금 보고 있는 판의 내용.
    var shownVersion: ArtifactContent? { get }
    /// 여는 중이면 그 id.
    var openingID: String? { get }
    var openError: String? { get }
    /// 직원에게 고쳐 달라고 할 부분(끌어 고른 글).
    var quote: String? { get set }
    /// 열린 것을 직원이 고치는 중인 요청.
    var working: ArtifactRequest? { get }
    /// 고치기를 부탁할 수 없는 이유. 없으면 `nil`.
    var reviseLock: String? { get }
    /// 이전(-1)·다음(+1) 것이 있는가.
    func canStep(_ offset: Int) -> Bool

    func refresh() async
    /// 끊긴 연결을 다시 잇는다.
    func reconnect() async
    func loadMore() async
    /// 그 id들의 지금 정보. 화면에 불러오지 않은 것은 서버에서 읽고, 읽지 못한 것은 뺀다.
    func artifacts(_ ids: [String]) async -> [Artifact]
    /// `version`이 `nil`이면 최신 판.
    func open(_ id: String, version: Int?) async
    func close()
    func step(_ offset: Int) async
    func show(version: Int) async
    /// 한 판의 내용(판 비교, 미리보기, 내보내기). 다시 부르면 메모리의 것을 준다.
    func content(_ id: String, version: Int) async throws -> ArtifactContent
    func file(_ id: String, version: Int) async throws -> (file: ArtifactFile, data: Data)

    // 직접 고치기
    /// 고치는 중인 글. `nil`이면 고치는 중이 아니다.
    var editing: ArtifactEditDraft? { get set }
    /// 쓰던 글이 있는데 다른 곳으로 가려 했다. 화면이 확인창을 띄우고 `resolveLeave`를 부른다.
    var leavePending: Bool { get }
    /// `true`면 쓰던 글을 버리고 가려던 곳으로 간다.
    func resolveLeave(discard: Bool) async
    /// 최신 문서·표를 고치기 시작한다.
    func beginEditing()
    /// 고치기를 그만둔다. 쓰던 글이 있으면 `leavePending`이 된다.
    func cancelEditing()
    /// `editing`의 글을 다음 판으로 저장한다. 성공하면 `editing`이 비고, 실패하면 그대로 남는다.
    func saveEdit() async -> ArtifactSaveResult
    func revert(to version: Int) async

    // 처리
    /// `collect`·`uncollect`는 `collectionID`가 필요하다. `dismiss`의 `ids`는 요청의 메시지 id다.
    func perform(_ action: ArtifactBatchAction, ids: [String], collectionID: String?) async
    /// 벨트의 '모두 확인함': 안 열어 본 것과 끝난 요청(실패·결과물 없음)을 비운다.
    func acknowledgeAll() async
    func rename(_ id: String, to title: String) async -> Bool
    func setDaily(_ id: String, on: Bool) async
    func makeCollection(_ name: String, adding ids: [String]) async -> Bool
    func renameCollection(_ id: String, to name: String) async -> Bool
    func deleteCollection(_ id: String) async

    // 만들기와 다시 쓰기
    /// 새 대화를 시작한다. 성공하면 벨트에 '만드는 중'이 뜬다.
    func create(_ draft: ArtifactCreateDraft) async -> Bool
    /// 고른 대화의 입력창에 파일로 붙이고 그 대화로 간다. 보내지는 않는다.
    func use(_ id: String, in target: ArtifactUseTarget) async -> Bool
    func retry(_ request: ArtifactRequest) async
    func stopRevising() async
    /// 그 대화를 채팅 화면에서 연다.
    func goToTopic(_ topicID: String) async
}

extension ArtifactScreenModel {
    func open(_ id: String) async { await open(id, version: nil) }
    func perform(_ action: ArtifactBatchAction, ids: [String]) async { await perform(action, ids: ids, collectionID: nil) }
    /// 지금 최신 판을 보고 있는가.
    var showsLatest: Bool { opened.map { $0.artifact.version == shownVersion?.version } ?? false }
}

// MARK: 화면 상태

/// 떠 있는 창.
enum ArtifactDialog: Equatable {
    case create
    case rename(Artifact)
    case newCollection(adding: [String])
    case renameCollection(ArtifactCollection)
    case deleteCollection(ArtifactCollection)
    case use(Artifact)
}

/// 화면만 아는 상태(보기 방식, 떠 있는 창, 오른쪽 탭). 메뉴를 오가도 남는다.
@MainActor @Observable
final class ArtifactScreenState {
    enum Side: String, CaseIterable { case chat, versions, info }

    /// 출발 안내판 목록으로 보기.
    var board = false
    var beltExpanded = true
    /// 이번에 벨트가 미끄러져 들어오는 움직임을 이미 보였는가.
    var beltPlayed = false
    var dialog: ArtifactDialog?
    /// 새로 만들기 창의 쓰던 글.
    var create = ArtifactCreateDraft()
    /// 올리면 검색칸으로 커서가 간다(`/` 키).
    var searchFocusRequest = 0

    // 열어 보기
    var side: Side = .chat
    var wide = false
    var zoom = 100
    /// 웹페이지의 코드 보기.
    var showsCode = false
    /// 비교하는 판(바로 앞 판과). `nil`이면 비교하지 않는다.
    var comparing: Int?

    /// 다른 것을 열거나 목록으로 돌아갈 때.
    func resetViewer() {
        zoom = 100
        showsCode = false
        comparing = nil
    }
}

// MARK: 이름과 그림

extension ArtifactKind {
    /// 거르기 탭의 순서.
    static let listed: [ArtifactKind] = [.document, .table, .web, .image, .file]

    var name: String {
        switch self {
        case .document: "문서"
        case .table: "표"
        case .web: "웹페이지"
        case .image: "그림"
        case .file: "파일"
        case .unknown: "알 수 없음"
        }
    }

    var symbol: String {
        switch self {
        case .document: "doc.text"
        case .table: "tablecells"
        case .web: "globe"
        case .image: "photo"
        case .file: "paperclip"
        case .unknown: "questionmark.square"
        }
    }
}

extension ArtifactFile {
    /// 화면에 쓰는 짧은 형식 이름.
    var formatName: String {
        switch (name as NSString).pathExtension.lowercased() {
        case "xlsx": "Excel"
        case "docx": "Word"
        case "md": "마크다운"
        case "txt": "글"
        case "": "파일"
        case let ext: ext.uppercased()
        }
    }

    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

extension Artifact {
    /// 카드·목록의 종류 표시. 파일은 형식 이름.
    var kindName: String { file?.formatName ?? kind.name }
}

/// 날짜 표시: 방금, n분 전, 오늘은 시각, 지난 7일은 요일, 그 밖은 월·일.
enum ArtifactDate {
    enum Group: Equatable { case today, week, month(year: Int, month: Int) }

    static func text(_ iso: String, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        guard let date = parse(iso) else { return "" }
        let gap = now.timeIntervalSince(date)
        if gap < 60 { return "방금" }
        if gap < 3600 { return "\(Int(gap / 60))분 전" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = timeZone
        switch group(iso, now: now, timeZone: timeZone) {
        case .today: formatter.dateFormat = "a h:mm"
        case .week: formatter.dateFormat = "EEEE"
        default:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            formatter.dateFormat = sameYear ? "M월 d일" : "yyyy년 M월 d일"
        }
        return formatter.string(from: date)
    }

    /// 목록을 나누는 묶음: 오늘, 이번 주(지난 7일), 그 밖은 달마다.
    static func group(_ iso: String, now: Date = Date(), timeZone: TimeZone = .current) -> Group {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = parse(iso) else { return .today }
        let start = calendar.startOfDay(for: now)
        if date >= start { return .today }
        if let week = calendar.date(byAdding: .day, value: -6, to: start), date >= week { return .week }
        let parts = calendar.dateComponents([.year, .month], from: date)
        return .month(year: parts.year ?? 0, month: parts.month ?? 0)
    }

    static func parse(_ iso: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: iso) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: iso)
    }
}

// MARK: 대화와의 연결

/// 아티팩트 화면이 터미널(대화 화면)에 기대는 것. `TerminalModel`이 맡고 시험은 대역을 쓴다.
@MainActor
protocol ArtifactHost: AnyObject {
    /// 연결된 서버. 끊겼거나 로그인 전이면 `nil`.
    var artifactServer: (any ArtifactServing)? { get }
    /// 연결이 바뀌면 달라지는 값. 달라지면 불러온 것을 비운다.
    var artifactServerKey: String? { get }
    var isArtifactOnline: Bool { get }
    var artifactGates: [ArtifactGate] { get }
    func artifactPeople(in projectID: String) -> [ArtifactPerson]
    func artifactPersonName(_ profile: String) -> String
    func artifactTopicChoices() async -> [ArtifactTopicChoice]
    /// 아티팩트 화면에 머문 채 오른쪽 대화 칸이 그 대화를 보이게 한다(읽음 표시를 하지 않는다).
    func showArtifactTopic(_ topicID: String) async -> Bool
    /// 채팅 화면으로 가서 그 대화를 연다.
    func leaveToTopic(_ topicID: String) async -> Bool
    /// 서버에 다시 연결한다.
    func reconnectArtifacts()
    /// `artifact_context {mode: create}`를 붙여 새 대화를 시작한다. 화면은 옮기지 않는다. 실패하면 보일 글을 돌려준다.
    func startArtifactTopic(projectID: String, profile: String, text: String) async -> String?
    /// 그 대화(또는 새 대화)의 입력창에 붙이고 채팅 화면으로 간다. 보내지 않는다.
    func attachArtifact(_ file: PendingFile, to target: ArtifactUseTarget) async -> Bool
    func retryArtifactDelivery(_ deliveryID: String) async -> Bool
    /// 그 대화에서 그 직원의 답을 멈춘다.
    func stopArtifactReply(topicID: String, profile: String) async -> Bool
}

/// 화면 모델이 부르는 서버 경로. `PluginClient`가 그대로 맡는다.
protocol ArtifactServing: Sendable {
    func artifacts(_ query: ArtifactQuery, limit: Int?, after: String?) async throws -> ArtifactPage
    func artifact(id: String) async throws -> ArtifactDetail
    func artifactContent(id: String, version: Int) async throws -> ArtifactContent
    func artifactFile(id: String, version: Int) async throws -> (file: ArtifactFile, data: Data)
    func updateArtifact(id: String, title: String?, daily: Bool?) async throws -> ArtifactDetail
    func addArtifactVersion(id: String, baseVersion: Int, edit: ArtifactEdit) async throws -> ArtifactDetail
    func batchArtifacts(_ action: ArtifactBatchAction, ids: [String], collectionID: String?) async throws -> [String]
    func createArtifactCollection(name: String) async throws -> ArtifactCollection
    func renameArtifactCollection(id: String, name: String) async throws -> ArtifactCollection
    func deleteArtifactCollection(id: String) async throws -> DeletedResource
}

extension PluginClient: ArtifactServing {}
