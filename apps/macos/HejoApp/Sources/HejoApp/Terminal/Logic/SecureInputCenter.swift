// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import CoreGraphics
import Foundation
import HejoCore
import Observation

/// 보안 입력 카드가 쓰는 서버 호출(계약 6절 **보안 입력 카드**). `PluginClient`가 그대로 따르고, 시험은 대본 클라이언트를 넣는다.
protocol SecureInputService: Sendable {
    func secureInputs(topicID: String) async throws -> [SecureInputRequest]
    func secureInputPicture(id: String) async throws -> SecureInputPicture
    func submitSecureInput(id: String, mode: SecureInputMode, value: String) async throws
    func submitSecureInput(id: String, keys: [SecureInputPictureKey]) async throws
    func finishSecureInput(id: String) async throws
    func cancelSecureInput(id: String) async throws
}

protocol SecureScreenService: SecureInputService {
    func submitSecureScreen(id: String, scrollID: String, scrollSeq: Int, scroll: Int,
                            x: Double, y: Double, control: SecureScreenControl) async throws
    func secureScreenStream(id: String, control: SecureScreenControl) async throws -> AsyncThrowingStream<SecureScreenState, Error>
    func secureInputScreenState(id: String, control: SecureScreenControl) async throws -> SecureScreenState
    func approveSecureScreen(id: String, confirmationID: String, control: SecureScreenControl) async throws
    func submitSecureScreen(id: String, frameID: String, scroll: Int, control: SecureScreenControl) async throws
    func submitSecureScreen(id: String, frameID: String, scroll: Int, x: Double, y: Double, control: SecureScreenControl) async throws
    func submitSecureScreen(id: String, frameID: String, x: Double, y: Double, control: SecureScreenControl) async throws
    func submitSecureScreen(id: String, frameID: String, text: String, control: SecureScreenControl) async throws
    func submitSecureScreen(id: String, frameID: String, key: String, control: SecureScreenControl) async throws
    func finishSecureInput(id: String, control: SecureScreenControl) async throws
}

extension SecureScreenService {
    // 위치를 지원하지 않는 서비스에서 화면 중앙으로 대신 보내지 않는다.
    func submitSecureScreen(id: String, frameID: String, scroll: Int, x: Double, y: Double, control: SecureScreenControl) async throws {
        throw HejoError.invalidRequest(ServerMessage(message: "지정한 위치에서 스크롤할 수 없습니다."))
    }
}

extension PluginClient: SecureScreenService {}

/// 두 조작 화면이 공유한다. POST 응답보다 스트림 그림이 먼저 도착할 수도 있어 전송 전에 순번을 예약한다.
/// 스크롤 반영 순번은 표시 전용 그림과 입력 가능한 그림 어느 쪽에도 실려 올 수 있다. 휠을 보낸 뒤에는
/// 그 순번까지 반영된 **입력 가능한** 그림이 와야 클릭·키를 다시 받는다(서버는 휠이 모두 처리된 뒤에만 발급한다).
@MainActor
final class ScreenWheel {
    let id: String
    private(set) var sent: Int
    private(set) var awaitingFrame = false

    init(id: String, sequence: Int) {
        self.id = id
        sent = sequence
    }

    func receive(sequence: Int, verified: Bool) {
        sent = max(sequence, sent)
        if verified { awaitingFrame = sequence < sent }
    }

    func reserve() -> Int? {
        guard sent < Int(Int32.max) else { return nil }
        sent += 1
        awaitingFrame = true
        return sent
    }
}

/// 헤드 주제의 보안 입력 카드 상태 하나(83~86차). 채팅창 카드(전체·라이트)와 펫 말풍선이 같은 상태를 읽는다.
///
/// 규칙(명세 AC-UA-12·13·14·21·23, 계약 6절):
/// - 서버 응답을 받은 뒤에만 카드를 닫는다. 같은 카드의 전송이 진행 중이면 다시 보내지 않고 "보내는 중" 안내를 띄운다.
/// - "전달되지 않았습니다"는 선점 전 거부가 확정된 응답(`400`, `secure_input_stale`, `secure_input_rejected`,
///   `keypad_not_found`)에만 쓴다. `400`은 서버에서 카드가 대기 중으로 남으므로 카드를 닫지 않고(닫힘으로 기억하지도
///   않는다) 사용자가 고쳐 다시 보내거나 취소하게 한다. 나머지 셋은 서버가 카드를 닫았으므로 닫는다. `404`는 "요청이 이미 닫혔습니다", `secure_input_unconfirmed`는 "결과 불명"이며
///   둘 다 다시 보내라고 안내하지 않는다.
/// - 응답 유실·시간 초과 뒤에는 목록을 새로 읽어 그 카드가 아직 대기 중일 때만 카드를 남겨 사용자가 직접 다시 보낼 수
///   있게 한다. 목록에 없거나 읽지 못하면 결과 불명이다. 자동 재전송은 하지 않는다.
/// - 닫은 카드는 만료 시각까지 기억해 늦은 목록이 되살리지 못하게 한다.
/// - 그림 키·선택 순서·대기 그림은 메모리에만 두고 제출·취소·만료·카드 소멸·`stop()`·주제 전환 때 지운다.
///   디스크·UserDefaults·로그에 쓰지 않으며 안내 문구에도 넣지 않는다. 직접 조작 중인 입력은 전송 대기 동안만 메모리에 둔다.
@MainActor @Observable
final class SecureInputCenter {
    /// 카드로 보일 대기 중인 요청(만료·닫힌 것은 뺀다).
    private(set) var items: [SecureInputRequest] = [] {
        didSet {
            let active = items.contains { $0.mode == .screen }
            if active != oldValue.contains(where: { $0.mode == .screen }) { onScreenActivity?(active) }
            if items.isEmpty != oldValue.isEmpty { onOpenChanged?(topicID, !items.isEmpty) }
        }
    }
    @ObservationIgnored var onScreenActivity: ((Bool) -> Void)?
    /// 답을 기다리는 카드가 생기거나 모두 없어졌다(주제, 있음). 음성대화가 화면 확인을 안내한다.
    @ObservationIgnored var onOpenChanged: ((String?, Bool) -> Void)?
    /// 마지막 결과·사유 안내. 카드가 사라진 뒤에도 남고, 새 요청이 오거나 `stop()`·주제 전환 때 지운다.
    private(set) var notice: String?
    /// 서버 응답을 기다리는 카드 id(제출·완료·취소). 이 동안 같은 카드는 다시 보내지 않는다.
    private(set) var sending: Set<String> = []
    /// 목록을 읽는 헤드 주제. 멈춰 있으면 nil.
    private(set) var topicID: String?
    /// 그림(키 그림·대기 그림)을 읽는 중인 카드 id.
    private(set) var loadingPictures: Set<String> = []
    /// 마지막 그림 조회가 실패한 카드 id. 결과 안내(`notice`)와 따로 둔다(그림 실패가 전송 결과 안내를 덮지 않게).
    /// 다시 조회를 시작하거나 성공하면, 그리고 카드가 사라지거나 `stop()`·`purgePictures()` 때 지운다.
    private(set) var failedPictures: Set<String> = []
    /// 그림 숫자판의 키(카드 id → 키 열 개). 메모리에만 둔다.
    private var pictureKeys: [String: [SecureInputPictureKey]] = [:]
    /// 그림 숫자판에서 고른 키 ID 순서(카드 id → 최대 여섯 개). 메모리에만 두고 화면에는 개수만 보인다.
    private var selections: [String: [String]] = [:]
    /// `image: true`인 대기 카드의 표시 그림(PNG). 메모리에만 둔다.
    private var images: [String: Data] = [:]

