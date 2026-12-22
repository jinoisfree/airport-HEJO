// 스킬 장터의 화면 규약: 모델이 만들어 주는 값(State)과 화면이 넘기는 일(Action).
// 화면은 값을 보여 주고 `send`로 누른 일만 넘긴다. 요청·판정은 `SkillMarketModel`만 한다(핸드오프 6절).
import Foundation
import HejoCore

typealias SkillSend = @MainActor (SkillMarketAction) -> Void

// MARK: 공통

enum SkillMarketTab: String, Equatable { case browse, library }

/// 설명 언어. 고른 값은 다음에도 유지한다.
enum SkillLanguage: String, Equatable { case korean, original }

enum SkillLoadPhase: Equatable {
    case idle, loading, ready
    case failed(String)
}

struct SkillStaff: Identifiable, Equatable {
    let profile: String
    let name: String
    var id: String { profile }
}

enum SkillTrust: String, Equatable {
    case builtin, trusted, community, own
    var label: String {
        switch self {
        case .builtin: "공식"
        case .trusted: "신뢰"
        case .community: "커뮤니티"
        case .own: "직원이 만듦"
        }
    }
}

/// 어디서 온 스킬인가.
enum SkillOrigin: String, Equatable { case hub, bundled, agent, external }

/// 목록 줄의 설치 표시.
enum SkillInstallMark: Equatable {
    case none, installing, checking, installed
    /// 설치했지만 꺼져 있음.
    case disabled
    /// 검사에서 막힘. 설치 버튼 대신 표시한다.
    case blocked
    /// 같은 이름의 다른 스킬이 이미 있음.
    case conflict
}

/// 목록 줄 하나. 장터 스킬은 `identifier`가 있고, 직원에게만 있는 스킬은 없다.
struct SkillItem: Identifiable, Equatable {
    let id: String
    var identifier: String?
    var name: String
    /// 지금 언어로 보일 이름과 설명.
    var title: String
    var summary: String
    /// 쉬운 설명이 없는 영어 원문이라 Mac 번역으로 보일 수 있다(한국어일 때).
    var needsTranslation = false
    var origin: SkillOrigin
    var trust: SkillTrust
    /// 공식 장터가 아닐 때 이름 옆에 보일 출처.
    var sourceLabel: String?
    var mark: SkillInstallMark
    /// 직원의 스킬일 때만.
    var enabled: Bool?
    var locked = false
    var hasUpdate = false
    /// 켜기·끄기 요청이 진행 중.
    var toggling = false

    static func hubID(_ identifier: String) -> String { "hub:" + identifier }
    static func ownID(_ name: String) -> String { "own:" + name }
}

struct SkillGroup: Identifiable, Equatable {
    let id: String
    let title: String
    var items: [SkillItem]
}

/// 왼쪽 칸의 한 줄(분류 또는 거르기).
struct SkillFacet: Identifiable, Equatable {
    let id: String
    let label: String
    let count: Int
}

// MARK: 둘러보기 (V1)

struct SkillSourceOption: Identifiable, Equatable {
    let id: String
    let label: String
    /// 고를 수 없으면 그 이유(GitHub 제한 등). 고를 수 있으면 `nil`.
    var blockedReason: String?
}

struct SkillBrowseState: Equatable {
    var phase: SkillLoadPhase = .idle
    /// 첫 줄은 `id == ""`(전체). 빈 분류는 들어 있지 않다.
    var categories: [SkillFacet] = []
    var category = ""
    var query = ""
    /// `official`(공식 장터), `all`(모든 출처), 그 밖의 출처 id.
    var sources: [SkillSourceOption] = []
    var source = "official"
    var groups: [SkillGroup] = []
    var searching = false
    /// 시간이 넘은 출처, GitHub 제한 같은 안내.
    var notice: String?
    var selectedID: String?
    var language: SkillLanguage = .korean
}

