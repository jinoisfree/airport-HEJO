// 헤드 음성대화의 갈래 사이 약속(공유 파일, 통합 담당만 수정).
// 통화 엔진·서버·화면·펫·설정은 서로의 구현을 모르고 여기의 프로토콜과 값만 쓴다.
import Foundation
import HejoCore
import Observation

// MARK: - 통화 상태

enum VoicePhase: Equatable, Sendable {
    case idle
    case needsSetup(VoiceSetupNeed)
    case connecting
    case listening
    case thinking(deep: Bool)
    case speaking(deep: Bool)
    /// 헤드가 허락·질문·보안 입력을 기다린다. 말로는 답하지 못하고 화면의 카드로만 처리한다.
    case asking
    case failed(VoiceFailure)

    /// 마이크가 열려 있거나 여는 중인가(끊기 버튼·메뉴 막대 표시·알림 억제의 기준).
    var isInCall: Bool {
        switch self {
        case .connecting, .listening, .thinking, .speaking, .asking: true
        case .idle, .needsSetup, .failed: false
        }
    }
}

/// 통화 전에 사용자가 해야 할 일.
enum VoiceSetupNeed: Equatable, Sendable, CaseIterable {
    case headMissing
    /// Hermes(v1.0.4 미만)나 플러그인이 낮다.
    case unsupported
    /// ChatGPT 로그인이 필요하다.
    case signIn
    /// '음성대화 켜기'를 눌러야 한다. 영향 안내에 `VoiceCalling.settings`의 지금 계정 방식을 쓴다.
    case enable
    case microphoneDenied
}

/// 통화를 열지 못했거나 통화가 끊긴 이유. '다시 연결'은 사용자가 누를 때만 한다.
enum VoiceFailure: Equatable, Sendable, CaseIterable {
    /// ChatGPT 계정 경로라고 확인되지 않아 막았다.
    case costProtection
    /// ChatGPT 음성 한도를 다 썼다.
    case quota
    /// 마이크가 5초 안에 열리지 않았다.
    case microphoneTimeout
    /// 연결된 뒤 통화가 끊겼다.
    case connectionLost
    /// 그 밖의 시작 실패.
    case startFailed
}

enum VoiceEndReason: Equatable, Sendable, CaseIterable {
    case user, spoken, idle, screenLocked, sleep, appQuit, serverChanged, headChanged, terminalClosed, turnedOff, connectionLost
}

/// 끝난 통화 하나의 기록. 앱 메모리에만 둔다.
struct VoiceEndedRecord: Equatable, Sendable {
    var topicID: String
    var endedAt: Date
    var duration: TimeInterval
    var reason: VoiceEndReason
}

struct VoiceCaption: Equatable, Sendable {
    enum Role: String, Sendable { case user, assistant }
    var role: Role
    var text: String
    var final: Bool
}

// MARK: - 통화 엔진(숨은 웹 보기)

/// 앱 → 웹 보기. 이름과 값은 `bridge.js`의 `receive`와 같다. 서버 주소·쿠키·프로필 이름·서버의 id는 싣지 않는다.
enum VoiceEngineCommand: Equatable, Sendable {
    case start(greeting: Bool, history: [VoiceHistoryItem])
    case mute(Bool)
    case stopSpeaking
    case cancelTurn
    case deepNext(Bool)
    case turn(VoiceTurnUpdate)
    case attention(open: Bool)
    case end
}

/// 헤드 답의 진행. `text`는 지금까지의 전체 글이다(조각이 아니다).
struct VoiceTurnUpdate: Equatable, Sendable {
    enum State: String, Sendable { case queued, running, done, failed, cancelled }
    /// 앱이 통화마다 새로 만드는 번호(`t1`, `t2`…). 서버의 메시지·전달 id가 아니다.
    var id: String
    var state: State
    var text: String
    /// 지금 하는 일의 종류(`tool`·`skill`·`thinking`). 내용은 싣지 않는다.
    var activity: String?
}