    /// 인증 카드와 확대 보기가 같은 화면을 읽는다. 일반 미리보기에는 넘기지 않는다.
    enum ScreenState: CustomStringConvertible, CustomReflectable {
        case loading
        case waiting
        case preview(origin: String)
        case confirm(origin: String, confirmationID: String)
        case ready(SecureScreenFrame, until: Date)
        case message(String)
        var description: String { "ScreenState" }
        var customMirror: Mirror { Mirror(self, children: [:]) }
    }
    private(set) var screens: [String: ScreenState] = [:]
    /// 요청별로 보이는 그림의 픽셀 크기. 그림이 생기거나 사라지거나 크기가 바뀔 때만 바뀐다(그림 교체는 관측하지 않는다).
    private(set) var screenSizes: [String: CGSize] = [:]
    /// 요청별 그림 표시. 그림은 SwiftUI 관측 밖에서 레이어로 바뀐다.
    @ObservationIgnored private var pipelines: [String: BrowserFramePipeline] = [:]
    /// 지금 보이는 PNG 그림(입력 가능한 화면·읽기 전용 미리보기). 같은 PNG는 다시 풀지 않는다.
    @ObservationIgnored private var shownImages: [String: BrowserFrameImage] = [:]
    /// 마지막으로 받은 그림이 움직이는 동안의 표시 전용 그림인 요청. 클릭·키는 다음 입력 가능한 화면을 기다린다.
    @ObservationIgnored private var moving: Set<String> = []
    @ObservationIgnored private var pictureSequence = 0
    private(set) var refreshingScreens: Set<String> = []
    private(set) var screenDeadlines: [String: Date] = [:]
    // 전송·완료에는 screens의 ready만 사용한다. 일시 오류 때 보이는 그림은 기한을 연장하지 않는다.
    private var previews: [String: (frame: SecureScreenFrame, until: Date)] = [:]
    @ObservationIgnored private var previewTimers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var activeUntil: [String: Date] = [:]
    @ObservationIgnored private var controls: [String: SecureScreenControl] = [:]
    @ObservationIgnored private var pendingInputs: [String: [ScreenInput]] = [:]
    @ObservationIgnored private var streams: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var consumedFrames: [String: String] = [:]
    @ObservationIgnored private var wheels: [String: ScreenWheel] = [:]
    @ObservationIgnored private var sendTokens: [String: Int] = [:]
    private(set) var finishing: Set<String> = []
    private(set) var controlling: Set<String> = []
    nonisolated static let screenInterval: Duration = .seconds(1)
    private static let idleInterval: Duration = .milliseconds(600)
    private static let activeInterval: Duration = .milliseconds(180)
    private static let activeWindow: TimeInterval = 1.5
    private static let previewTTL: TimeInterval = 1
    static let screenTTL: TimeInterval = 15
    static let screenExpired = "화면이 만료됐습니다. 새 화면을 받아 주세요."
    static let screenChanged = "화면이 바뀌어 입력을 멈췄습니다. 같은 탭을 다시 확인합니다."
    static let screenUnavailable = "현재 탭을 확인할 수 없습니다. 작업하던 탭이 열려 있는지 확인하세요."

    @ObservationIgnored private var client: (any SecureInputService)?
    /// 진행 중인 그림 조회의 표식(카드 id → 조회 번호). 폐기 때 지워 늦은 결과를 버린다.
    @ObservationIgnored private var loadTokens: [String: Int] = [:]
    @ObservationIgnored private var nextLoadToken = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// `start`(다른 주제)·`stop`마다 올라간다. 이전 세대의 늦은 응답은 상태를 바꾸지 않는다.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var noticeGeneration = 0
    /// 닫은 카드 id → 기록 정리 시각. `stop()`으로 지우지 않는다(주제를 다시 열어도 늦은 목록이 되살리지 못한다).
    @ObservationIgnored private var closed: [String: Date] = [:]
    /// 창을 닫거나 주제를 다시 열어도 같은 요청은 자동으로 열지 않는다.
    @ObservationIgnored private var autoOpened: [String: Date] = [:]
    /// 시계(시험에서 바꾼다).
    @ObservationIgnored var now: () -> Date = { Date() }
    /// 목록을 읽는 간격(시험에서 줄인다).
    @ObservationIgnored var pollInterval: Duration = SecureInputCenter.defaultPollInterval

    nonisolated static let defaultPollInterval: Duration = .milliseconds(1500)

    // MARK: 안내 문구(입력값·그림·키 ID를 담지 않는다)

    static let privacyNote = "HEJO는 입력값을 AI에 전달하거나 대화에 저장하지 않습니다. 사이트 화면에는 값이 보일 수 있습니다."
    static let screenPrivacyNote = "조작 중에는 AI 작업이 기다립니다. AI가 화면을 볼 수 있습니다. HEJO는 입력값과 인증 화면을 대화에 저장하지 않습니다."
    static let enteredNotice = "입력을 확인했습니다. 사이트 처리 결과는 별도로 확인합니다."
    static let pressedNotice = "숫자 버튼 누름을 확인했습니다. 사이트 처리 결과는 별도로 확인합니다."
    static let doneNotice = "완료를 알렸습니다. 인증 결과는 헤드가 사이트에서 확인합니다."
    static let screenDoneNotice = "AI에게 권한을 넘겼습니다. 같은 탭에서 결과를 확인합니다."
    static let cancelledNotice = "요청을 취소했습니다."
    static let notDeliveredNotice = "전달되지 않았습니다. 서버가 요청 형식을 받지 않아 아무것도 입력하지 않았습니다. 고쳐서 다시 보내거나 취소할 수 있습니다."
    static let staleNotice = "전달되지 않았습니다. 입력 대상이 바뀌어 보내지 않았습니다."
    static let rejectedNotice = "전달되지 않았습니다. 입력칸의 제한 때문에 보내지 않았습니다."
    static let keypadNotFoundNotice = "전달되지 않았습니다. 숫자 버튼을 확인할 수 없어 누르지 않았습니다."
    static let alreadyClosedNotice = "요청이 이미 닫혔습니다. 다시 보내지 마세요."
    static let unconfirmedNotice = "결과 불명: 전달됐는지 확인할 수 없습니다. 다시 보내지 마세요."
    static let stillOpenNotice = "응답을 받지 못했습니다. 요청이 아직 열려 있어 직접 다시 보낼 수 있습니다."
    static let sendingNotice = "보내는 중입니다. 결과를 기다려 주세요."
    static let expiredNotice = "요청이 만료됐습니다."
    static let replacedNotice = "이 요청은 이미 닫혔거나 새 요청으로 바뀌었습니다."
    static let cancelFailedNotice = "요청이 취소됐는지 확인할 수 없습니다."
    static let cancelClosedNotice = "요청이 이미 닫혔습니다."
    static let invalidValueNotice = "입력 형식이 맞지 않아 보내지 않았습니다."
    static let incompleteKeysNotice = "그림 키 여섯 개를 골라야 보낼 수 있습니다."
    static let wrongActionNotice = "이 카드에서는 할 수 없는 동작입니다."
    static let pictureFailedNotice = "그림을 받지 못했습니다."
    static let pictureClosedNotice = "그림을 받을 수 없습니다. 요청이 이미 닫혔을 수 있습니다."
    nonisolated static let expiredText = "만료됨"
    nonisolated static let textTooLongNotice = "한 번에 2,000자까지 붙여넣을 수 있습니다."
    nonisolated static let textNotAllowedNotice = "붙여넣을 수 없는 문자가 있습니다."

    /// 화면에 직접 보낼 수 없는 글이면 그 이유. 도움 화면과 일반 미리보기가 같은 문장을 쓴다.
    nonisolated static func screenTextNotice(_ text: String) -> String? {
        if ScreenText.isValid(text) { return nil }
        return text.unicodeScalars.count > ScreenText.maxLength ? textTooLongNotice : textNotAllowedNotice
    }

    // MARK: 시작·멈춤