/// 설치 안내판의 한 줄. 상태 단어는 앱의 것만 쓴다(핸드오프 4절).
struct SkillJob: Identifiable, Equatable {
    enum Kind: Equatable { case install, uninstall, update, key }
    enum Phase: Equatable {
        case boarding, checking, departed, delayed
        /// 플랩 글자. `checking`은 진행 중이라 BOARDING을 유지한다.
        var word: String {
            switch self {
            case .boarding, .checking: "BOARDING"
            case .departed: "DEPARTED"
            case .delayed: "DELAYED"
            }
        }
        var finished: Bool { self == .departed || self == .delayed }
    }
    let id: UUID
    let kind: Kind
    /// 스킬의 표시 이름.
    let title: String
    let staffName: String
    var phase: Phase
    /// 아랫줄. "설치 중", "설치 완료", "설치 실패: …", "확인 중" 등 한국어.
    var detail: String
}

// MARK: 상세 (V2)

enum SkillExplanationState: Equatable {
    /// 원문 보기이거나 설명 대상이 아니다.
    case none
    case loading
    case ready(SkillExplanation, byAI: Bool)
    /// 만들지 못한 이유. `retryable`이면 `다시 시도`를 보인다.
    case unavailable(String, retryable: Bool)
}

enum SkillScanState: Equatable {
    case notScanned, scanning
    /// 위험한 내용 없음.
    case safe
    /// 주의가 있지만 설치할 수 있음(공식·신뢰 출처).
    case caution([HubFinding])
    /// 설치할 수 없음. 이유는 한국어.
    case blocked(String, [HubFinding])
    case failed(String)
}

enum SkillKeyState: Equatable {
    /// 다섯 단계 확인 중.
    case checking
    /// 스킬을 설치한 뒤에 넣을 수 있음.
    case waitingInstall
    /// 비어 있는 새 키. 입력칸을 연다.
    case open
    case saving
    /// 저장 실패. 입력칸과 쓴 값은 그대로 둔다.
    case failed(String)
    case alreadySet
    /// 넣을 수 없음. 이유는 한국어.
    case blocked(String)

    var showsField: Bool {
        switch self {
        case .open, .saving, .failed: true
        default: false
        }
    }
}

struct SkillKeyRow: Identifiable, Equatable {
    let name: String
    let prompt: String
    var help: URL?
    var optional: Bool
    var state: SkillKeyState
    var id: String { name }
}

/// 상세 아래쪽의 큰 버튼.
enum SkillPrimary: Equatable {
    case install
    case installing
    /// 연결이 끊겨 결과를 확인하는 중.
    case checking
    /// 켜져 있음. `새 대화에서 써 보기`를 보인다.
    case ready
    /// 설치했지만 꺼져 있음. `켜기`를 보인다.
    case enable
    /// 설치했지만 목록에서 확인하지 못함. `다시 확인`을 보인다.
    case recheck(String)
    /// 설치하지 못했음. `다시 설치`를 보인다.
    case retry(String)
    /// 누를 수 없음. 이유를 보인다(REQ-SM-02 AC-02).
    case disabled(String)
}

struct SkillDetailState: Equatable {
    var item: SkillItem
    var staff: SkillStaff
    var language: SkillLanguage = .korean
    var explanation: SkillExplanationState = .none
    /// 원문 불러오기.
    var documentPhase: SkillLoadPhase = .idle
    /// 스킬 원문(머리말을 뗀 본문).
    var document = ""
    var files: [String] = []
    /// 직원의 기존 스킬이면 `nil`(검사 칸을 숨긴다).
    var scan: SkillScanState? = .notScanned
    var requirementsPhase: SkillLoadPhase = .idle
    var keys: [SkillKeyRow] = []
    var commands: [String] = []
    /// `새 대화에서 써 보기`에 채울 예시 문장.
    var tryPhrase: String?
    var primary: SkillPrimary = .install
    /// 장터에서 받은 스킬만 제거할 수 있다. 아니면 이유를 `removeBlockedReason`에 적는다.
    var canRemove = false
    var removeBlockedReason: String?
    /// 한 번 눌러 확인을 기다리는 중.
    var removeArmed = false
    var removing = false
    var canEdit = false
    /// 직원의 스킬 도구 자체가 꺼져 있음. `스킬 도구 켜기`를 보인다.
    var skillToolOff = false
    var error: String?
    /// 바뀌면 키 입력칸을 새로 만든다(쓰던 값이 메모리에서 사라진다).
    var draftEpoch = 0
}