/// 웹 보기 → 앱. 앱은 메시지마다 `VoiceEngineReply` 하나로 답한다.
enum VoiceEngineMessage: Equatable, Sendable {
    enum Action: String, Sendable {
        /// 새 요청.
        case new
        /// 진행 중인 답을 멈추고 이것으로 바꾼다.
        case replace
        /// 진행 중인 답에 덧붙인다.
        case append
    }
    enum EndReason: String, Sendable { case user, voice, error }

    case session(sdp: String, history: [VoiceHistoryItem])
    case delegate(prompt: String, context: String, route: VoiceRoute, action: Action)
    case cancel(turnID: String)
    /// `connecting`·`listening`·`thinking`·`speaking`·`asking` 중 하나.
    case phase(name: String, deep: Bool)
    case muted(Bool)
    case caption(VoiceCaption)
    /// `code`: `microphone_denied`·`microphone_timeout`·`connection_lost`·`start_failed`. 앱이 세션을 거절해 끝났으면 그때 준 `code`.
    case ended(reason: EndReason, code: String?)
}

enum VoiceEngineReply: Equatable, Sendable {
    /// 돌려줄 값이 없다.
    case none
    /// 요금 관문을 통과한 답.
    case session(sdp: String, protocol: String)
    case turn(id: String)
    /// 거절. 오류 원문은 싣지 않고 짧은 코드만 준다.
    case refused(code: String)
}

enum VoiceEngineError: Error, Equatable, Sendable {
    case microphoneDenied
    case microphoneTimeout
    case loadFailed
}

/// 통화 한 번. 다시 연결할 때는 새로 만든다.
@MainActor
protocol VoiceEngine: AnyObject {
    /// `start` 전에 한 번 채운다.
    var onMessage: ((VoiceEngineMessage) async -> VoiceEngineReply)? { get set }
    /// 마이크 권한을 확인하고 화면 안의 웹 보기를 띄운 뒤 `start` 명령을 보낸다. 실패는 `VoiceEngineError`로만 던진다.
    func start(greeting: Bool, history: [VoiceHistoryItem]) async throws
    func send(_ command: VoiceEngineCommand)
    /// 마이크·웹 보기·패널을 놓는다. 여러 번 불러도 된다. 돌아왔을 때 마이크는 닫혀 있다.
    func stop() async
}

// MARK: - 서버

/// 통화가 쓰는 서버 요청. 실제 구현(`LiveVoiceCallServer`)의 `check`·`openSession`은 `VoiceSessionGate`만 거친다.
protocol VoiceCallServer: Sendable {
    /// 지금 음성대화 설정(켜기 안내의 계정 방식).
    func settings() async throws -> HeadVoice
    /// '음성대화 켜기'. 사용자가 안내를 보고 누른 때만 부른다.
    func enable() async throws -> HeadVoice
    /// 통화를 시작할 수 있는지 확인한다. 막히면 `VoiceSessionBlock`.
    func check(head: String) async throws -> HeadVoice
    /// 요금 관문을 지나 통화를 연다. 막히면 `VoiceSessionBlock`.
    func openSession(head: String, sdp: String, history: [VoiceHistoryItem]) async throws -> VoiceSessionAnswer
    func topic(id: String) async throws -> Topic
    func createVoiceTopic(projectID: String, title: String) async throws -> Topic
    /// 그 주제의 최근 글(오래된 것부터).
    func recentMessages(topicID: String) async throws -> [Message]
    func send(
        topicID: String, head: String, text: String, clientMessageID: String, voice: VoiceSend, mode: SendMode?
    ) async throws -> SendResult
    func interrupt(topicID: String, head: String) async throws
}

/// 통화가 붙어 있는 연결. 값이 바뀌면 통화를 끊을 이유가 된다(서버 전환·헤드 변경).
struct VoiceCallContext: Sendable {
    /// 연결을 새로 맺을 때마다 바뀐다(`PluginClient.connectionID`). 같은 서버에 다시 붙은 것은 서버 전환이 아니다.
    var connectionID: UUID
    /// 서버를 가르는 임의 값(`/health`의 `db_epoch`). 주소나 계정이 아니다.
    var serverKey: String
    /// 지금의 헤드. 지정되지 않았으면 `nil`.
    var head: String?
    /// 관제실 프로젝트.
    var projectID: String?
    var server: any VoiceCallServer
}