    /// 주제의 목록을 읽기 시작한다. 같은 주제면 클라이언트만 지금 것으로 바꾸고 상태를 둔다.
    /// 다른 주제면 이전 주제의 카드·안내·그림을 모두 지우고 새로 읽는다.
    func start(client: any SecureInputService, topicID: String) {
        if topicID != self.topicID {
            stop()
            self.topicID = topicID
        }
        self.client = client
        guard pollTask == nil else { return }
        let generation = generation
        pollTask = Task { @MainActor [weak self] in
            while true {
                guard let interval = await self?.poll(generation) else { return }
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }

    /// 읽기를 멈추고 카드·안내·그림·선택을 모두 지운다(연결 끊김·헤드 변경·주제 전환).
    /// 진행 중인 전송은 서버에 이미 나갔을 수 있으므로 취소하지 않되, 그 결과는 화면 상태를 바꾸지 않는다.
    func stop() {
        // 이미 멈춰 비어 있으면 아무것도 바꾸지 않는다(이벤트마다 불려도 화면을 다시 그리지 않게).
        if pollTask == nil, topicID == nil, client == nil, items.isEmpty, notice == nil,
           loadingPictures.isEmpty, failedPictures.isEmpty, !holdsPictureData { return }
        generation += 1
        refreshGeneration += 1
        noticeGeneration += 1
        pollTask?.cancel()
        pollTask = nil
        client = nil
        topicID = nil
        items = []
        notice = nil
        loadingPictures = []
        purgePictures()
    }

    private func poll(_ started: Int) async -> Duration? {
        guard started == generation, !Task.isCancelled else { return nil }
        await refreshNow()
        guard started == generation, !Task.isCancelled else { return nil }
        return pollInterval
    }

    /// 목록을 지금 새로 읽는다. 통신 실패면 보이던 카드를 두되 만료된 것은 뺀다.
    func refreshNow() async {
        guard let client, let topicID else { return }
        refreshGeneration += 1
        let started = refreshGeneration, generation = generation
        let result: [SecureInputRequest]?
        do {
            result = try await client.secureInputs(topicID: topicID)
        } catch {
            guard started == refreshGeneration, generation == self.generation else { return }
            switch error {
            case HejoError.unauthorized, HejoError.forbidden:
                for item in items where item.mode == .screen { purgePicture(item.id) }
            default: break
            }
            result = nil
        }
        guard started == refreshGeneration, generation == self.generation else { return }
        if result == nil {
            for item in items where item.mode == .screen && !sending.contains(item.id) {
                // 목록 조회 실패 시 화면과 대기 입력은 지우되 진행 중인 기기의 제어 증명은 바꾸지 않는다.
                let id = item.id
                streams[id]?.cancel()
                resetQueue(id)
                clearPreview(id)
                screens[id] = nil
                refreshingScreens.remove(id)
                loadTokens[id] = nil
            }
        }
        apply(result)
    }

    private func apply(_ result: [SecureInputRequest]?) {
        let now = now()
        // 입력 시한이 없는 요청은 목록에서 사라진 뒤 단절 유예 시간만큼만 이력을 보존한다.
        for item in result ?? items where item.expiresAt == .distantFuture {
            let until = historyDeadline(item)
            if closed[item.id] != nil { closed[item.id] = until }
            if autoOpened[item.id] != nil { autoOpened[item.id] = until }
        }
        closed = closed.filter { $0.value > now }
        autoOpened = autoOpened.filter { $0.value > now }
        let known = Set(items.map(\.id))
        var next = (result ?? items).filter { !Self.isExpired($0, now: now) && closed[$0.id] == nil }
        // 서버 응답을 기다리는 카드는 서버가 선점해 목록에서 빠져도 응답을 받을 때까지 둔다.
        for item in items where sending.contains(item.id) && !next.contains(where: { $0.id == item.id }) {
            next.append(item)
        }
        let expired = items.contains { Self.isExpired($0, now: now) && !sending.contains($0.id) }
        if next.contains(where: { !known.contains($0.id) }) {
            // 새 요청이 오면 지난 결과 안내는 지운다.
            noticeGeneration += 1
            notice = nil
        } else if expired {
            notice = Self.expiredNotice
        }
        setItems(next)
    }

    // MARK: 보내기

    /// 글자·숫자판 카드의 값을 보낸다. 값은 이 객체에 남지 않는다.
    func submit(_ item: SecureInputRequest, value: String) async {
        guard item.mode == .text || item.mode == .keypad else { notice = Self.wrongActionNotice; return }
        guard ready(item) else { return }
        guard SecureInputRequest.isValidValue(value, mode: item.mode) else { notice = Self.invalidValueNotice; return }
        await send(item, success: item.mode == .keypad ? Self.pressedNotice : Self.enteredNotice) {
            try await $0.submitSecureInput(id: item.id, mode: item.mode, value: value)
        }
    }

    /// 그림 숫자판 카드에서 키 여섯 개를 순서대로 보낸다. 이 카드에서 받은 키 ID만 쓸 수 있다.
    func submit(_ item: SecureInputRequest, keys: [String]) async {
        guard item.mode == .picture else { notice = Self.wrongActionNotice; return }
        guard ready(item) else { return }
        let available = pictureKeys[item.id] ?? []
        let chosen = keys.compactMap { id in available.first { $0.id == id } }
        guard keys.count == SecureInputPictureKey.selectionLength, chosen.count == keys.count else {
            notice = Self.incompleteKeysNotice
            return
        }
        await send(item, success: Self.pressedNotice) { try await $0.submitSecureInput(id: item.id, keys: chosen) }
    }

    /// 그림 숫자판에서 지금까지 고른 키를 보낸다.
    func submitSelection(_ item: SecureInputRequest) async {
        await submit(item, keys: selections[item.id] ?? [])
    }

    func canFinishScreen(_ item: SecureInputRequest) -> Bool {
        let id = item.id
        guard case .ready(_, let until) = screens[id], now() < until,
              items.contains(item), !finishing.contains(id) else { return false }
        return !sending.contains(id) || controlling.contains(id)
    }

    /// 대기 카드를 끝낸다(인증 성공을 뜻하지 않는다).
    func finish(_ item: SecureInputRequest) async {
        guard item.mode == .wait || item.mode == .screen else { notice = Self.wrongActionNotice; return }
        if item.mode == .screen {
            guard !expireScreen(item), canFinishScreen(item) else { return }
            finishing.insert(item.id)
            if !controlling.contains(item.id), pendingInputs[item.id]?.isEmpty != false {
                await returnControl(item)
            } else { drainInputs(item) }
            return
        }
        guard ready(item) else { return }
        await send(item, success: Self.doneNotice) { try await $0.finishSecureInput(id: item.id) }
    }

    private func returnControl(_ item: SecureInputRequest) async {
        let id = item.id
        // 마지막 휠이 소비한 그림은 반환에도 쓸 수 없다. 처리 순번이 반영되면 drainInputs가 이어서 반환한다.
        guard finishing.contains(id), !expireScreen(item), case .ready = screens[id],
              wheels[id]?.awaitingFrame != true,
              ready(item), let control = controls[id], let service = client as? any SecureScreenService else { return }
        await send(item, success: Self.screenDoneNotice) { _ in
            try await service.finishSecureInput(id: id, control: control)
        }
    }

    /// 카드를 취소한다. 성공·404는 카드를 닫고, 그 밖은 카드를 두고 안내한다.
    func cancel(_ item: SecureInputRequest) async {
        guard ready(item), let client else { return }
        let generation = generation
        let started = begin(item)
        defer { sending.remove(item.id) }
        let text: String
        do {
            try await client.cancelSecureInput(id: item.id)
            close(item, generation: generation)
            text = item.mode == .screen ? "화면 요청을 취소했습니다. 이미 보낸 입력은 취소되지 않습니다." : Self.cancelledNotice
        } catch {
            if (error as? HejoError)?.secureInputFailure == .notFound {
                close(item, generation: generation)
                text = Self.cancelClosedNotice
            } else {
                text = Self.cancelFailedNotice
            }
        }
        if started == noticeGeneration, generation == self.generation { notice = text }
    }

    /// 누를 수 있는 카드인지 본다. 아니면 사유를 안내한다(무표시 없음).
    private func ready(_ item: SecureInputRequest) -> Bool {
        if closed[item.id] != nil {
            notice = Self.alreadyClosedNotice
            return false
        }
        guard let current = items.first(where: { $0.id == item.id }), current == item, client != nil else {
            notice = Self.replacedNotice
            return false
        }
        if Self.isExpired(current, now: now()) {
            setItems(items.filter { $0.id != item.id })
            notice = Self.expiredNotice
            return false
        }
        if sending.contains(item.id) {
            notice = Self.sendingNotice
            return false
        }
        return true
    }

    /// 전송 시작: 보내는 중 표시, 이전 안내 지움, 그림·선택 폐기.
    private func begin(_ item: SecureInputRequest, keepingControl: Bool = false, keepFrame: Bool = false) -> Int {
        sending.insert(item.id)
        noticeGeneration += 1
        if keepFrame {
            clearSentNotice()
            return noticeGeneration
        }
        notice = nil
        if keepingControl {
            clearPreview(item.id)
            screens[item.id] = nil
        } else { purgePicture(item.id) }
        return noticeGeneration
    }

    /// 보내지 않은 글의 안내인가.
    private var showsTextNotice: Bool { notice == Self.textTooLongNotice || notice == Self.textNotAllowedNotice }

    /// 직접 입력을 보낼 때 이전 안내를 지운다. 보내지 않은 글의 안내는 앞서 기다리던 입력이 나가도 남기고,
    /// 사용자가 다시 입력할 때 지운다.
    private func clearSentNotice() {
        if !showsTextNotice { notice = nil }
    }

    private enum Outcome {
        /// 서버가 결과를 정했다. 카드를 닫는다.
        case close(String)
        /// 요청이 아직 대기 중이다. 카드를 두고 사용자가 직접 다시 보낼 수 있다.
        case keep(String)
    }

    private func send(
        _ item: SecureInputRequest, success: String,
        _ call: @escaping @MainActor (any SecureInputService) async throws -> Void
    ) async {
        guard let client, let topicID else { return }
        let generation = generation
        let started = begin(item)
        defer { sending.remove(item.id) }
        let outcome: Outcome
        do {
            try await call(client)
            outcome = .close(success)
        } catch {
            outcome = await Self.outcome(of: error, item: item, client: client, topicID: topicID)
        }
        let text: String
        switch outcome {
        case .close(let message):
            close(item, generation: generation)
            text = message
        case .keep(let message):
            text = message
        }
        if started == noticeGeneration, generation == self.generation { notice = text }
    }

    /// 실패를 안내로 바꾼다. 구별되지 않는 실패(통신·시간 초과 등)는 목록을 새로 읽어 판정한다.
    private static func outcome(
        of error: Error, item: SecureInputRequest, client: any SecureInputService, topicID: String
    ) async -> Outcome {
        // 400은 선점 전 거부라 서버에서 카드가 그대로 대기 중이다. 카드를 두고 고쳐 다시 보내거나 취소할 수 있게 한다.
        if (error as? HejoError)?.isSecureInputNotDelivered == true { return .keep(notDeliveredNotice) }
        switch (error as? HejoError)?.secureInputFailure {
        case .stale: return .close(staleNotice)
        case .rejected: return .close(rejectedNotice)
        case .keypadNotFound: return .close(keypadNotFoundNotice)
        case .notFound: return .close(alreadyClosedNotice)
        case .unconfirmed: return .close(unconfirmedNotice)
        case nil: break
        }
        if item.mode == .screen { return .close(unconfirmedNotice) }
        guard let list = try? await client.secureInputs(topicID: topicID),
              list.contains(where: { $0.id == item.id }) else { return .close(unconfirmedNotice) }
        return .keep(stillOpenNotice)
    }

    /// 카드를 닫는다. 닫은 기록은 세대와 무관하게 남긴다(늦은 목록이 되살리지 못하게).
    private func close(_ item: SecureInputRequest, generation: Int) {
        closed[item.id] = historyDeadline(item)
        guard generation == self.generation else { return }
        setItems(items.filter { $0.id != item.id })
    }

    private func setItems(_ next: [SecureInputRequest]) {
        for item in items where item.mode == .screen && !next.contains(item) { purgePicture(item.id) }
        if items != next { items = next }
        let ids = Set(next.map(\.id))
        if pictureKeys.keys.contains(where: { !ids.contains($0) }) { pictureKeys = pictureKeys.filter { ids.contains($0.key) } }
        if selections.keys.contains(where: { !ids.contains($0) }) { selections = selections.filter { ids.contains($0.key) } }
        if images.keys.contains(where: { !ids.contains($0) }) { images = images.filter { ids.contains($0.key) } }
        if failedPictures.contains(where: { !ids.contains($0) }) { failedPictures = failedPictures.filter { ids.contains($0) } }
        loadTokens = loadTokens.filter { ids.contains($0.key) }
        if loadingPictures.contains(where: { !ids.contains($0) }) { loadingPictures = loadingPictures.filter { ids.contains($0) } }
    }

    // MARK: 전용 인증 화면

    func claimAutoOpen(_ item: SecureInputRequest) -> Bool {
        guard item.mode == .screen, items.contains(item), closed[item.id] == nil,
              !Self.isExpired(item, now: now()), !sending.contains(item.id),
              autoOpened[item.id] == nil else { return false }
        autoOpened[item.id] = historyDeadline(item)
        return true
    }

    private func historyDeadline(_ item: SecureInputRequest) -> Date {
        item.expiresAt == .distantFuture ? now().addingTimeInterval(Self.screenTTL) : item.expiresAt
    }

    func dismissScreen(_ item: SecureInputRequest) {
        guard item.mode == .screen, items.contains(item) else { return }
        purgePicture(item.id)
    }

    func displayFrame(_ item: SecureInputRequest) -> SecureScreenFrame? {
        let time = now()
        guard items.contains(item), time < item.expiresAt else { return nil }
        if case .ready(let frame, let until) = screens[item.id], time < until { return frame }
        guard let preview = previews[item.id], time < preview.until else { return nil }
        return preview.frame
    }

    private func holdPreview(_ id: String) {
        let time = now()
        guard case .ready(let frame, let until) = screens[id], time < until else { return }
        let duration = min(Self.previewTTL, until.timeIntervalSince(time))
        previews[id] = (frame, time.addingTimeInterval(duration))
        previewTimers[id] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.clearPreview(id)
        }
    }

    /// 유지하던 화면을 버린다. `keepImage`면 곧 새 상태가 그림을 정하므로 그림은 그대로 둔다(빈 화면 없이 교체).
    private func clearPreview(_ id: String, keepImage: Bool = false) {
        previewTimers.removeValue(forKey: id)?.cancel()
        if previews[id] != nil { previews[id] = nil }
        if !keepImage { dropImage(id) }
    }

    /// 그림을 메모리에서 지운다(제출·취소·만료·권한 상실과 같은 비밀 유지 규칙).
    private func dropImage(_ id: String) {
        shownImages[id] = nil
        moving.remove(id)
        pipelines[id]?.reset(keepImage: false)
        if screenSizes[id] != nil { screenSizes[id] = nil }
    }

    /// 요청의 그림 표시. 그림을 받은 적이 없으면 nil이다.
    func screenPipeline(_ id: String) -> BrowserFramePipeline? { pipelines[id] }

    /// 시험·보관 확인용: 지금 보이는 그림(관측하지 않는다).
    func screenImage(_ id: String) -> CGImage? { pipelines[id]?.image }

    private func pipeline(for id: String) -> BrowserFramePipeline {
        if let pipeline = pipelines[id] { return pipeline }
        let pipeline = BrowserFramePipeline()
        let sync: @MainActor () -> Void = { [weak self] in self?.syncSize(id) }
        pipeline.onFirstImage = sync
        pipeline.onImageSizeChange = sync
        pipelines[id] = pipeline
        return pipeline
    }

    private func syncSize(_ id: String) {
        let size = pipelines[id]?.imageSize
        if screenSizes[id] != size { screenSizes[id] = size }
    }

    /// 입력 가능한 화면·읽기 전용 미리보기의 PNG를 보인다. 같은 그림이면 아무것도 바꾸지 않는다.
    private func show(_ id: String, _ decoded: BrowserFrameImage?) {
        moving.remove(id)
        guard let decoded else {
            dropImage(id)
            return
        }
        guard !decoded.same(as: shownImages[id]) || pipelines[id]?.image == nil else { return }
        shownImages[id] = decoded
        pictureSequence += 1
        pipeline(for: id).show(decoded.image, seq: pictureSequence)
    }

    /// 움직이는 동안의 표시 전용 그림(JPEG일 수 있음). 파이프라인이 메인 밖에서 풀고 최신 한 장만 그린다.
    private func showMoving(_ id: String, _ preview: SecureScreenPreview) {
        moving.insert(id)
        shownImages[id] = nil
        pictureSequence += 1
        pipeline(for: id).submit(preview.image, seq: pictureSequence)
    }

    /// 움직이는 동안의 표시 전용 그림인가. 기존 읽기 전용 미리보기(`state: preview`)는 PNG이고 스크롤 순번이 없다.
    private static func isMoving(_ preview: SecureScreenPreview) -> Bool {
        preview.imageFormat == .jpeg || preview.scrollID != nil
    }

    /// 카드 한 장에서만 반복한다. 승인 대기 중에도 최신 확인 번호를 받는다.
    func followScreen(_ item: SecureInputRequest, interval: Duration = screenInterval) async {
        let id = item.id
        repeat {
            guard !Task.isCancelled, streams[id] == nil else { return }
            let stream = Task { await self.loadScreen(item, continuous: true) }
            streams[id] = stream
            await withTaskCancellationHandler {
                await stream.value
            } onCancel: { stream.cancel() }
            guard streams[id] == stream else { return }
            streams[id] = nil
            if wheels[id] != nil {
                resetQueue(id)
                holdPreview(id)
                screens[id] = .message(Self.screenChanged)
            }
            if Task.isCancelled {
                resetQueue(id)
                return
            }
            guard controls[id] != nil else { return }
            let delay: Duration
            if case .ready = screens[item.id] {
                let active = (activeUntil[item.id] ?? .distantPast) > now()
                delay = min(interval, active ? Self.activeInterval : Self.idleInterval)
            } else {
                delay = interval
            }
            do { try await Task.sleep(for: delay) } catch { return }
        } while controls[id] != nil
    }

    func loadScreen(_ item: SecureInputRequest, afterInput: Bool = false) async {
        guard streams[item.id] == nil else { return }
        await loadScreen(item, continuous: false, afterInput: afterInput)
    }

    private func loadScreen(_ item: SecureInputRequest, continuous: Bool, afterInput: Bool = false) async {
        let id = item.id
        guard !Task.isCancelled, !refreshingScreens.contains(id), !sending.contains(id),
              (afterInput || !controlling.contains(id)), item.mode == .screen, ready(item),
              let client = client as? any SecureScreenService else { return }
        if expireScreen(item) { return }
        let firstLoad = screens[id] == nil && controls[id] == nil
        let control = controls[id] ?? SecureScreenControl(id: id)
        controls[id] = control
        refreshingScreens.insert(id)
        nextLoadToken += 1
        let token = nextLoadToken
        loadTokens[id] = token
        defer {
            if loadTokens[id] == token {
                loadTokens[id] = nil
                refreshingScreens.remove(id)
            }
        }
        if screens[id] == nil { screens[id] = .loading }
        // 네트워크 왕복 시간까지 포함해 전송 가능 시간을 보수적으로 제한한다.
        var deadline = min(item.expiresAt, now().addingTimeInterval(Self.screenTTL))
        do {
            let state: SecureScreenState
            do {
                if continuous {
                    let stream = try await client.secureScreenStream(id: id, control: control)
                    var received = false
                    for try await next in stream {
                        guard loadTokens[id] == token, !Task.isCancelled else { return }
                        if received { deadline = min(item.expiresAt, now().addingTimeInterval(Self.screenTTL)) }
                        received = true
                        await receive(next, item: item, token: token, deadline: deadline,
                                      afterInput: consumedFrames[id] != nil)
                        guard loadTokens[id] == token else { return }
                    }
                    if !received && !Task.isCancelled {
                        throw HejoError.connectionFailed(.other(code: URLError.networkConnectionLost.rawValue))
                    }
                    return
                }
                state = try await client.secureInputScreenState(id: id, control: control)
            } catch let error as HejoError where error.secureInputFailure == .stale {
                // 탭 전환과 제어권 상실을 구별할 수 없다. 그림과 입력을 먼저 지우고 같은 증명으로만 한 번 재조회한다.
                guard loadTokens[id] == token else { return }
                let canRetry: Bool
                if case .ready = screens[id] { canRetry = true } else { canRetry = firstLoad }
                resetQueue(id)
                clearPreview(id)
                if screenDeadlines[id] != nil {
                    screens[id] = .message(Self.screenChanged)
                }
                guard canRetry else { throw error }
                if firstLoad { try await Task.sleep(for: Self.activeInterval) }
                guard loadTokens[id] == token else { return }
                guard !Task.isCancelled, now() < deadline, !expireScreen(item) else { throw error }
                state = try await client.secureInputScreenState(id: id, control: control)
            }
            await receive(state, item: item, token: token, deadline: deadline, afterInput: afterInput)
        } catch {
            guard loadTokens[id] == token, !Task.isCancelled else { return }
            let failure = (error as? HejoError)?.secureInputFailure
            if expireScreen(item) { return }
            if case HejoError.connectionFailed = error {
                holdPreview(id)
            } else {
                clearPreview(id)
            }
            switch error {
            case HejoError.unauthorized, HejoError.forbidden:
                purgePicture(id)
                screens[id] = .message(Self.screenUnavailable)
                return
            default: break
            }
            if failure == .notFound || failure == .unconfirmed {
                purgePicture(id)
                close(item, generation: generation)
                notice = failure == .notFound ? Self.alreadyClosedNotice : Self.unconfirmedNotice
            } else {
                // 조회만 다시 시도한다. 새 소유권을 발급하거나 입력을 재전송하지 않는다.
                resetQueue(id)
                // 같은 증명으로 연결을 확인했던 기기만 GET 거절 중에도 연결 기한을 갱신한다.
                if failure == .stale, screenDeadlines[id] != nil {
                    screenDeadlines[id] = deadline
                    screens[id] = .message(Self.screenChanged)
                } else {
                    screenDeadlines[id] = nil
                    screens[id] = .message(Self.screenUnavailable)
                }
            }
        }
    }

    // DirectTab의 문서 표식은 48자리 식별자의 앞 16자리다.
    static func documentKey(origin: String, frameID: String) -> String {
        guard frameID.utf8.count == 48, frameID.allSatisfy(\.isHexDigit) else { return origin }
        return origin + "#" + frameID.prefix(16)
    }

    private func receive(_ state: SecureScreenState, item: SecureInputRequest, token: Int,
                         deadline: Date, afterInput: Bool) async {
        let id = item.id
        guard loadTokens[id] == token, !expireScreen(item) else { return }
        if case .preview(let preview) = state, Self.isMoving(preview),
           case .ready(let frame, _) = screens[id], frame.origin == preview.origin {
            receiveMoving(preview, item: item, deadline: deadline)
            return
        }
        var decoded: BrowserFrameImage?
        switch state {
        case .frame(let frame): decoded = await BrowserFrameImage.prepare(frame.preview, previous: shownImages[id])
        case .preview(let preview) where !Self.isMoving(preview):
            decoded = await BrowserFrameImage.prepare(preview, previous: shownImages[id])
        default: break
        }
        guard loadTokens[id] == token, !expireScreen(item) else { return }
        if refreshingScreens.contains(id) { refreshingScreens.remove(id) }
        guard !Task.isCancelled, now() < deadline else {
            purgePicture(id)
            screens[id] = .message(Self.screenExpired)
            return
        }
        if screenDeadlines[id] != deadline { screenDeadlines[id] = deadline }
        if previews[id] != nil { clearPreview(id, keepImage: true) }
        switch state {
        case .waiting:
            resetQueue(id)
            dropImage(id)
            if case .waiting = screens[id] {} else { screens[id] = .waiting }
        case .preview(let preview):
            resetQueue(id)
            if Self.isMoving(preview) { showMoving(id, preview) } else { show(id, decoded) }
            if case .preview(let origin) = screens[id], origin == preview.origin {} else {
                screens[id] = .preview(origin: preview.origin)
            }
        case .confirm(let origin, let confirmationID):
            resetQueue(id)
            dropImage(id)
            screens[id] = .confirm(origin: origin, confirmationID: confirmationID)
        case .frame(let frame):
            if case .ready(let previous, _) = screens[id] {
                let changed = previous.png != frame.png
                let before = Self.documentKey(origin: previous.origin, frameID: previous.frameID)
                let current = Self.documentKey(origin: frame.origin, frameID: frame.frameID)
                // 문서 표식이 없는 구형 서버에서는 외부에서 그림이 바뀌면 입력을 폐기한다.
                if before != current || previous.width != frame.width || previous.height != frame.height ||
                    (frame.scrollID == nil && current == frame.origin && changed && !afterInput) {
                    resetQueue(id)
                } else if previous.scrollID != frame.scrollID {
                    if consumedFrames[id] != nil {
                        // 단건 입력도 휠 증명을 교체한다. 같은 문서에서 기다리던 타자는 유지한다.
                        wheels[id] = nil
                        pendingInputs[id]?.removeAll { !$0.isTyping }
                    } else {
                        resetQueue(id)
                    }
                }
                if afterInput || changed { activeUntil[id] = now().addingTimeInterval(Self.activeWindow) }
            } else {
                activeUntil[id] = now().addingTimeInterval(Self.activeWindow)
            }
            if let proof = frame.scrollID, let sequence = frame.scrollSeq {
                if wheels[id] == nil { wheels[id] = ScreenWheel(id: proof, sequence: sequence) }
                wheels[id]?.receive(sequence: sequence, verified: true)
            }
            show(id, decoded)
            // 같은 화면·같은 기한이면 다시 쓰지 않는다.
            if case .ready(let current, let until) = screens[id], current == frame, until == deadline {} else {
                screens[id] = .ready(frame, until: deadline)
            }
            if consumedFrames[id] != frame.frameID { consumedFrames[id] = nil }
            drainInputs(item)
        }
    }

    /// 입력 가능한 화면을 보던 중 움직이는 동안의 표시 전용 그림이 왔다. 상태(`screens`)와 배지·버튼은 그대로 두고
    /// 그림과 스크롤 반영 순번만 받는다. 휠은 계속 보낼 수 있고 클릭·키는 다음 입력 가능한 화면을 기다린다.
    private func receiveMoving(_ preview: SecureScreenPreview, item: SecureInputRequest, deadline: Date) {
        let id = item.id
        if refreshingScreens.contains(id) { refreshingScreens.remove(id) }
        if previews[id] != nil { clearPreview(id, keepImage: true) }
        // 연결 기한은 그림마다 다시 쓰지 않고 1초 이상 늘어날 때만 갱신한다(화면을 그림마다 다시 그리지 않게).
        if case .ready(let frame, let until) = screens[id], deadline.timeIntervalSince(until) >= 1 {
            screens[id] = .ready(frame, until: deadline)
            screenDeadlines[id] = deadline
        }
        showMoving(id, preview)
        if let proof = preview.scrollID, let sequence = preview.scrollSeq {
            if let wheel = wheels[id], wheel.id != proof {
                // 증명이 바뀌었다. 같은 문서에서 기다리던 타자만 남긴다.
                wheels[id] = nil
                pendingInputs[id]?.removeAll { !$0.isTyping }
            }
            if wheels[id] == nil { wheels[id] = ScreenWheel(id: proof, sequence: sequence) }
            wheels[id]?.receive(sequence: sequence, verified: false)
        }
        drainInputs(item)
    }

    @discardableResult
    func expireScreen(_ item: SecureInputRequest) -> Bool {
        if Self.isExpired(item, now: now()), items.contains(item), !sending.contains(item.id) {
            setItems(items.filter { $0.id != item.id })
            notice = Self.expiredNotice
            return true
        }
        guard let deadline = screenDeadlines[item.id], now() >= deadline else { return false }
        purgePicture(item.id)
        screens[item.id] = .message(Self.screenExpired)
        return true
    }

    func approveScreen(_ item: SecureInputRequest, origin: String, confirmationID: String) async {
        guard case .confirm(let current, let id) = screens[item.id],
              current == origin, id == confirmationID else { return }
        await sendScreen(item) { try await $0.approveSecureScreen(id: item.id, confirmationID: confirmationID, control: $1) }
    }

    /// 빠르게 이어진 타자와 휠만 메모리에 모은다. 클릭은 사용자가 본 화면에서만 보낸다.
    @discardableResult
    func directInput(_ input: ScreenInput, item: SecureInputRequest, frameID: String) -> Bool {
        let id = item.id
        guard case .ready(let frame, _) = screens[id], frame.frameID == frameID,
              !finishing.contains(id), items.contains(item),
              !expireScreen(item), !sending.contains(id) || controlling.contains(id) else { return false }
        if case .wheel(let delta, let point) = input {
            guard (-800...800).contains(delta), delta != 0,
                  (0..<1).contains(point.x), (0..<1).contains(point.y) else { return false }
        }
        if case .text(let text) = input, let reason = Self.screenTextNotice(text) {
            notice = reason
            return false
        }
        // 움직이는 동안의 그림(표시 전용)으로는 클릭하지 않는다.
        if case .click = input, controlling.contains(id) || refreshingScreens.contains(id) || moving.contains(id) ||
            consumedFrames[id] != nil || wheels[id]?.awaitingFrame == true || pendingInputs[id]?.isEmpty == false {
            notice = "화면 갱신 중이라 클릭하지 않았습니다. 갱신 후 화면을 확인하세요."
            return false
        }
        var queue = pendingInputs[id] ?? []
        switch (queue.last, input) {
        case (.text(let previous), .text(let text)) where ScreenText.isValid(previous + text):
            queue[queue.count - 1] = .text(previous + text)
        case (.wheel(let previous, let point), .wheel(let delta, let next))
            where point == next && previous.signum() == delta.signum() && abs(previous + delta) <= 800:
            queue[queue.count - 1] = .wheel(previous + delta, point)
        default:
            guard queue.count < 64 else { notice = Self.sendingNotice; return false }
            queue.append(input)
        }
        pendingInputs[id] = queue
        if showsTextNotice, !input.isWheel { notice = nil }
        if case .click = input {
            drainInputs(item, clickFrame: frameID)
        } else {
            drainInputs(item)
        }
        return true
    }

    func discardPending(_ id: String) {
        guard !finishing.contains(id) else { return }
        pendingInputs[id] = nil
    }

    private func resetQueue(_ id: String) {
        wheels[id] = nil
        finishing.remove(id)
        consumedFrames[id] = nil
        pendingInputs[id] = nil
    }

    private func drainInputs(_ item: SecureInputRequest, clickFrame: String? = nil) {
        let id = item.id
        guard !refreshingScreens.contains(id), !controlling.contains(id), consumedFrames[id] == nil,
              pendingInputs[id]?.isEmpty == false ||
                (finishing.contains(id) && wheels[id]?.awaitingFrame != true) else { return }
        controlling.insert(id)
        Task { @MainActor in
            defer { controlling.remove(id) }
            if let clickFrame, pendingInputs[id]?.isEmpty == false, displayFrame(item)?.frameID != clickFrame {
                resetQueue(id)
                notice = Self.screenChanged
                return
            }
            while case .ready(let frame, _) = screens[id], consumedFrames[id] == nil,
                  let input = pendingInputs[id]?.first {
                // 클릭·키는 처리 순번이 반영된 입력 가능한 화면에서만 보낸다. 휠은 이어서 보낸다.
                if !input.isWheel && (wheels[id]?.awaitingFrame == true || moving.contains(id)) { return }
                pendingInputs[id]?.removeFirst()
                await applyScreen(item, frameID: frame.frameID, input: input, keepFrame: true)
            }
            if pendingInputs[id]?.isEmpty != false { await returnControl(item) }
        }
    }

    func applyScreen(_ item: SecureInputRequest, frameID: String, input: ScreenInput, keepFrame: Bool = false) async {
        let id = item.id
        expireScreen(item)
        guard case .ready(let current, _) = screens[id], current.frameID == frameID,
              consumedFrames[id] != frameID else { return }
        if case .wheel(let distance, let point) = input, let wheel = wheels[id] {
            guard let sequence = wheel.reserve() else {
                resetQueue(id)
                screens[id] = .message(Self.screenChanged)
                return
            }
            await sendScreen(item, keepFrame: true, wheel: wheel) { client, control in
                try await client.submitSecureScreen(id: id, scrollID: wheel.id, scrollSeq: sequence,
                                                    scroll: distance, x: point.x, y: point.y, control: control)
            }
            return
        }
        guard wheels[id]?.awaitingFrame != true, !moving.contains(id) else { return }
        if keepFrame { consumedFrames[id] = frameID }
        await sendScreen(item, keepFrame: keepFrame) { client, control in
            switch input {
            case .click(let point):
                try await client.submitSecureScreen(id: id, frameID: frameID, x: point.x, y: point.y, control: control)
            case .text(let text):
                try await client.submitSecureScreen(id: id, frameID: frameID, text: text, control: control)
            case .key(let key):
                try await client.submitSecureScreen(id: id, frameID: frameID, key: key, control: control)
            case .scroll(let distance):
                try await client.submitSecureScreen(id: id, frameID: frameID, scroll: distance, control: control)
            case .wheel(let distance, let point):
                try await client.submitSecureScreen(id: id, frameID: frameID, scroll: distance,
                                                    x: point.x, y: point.y, control: control)
            }
        }
    }

    /// 승인·입력을 전송 전에 소비한다. 직접 입력의 stale은 입력을 버리고 화면만 다시 읽는다.
    private func sendScreen(
        _ item: SecureInputRequest, keepFrame: Bool = false, wheel: ScreenWheel? = nil,
        call: @MainActor (any SecureScreenService, SecureScreenControl) async throws -> Void
    ) async {
        let id = item.id
        guard item.mode == .screen, !refreshingScreens.contains(id), !expireScreen(item),
              ready(item), let control = controls[id], let client = client as? any SecureScreenService else { return }
        let generation = generation
        // 연속 휠은 controlling이 직렬화한다. 취소 버튼과 그림을 POST마다 바꾸지 않는다.
        let started = wheel == nil ? begin(item, keepingControl: true, keepFrame: keepFrame) : noticeGeneration
        nextLoadToken += 1
        let token = nextLoadToken
        sendTokens[id] = token
        do {
            try await call(client, control)
        } catch {
            if let wheel {
                guard wheels[id] === wheel else { return }
            } else { sending.remove(id) }
            guard sendTokens[id] == token else { return }
            sendTokens[id] = nil
            let failure = (error as? HejoError)?.secureInputFailure
            if failure == .stale || (error as? HejoError)?.isSecureInputNotDelivered == true {
                resetQueue(id)
                if expireScreen(item) { return }
                if keepFrame && failure == .stale {
                    holdPreview(id)
                    screens[id] = .message(Self.screenChanged)
                    await loadScreen(item, afterInput: true)
                    return
                }
                clearPreview(id)
                screens[id] = .message(failure == .stale ? Self.screenChanged : Self.invalidValueNotice)
            } else {
                close(item, generation: generation)
                if started == noticeGeneration, generation == self.generation {
                    notice = failure == .notFound ? Self.alreadyClosedNotice : Self.unconfirmedNotice
                }
            }
            return
        }
        if wheel == nil { sending.remove(id) }
        guard sendTokens[id] == token else { return }
        sendTokens[id] = nil
        if wheel != nil { return }
        if started == noticeGeneration { clearSentNotice() }
        if finishing.contains(id), pendingInputs[id]?.isEmpty != false { return }
        await loadScreen(item, afterInput: keepFrame)
    }

    enum ScreenInput: CustomReflectable, CustomStringConvertible {
        case click(CGPoint)
        case scroll(Int)
        case wheel(Int, CGPoint)
        case text(String)
        case key(String)
        var isWheel: Bool {
            if case .wheel = self { return true }
            return false
        }
        var isTyping: Bool {
            switch self {
            case .key, .text: return true
            default: return false
            }
        }
        var description: String { "ScreenInput" }
        var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    // MARK: 그림(메모리에만)

    /// 카드의 그림을 읽는다. 그림 숫자판은 키를 한 번만 받고(재조회로 배열이 바뀌지 않는다),
    /// 대기 카드의 표시 그림은 부를 때마다 새로 받는다(QR 갱신). 말풍선 경로는 이것을 부르지 않는다.
    func loadPicture(_ item: SecureInputRequest) async {
        guard let client, let current = items.first(where: { $0.id == item.id }), closed[item.id] == nil,
              !sending.contains(item.id), !loadingPictures.contains(item.id),
              current.mode == .picture || (current.mode == .wait && current.image) else { return }
        if current.mode == .picture, pictureKeys[item.id] != nil { return }
        let generation = generation
        nextLoadToken += 1
        let token = nextLoadToken
        loadTokens[item.id] = token
        loadingPictures.insert(item.id)
        // 실패 표시는 여기서 지우지 않는다(성공할 때만 지운다. 실패가 이어질 때 표시가 깜박이지 않게).
        let result: Result<SecureInputPicture, Error>
        do { result = .success(try await client.secureInputPicture(id: item.id)) } catch { result = .failure(error) }
        // 그 사이 폐기(purge·stop·카드 소멸·보내기·취소)가 있었으면 이 조회의 표식이 사라졌다: 받은 것을 버린다.
        guard loadTokens[item.id] == token else { return }
        loadTokens[item.id] = nil
        loadingPictures.remove(item.id)
        guard generation == self.generation, items.contains(where: { $0.id == item.id }),
              closed[item.id] == nil, !sending.contains(item.id) else { return }
        switch (current.mode, result) {
        case (.picture, .success(.keys(let keys))):
            pictureKeys[item.id] = keys
            selections[item.id] = []
            failedPictures.remove(item.id)
        case (.wait, .success(.image(let png))):
            images[item.id] = png
            failedPictures.remove(item.id)
        default:
            // 실패(404 포함)·모드와 다른 그림: 이전 그림을 버리고 카드별 실패 표시만 남긴다. 카드는 서버 목록이 정한다.
            images[item.id] = nil
            failedPictures.insert(item.id)
        }
    }

    /// 마지막 그림 조회가 실패했는가(화면이 "그림을 받지 못했습니다"와 다시 받기 단추를 보인다).
    func pictureFailed(for id: String) -> Bool { failedPictures.contains(id) }

    /// 그림 숫자판의 키(받기 전이면 nil).
    func pictureKeys(for id: String) -> [SecureInputPictureKey]? { pictureKeys[id] }

    /// 대기 카드의 표시 그림(받기 전이면 nil).
    func image(for id: String) -> Data? { images[id] }

    /// 고른 키 개수(화면은 어떤 키를 골랐는지 보이지 않고 개수만 가린 점으로 보인다).
    func selectionCount(for id: String) -> Int { selections[id]?.count ?? 0 }

    /// 그림 키 하나를 고른다(반복 가능, 여섯 개까지). 이 카드에서 받은 키만 받는다.
    func select(_ keyID: String, for item: SecureInputRequest) {
        guard items.contains(where: { $0.id == item.id }), !sending.contains(item.id),
              pictureKeys[item.id]?.contains(where: { $0.id == keyID }) == true else { return }
        var selection = selections[item.id] ?? []
        guard selection.count < SecureInputPictureKey.selectionLength else { return }
        selection.append(keyID)
        selections[item.id] = selection
    }

    /// 마지막으로 고른 키 하나를 지운다.
    func deleteLast(for item: SecureInputRequest) {
        guard var selection = selections[item.id], !selection.isEmpty, !sending.contains(item.id) else { return }
        selection.removeLast()
        selections[item.id] = selection
    }

    /// 그림·키·선택 순서를 모두 지운다. 언제 불러도 안전하다: 카드는 목록에 그대로 남고, 그림은 다시 `loadPicture`로 받는다.
    /// 카드 화면을 떠날 때(뷰가 사라짐·보이는 주제가 바뀜) 화면과 `TerminalModel`이 부른다.
    func purgePictures() {
        streams.values.forEach { $0.cancel() }
        streams.removeAll()
        sendTokens.removeAll()
        consumedFrames.removeAll()
        wheels.removeAll()
        finishing.removeAll()
        pendingInputs.removeAll()
        previewTimers.values.forEach { $0.cancel() }
        previewTimers.removeAll()
        previews.removeAll()
        // 그림 표시도 지운다(보이던 레이어의 그림까지 비운다).
        let shown = pipelines
        pipelines.removeAll()
        shown.values.forEach { $0.reset(keepImage: false) }
        shownImages.removeAll()
        moving.removeAll()
        if !screenSizes.isEmpty { screenSizes = [:] }
        activeUntil.removeAll()
        controls.removeAll()
        screenDeadlines.removeAll()
        refreshingScreens.removeAll()
        if !screens.isEmpty { screens = [:] }
        if !pictureKeys.isEmpty { pictureKeys = [:] }
        if !selections.isEmpty { selections = [:] }
        if !images.isEmpty { images = [:] }
        if !failedPictures.isEmpty { failedPictures = [] }
        // 진행 중인 조회의 결과는 도착해도 저장하지 않는다.
        loadTokens = [:]
        if !loadingPictures.isEmpty { loadingPictures = [] }
    }

    private func purgePicture(_ id: String) {
        streams.removeValue(forKey: id)?.cancel()
        sendTokens[id] = nil
        resetQueue(id)
        clearPreview(id)
        pipelines.removeValue(forKey: id)?.reset(keepImage: false)
        activeUntil[id] = nil
        controls[id] = nil
        screenDeadlines[id] = nil
        refreshingScreens.remove(id)
        screens[id] = nil
        pictureKeys[id] = nil
        selections[id] = nil
        images[id] = nil
        failedPictures.remove(id)
        loadTokens[id] = nil
        loadingPictures.remove(id)
    }

    /// 시험이 메모리에 그림 자료가 남았는지 본다.
    var holdsPictureData: Bool {
        !pictureKeys.isEmpty || !selections.isEmpty || !images.isEmpty || !screens.isEmpty
            || !previews.isEmpty || hasScreenImages
    }

    /// 요청별 그림 표시에 그림이 남았는가.
    var hasScreenImages: Bool {
        !screenSizes.isEmpty || !shownImages.isEmpty || pipelines.values.contains { $0.image != nil }
    }

    // MARK: 표시 도우미

    nonisolated static func isExpired(_ item: SecureInputRequest, now: Date) -> Bool {
        now >= item.expiresAt
    }

    /// 남은 시간 문구("남은 시간 4:59"). 지났으면 "만료됨".
    nonisolated static func remainingText(expires: Int, now: Date) -> String {
        let seconds = Int((TimeInterval(expires) - now.timeIntervalSince1970).rounded(.up))
        guard seconds > 0 else { return expiredText }
        return "남은 시간 \(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}

/// 헤드 전달이 진행 중인 주제를 이벤트로 따라간다. `TerminalModel`이 보안 입력 목록을 읽을 주제를 정할 때 쓴다.
/// 전달 id와 주제 id만 기억한다(본문·값 없음).
struct HeadDeliveryWatch: Equatable {
    /// 따라가는 헤드 프로필. 없으면 아무것도 기억하지 않는다.
    private(set) var profile: String?
    /// 진행 중인 헤드 전달 id → 주제 id.
    private var running: [String: String] = [:]
    /// 가장 최근에 헤드 전달이 움직인 주제부터.
    private var recent: [String] = []

    /// 관제실 프로젝트 id. 그 프로젝트 주제의 상태(`topic.updated`)로도 진행 여부를 따라간다.
    private(set) var projectID: String?

    /// 헤드가 바뀌면 이전 헤드의 전달을 잊는다.
    mutating func reset(profile: String?, projectID: String? = nil) {
        self.profile = profile
        self.projectID = projectID
        running = [:]
        recent = []
    }

    /// 헤드 전달이 진행 중이어야 하는 주제 상태(작업 중·허락 대기·질문 대기).
    static func isRunning(_ status: TopicStatus) -> Bool {
        status == .boarding || status.needsUserAnswer
    }

    /// 이벤트 없이 알게 된 진행 중인 헤드 주제(연결 직후 관제실 주제 상태 등)를 더한다.
    /// 전달 id를 모르므로 주제 표식으로 둔다. 그 주제의 완료·상태 변화·헤드 대기 전환에서 지운다.
    mutating func seed(topicIDs: [String]) {
        guard let profile, !profile.isEmpty else { return }
        for topicID in topicIDs.reversed() { mark(Self.topicKey(topicID), topicID: topicID) }
    }

    private static func topicKey(_ topicID: String) -> String { "topic:" + topicID }

    /// 헤드 전달이 진행 중인 주제(가장 최근 것). 없으면 nil.
    var activeTopicID: String? {
        let topics = Set(running.values)
        return recent.first { topics.contains($0) }
    }

    /// 이벤트를 반영한다. 헤드의 `message.activity`면 참(목록을 바로 읽을 신호).
    @discardableResult
    mutating func observe(_ event: HejoEvent) -> Bool {
        guard let profile, !profile.isEmpty else { return false }
        switch event {
        case .messageCreated(let data):
            for delivery in data.deliveries where delivery.recipientProfile == profile
                && (delivery.state == .queued || delivery.state == .running) {
                mark(delivery.id, topicID: data.topicID)
            }
            let message = data.message
            if message.authorKind == .agent, message.authorProfile == profile, message.state == .streaming,
               let deliveryID = message.deliveryID {
                mark(deliveryID, topicID: data.topicID)
            }
        case .messageDelta(let data) where data.authorProfile == profile:
            mark(data.deliveryID, topicID: data.topicID)
        case .messageActivity(let data) where data.authorProfile == profile:
            mark(data.deliveryID, topicID: data.topicID)
            return true
        case .messageCompleted(let data) where data.message.state != .streaming && !data.message.replyPart:
            running[data.delivery.id] = nil
            if let deliveryID = data.message.deliveryID { running[deliveryID] = nil }
            if data.message.authorProfile == profile || data.delivery.recipientProfile == profile {
                running[Self.topicKey(data.topicID)] = nil
            }
        case .topicUpdated(let data) where projectID != nil && data.topic.projectID == projectID:
            if Self.isRunning(data.topic.status) {
                if !running.values.contains(data.topic.id) { mark(Self.topicKey(data.topic.id), topicID: data.topic.id) }
            } else {
                running = running.filter { $0.value != data.topic.id }
            }
        case .agentStatus(let data) where data.profile == profile && (data.status == .standby || data.status == .delayed):
            if let topicID = data.topicID {
                running = running.filter { $0.value != topicID }
            } else {
                running = [:]
            }
        default:
            break
        }
        recent = recent.filter { Set(running.values).contains($0) }
        return false
    }

    private mutating func mark(_ deliveryID: String, topicID: String) {
        running[deliveryID] = topicID
        recent.removeAll { $0 == topicID }
        recent.insert(topicID, at: 0)
    }
}