// MARK: 설치됨 (V3)

enum SkillUpdateState: Equatable {
    case unknown, checking
    /// 새 판이 있는 수.
    case checked(Int)
    case updating
    case failed(String)
}

struct SkillLibraryState: Equatable {
    var phase: SkillLoadPhase = .idle
    /// `""` 전체, `hub`, `agent`, `bundled`, `external`.
    var filters: [SkillFacet] = []
    var filter = ""
    var query = ""
    var groups: [SkillGroup] = []
    var selectedID: String?
    var updates: SkillUpdateState = .unknown
    var language: SkillLanguage = .korean
    var staffName = ""
    var error: String?
}

struct SkillCreateDraft: Equatable {
    var name = ""
    var description = ""
    var category = ""
    var body = ""
    var isEmpty: Bool { self == SkillCreateDraft() }
}

struct SkillTeachDraft: Equatable {
    var folder = ""
    var address = ""
    var text = ""
    var isEmpty: Bool { [folder, address, text].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
}

/// 새로 만들기·고치기·가르치기 창. 쓴 글은 창의 화면이 들고 있고 모델은 받을 때만 본다.
struct SkillSheetState: Equatable {
    enum Kind: Equatable {
        case create
        /// `fromHub`면 고칠 때 업데이트에서 빠진다고 먼저 알린다.
        case edit(name: String, title: String, fromHub: Bool)
        case teach
    }
    var kind: Kind
    var staffName: String
    /// 고치기: 원문을 읽는 중·실패.
    var loadPhase: SkillLoadPhase = .ready
    /// 고치기: 서버에서 읽은 원문 전체(머리말 포함).
    var original = ""
    var saving = false
    /// 저장 실패 이유(한국어). 쓴 글은 그대로 둔다.
    var error: String?
}

// MARK: 확인 창

/// 되묻는 창. 하나씩만 뜬다.
enum SkillPrompt: Equatable {
    /// 쓰던 값·글이 있는데 다른 곳으로 가려 한다.
    case discardDraft
    /// 새 대화 카드에 쓰던 글이 있다.
    case replaceTopicText
}

// MARK: 전체

enum SkillMarketPhase: Equatable {
    /// 연결 전이거나 끊김.
    case offline
    case loading
    case ready
    /// 이 Hermes에 장터가 없다(404).
    case unavailable
    /// 직원이 한 명도 없다.
    case noStaff
    case failed(String)
}

struct SkillMarketState: Equatable {
    var phase: SkillMarketPhase = .offline
    var tab: SkillMarketTab = .browse
    var language: SkillLanguage = .korean
    var staff: [SkillStaff] = []
    var selectedStaff: SkillStaff?
    var browse = SkillBrowseState()
    var library = SkillLibraryState()
    var detail: SkillDetailState?
    var jobs: [SkillJob] = []
    var sheet: SkillSheetState?
    var prompt: SkillPrompt?
}

/// 화면이 넘기는 일 전부. 핸드오프 4절 표의 버튼과 하나씩 대응한다.
enum SkillMarketAction: Equatable {
    // 전체
    case reload
    case selectTab(SkillMarketTab)
    case setLanguage(SkillLanguage)
    case selectStaff(profile: String)
    case openHire
    // 둘러보기
    case selectCategory(String)
    case setBrowseQuery(String)
    case selectSource(String)
    case select(itemID: String)
    /// 목록 줄 또는 상세의 설치·다시 설치.
    case install(itemID: String)
    case dismissJob(UUID)
    // 상세
    case scan
    case retryExplanation
    case retryDocument
    case recheckInstall
    case tryInNewTopic
    /// 첫 번째는 확인 준비, 두 번째에 제거한다.
    case remove
    case saveKey(name: String, value: String)
    case enableSkillTool
    // 설치됨
    case selectFilter(String)
    case setLibraryQuery(String)
    case setEnabled(itemID: String, Bool)
    case setLocked(itemID: String, Bool)
    case checkUpdates
    case updateAll
    // 창
    case openCreate
    case openEdit
    case openTeach
    case closeSheet
    case create(SkillCreateDraft)
    case saveEdit(String)
    case teach(SkillTeachDraft)
    /// 입력칸에 쓰던 것이 있는가. 키 칸은 `key:<이름>`, 창은 `sheet`. 내용은 넘기지 않는다.
    case draftChanged(id: String, dirty: Bool)
    // 확인 창
    case confirmPrompt
    case cancelPrompt
}

/// 모델이 앱의 다른 화면을 여는 길.
@MainActor
struct SkillMarketHost {
    enum TopicResult: Equatable {
        case opened
        /// 새 대화 카드에 쓰던 글이 있어 열지 않았다.
        case hasDraft
        /// 그 직원이 있는 프로젝트가 없다.
        case noProject
    }
    /// 그 직원이 있는 프로젝트의 새 대화 카드를 열고 글을 채운다. 보내지 않는다.
    var openNewTopic: (_ profile: String, _ text: String, _ replacing: Bool) -> TopicResult = { _, _, _ in .noProject }
    var openHire: () -> Void = {}
}

// MARK: 앱에 든 쉬운 설명

/// 앱 묶음의 쉬운 설명(`Resources/Skills/ko-1.json`~`ko-4.json`). 열쇠는 공식 스킬이면 `official/<경로>`, 기본 제공이면 `bundled/<이름>`.
struct SkillTextLibrary: Sendable {
    let entries: [String: SkillExplanation]