// MARK: - 통화

/// 통화 하나의 상태와 동작. 구현은 `VoiceCallModel`(`Voice/Call`)이고 화면·펫·설정은 이 프로토콜만 쓴다.
@MainActor
protocol VoiceCalling: AnyObject, Observable {
    var phase: VoicePhase { get }
    /// 통화 중이거나 마지막 통화의 음성 주제.
    var topicID: String? { get }
    /// 연결된 시각(통화 시간 표시). 연결 전에는 `nil`.
    var startedAt: Date? { get }
    var muted: Bool { get }
    /// 다음 요청 한 번을 고급 답으로 받는다.
    var deepNext: Bool { get }
    var caption: VoiceCaption? { get }
    var lastEnded: VoiceEndedRecord? { get }
    /// 마지막으로 읽은 서버의 음성대화 설정(켜기 안내용).
    var settings: HeadVoice? { get }
    /// 켜기 요청이 진행 중인가.
    var enabling: Bool { get }

    /// 통화 시작·다시 연결. 켜지 않았으면 `.needsSetup(.enable)`이 되고 서버에는 아무것도 쓰지 않는다.
    func start()
    func hangUp()
    func toggleMute()
    func stopSpeaking()
    func cancelTurn()
    func toggleDeepNext()
    /// 음성 주제를 화면에 연다.
    func openTopic()
    /// 영향 안내를 보고 누른 '음성대화 켜기'. 성공하면 이어서 통화를 시작한다.
    func enable()
    /// 안내·실패 표시를 닫고 `idle`로 돌아간다. 통화 중에는 아무것도 하지 않는다.
    func dismiss()

    /// 서버 이벤트 전부를 받는다(다른 주제의 것도 온다).
    func handle(_ event: HejoEvent)
    /// 통화 중인 음성 주제의 일이라 이륙·완료 알림·안 읽음에서 빼야 하는가.
    func quiets(_ event: HejoEvent) -> Bool
}

// MARK: - 이 Mac의 설정

/// 이 Mac의 통화 설정과 마지막 음성 주제(UserDefaults `hejo.voice.*`). 주소·계정·대화 글은 담지 않는다.
@MainActor
@Observable
final class VoicePreferences {
    struct LastTopic: Codable, Equatable {
        var serverKey: String
        var topicID: String
        /// 이 Mac 시간대의 날짜 `yyyy-MM-dd`.
        var day: String
    }

    static let idleMinuteChoices = [1, 3, 5, 10]
    static let defaultIdleMinutes = 3

    enum Key {
        static let greeting = "hejo.voice.greeting"
        static let keepsWhenClosed = "hejo.voice.keepsWhenClosed"
        static let idleMinutes = "hejo.voice.idleMinutes"
        static let lastTopic = "hejo.voice.lastTopic"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// 연결되면 먼저 인사한다(기본 켬).
    var greeting: Bool { didSet { defaults.set(greeting, forKey: Key.greeting) } }
    /// 터미널을 닫아도 통화를 이어 간다(기본 켬).
    var keepsWhenClosed: Bool { didSet { defaults.set(keepsWhenClosed, forKey: Key.keepsWhenClosed) } }
    /// 이만큼 조용하면 저절로 끊는다(분). 목록 밖의 값은 기본값으로 읽는다.
    var idleMinutes: Int { didSet { defaults.set(idleMinutes, forKey: Key.idleMinutes) } }
    var lastTopic: LastTopic? {
        didSet { defaults.set(lastTopic.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.lastTopic) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        greeting = defaults.object(forKey: Key.greeting) as? Bool ?? true
        keepsWhenClosed = defaults.object(forKey: Key.keepsWhenClosed) as? Bool ?? true
        let minutes = defaults.integer(forKey: Key.idleMinutes)
        idleMinutes = Self.idleMinuteChoices.contains(minutes) ? minutes : Self.defaultIdleMinutes
        lastTopic = defaults.data(forKey: Key.lastTopic).flatMap { try? JSONDecoder().decode(LastTopic.self, from: $0) }
    }
}