    init(entries: [String: SkillExplanation]) { self.entries = entries }

    static let files = ["ko-1", "ko-2", "ko-3", "ko-4"]

    /// 읽지 못한 파일은 건너뛰지 않고 던진다(빠진 설명을 숨기지 않는다).
    static func load(bundle: Bundle) throws -> SkillTextLibrary {
        var all: [String: SkillExplanation] = [:]
        for name in files {
            guard let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "Skills") else {
                throw HejoError.unexpected("쉬운 설명 자료가 없다: \(name)")
            }
            let part = try JSONDecoder().decode([String: SkillExplanation].self, from: Data(contentsOf: url))
            all.merge(part) { first, _ in first }
        }
        return SkillTextLibrary(entries: all)
    }

    static func bundled() -> SkillTextLibrary {
        (try? load(bundle: .module)) ?? SkillTextLibrary(entries: [:])
    }

    func official(_ identifier: String) -> SkillExplanation? { entries[identifier] }
    func bundledSkill(_ name: String) -> SkillExplanation? { entries["bundled/" + name] }
}

/// 분류 이름표. 모르는 분류는 받은 이름 그대로 보인다.
enum SkillCategoryName {
    static let labels: [(id: String, label: String)] = [
        ("productivity", "생산성"), ("finance", "금융"), ("creative", "창작"), ("research", "조사"),
        ("software-development", "개발"), ("web-development", "웹 제작"), ("autonomous-ai-agents", "외부 에이전트"),
        ("data-science", "데이터"), ("mlops", "AI 모델"), ("devops", "서버 운영"), ("security", "보안"), ("mcp", "MCP 연결"),
        ("email", "이메일"), ("communication", "소통"), ("social-media", "소셜 미디어"), ("media", "미디어"), ("health", "건강"),
        ("payments", "결제"), ("smart-home", "스마트홈"), ("gaming", "게임"), ("blockchain", "블록체인"), ("dogfood", "제품 시험"),
    ]
    static func label(_ id: String) -> String { labels.first { $0.id == id }?.label ?? id }
}
