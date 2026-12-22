// 설정 > 업무 관리 > 관제실 > 음성대화(`/head/voice`, 계약 6절 "헤드 음성대화")와 이 Mac의 통화 설정.
// 서버 값은 서버가 돌려준 값으로만 보인다. 켜기 전에는 '음성대화 켜기'를 누른 때 말고는 헤드 프로필에 아무것도 쓰지 않는다.
import Foundation
import HejoCore

enum VoiceSettingsText {
    static let title = "음성대화"
    static let explain = "헤드와 말로 대화해요. 바꾼 값은 다음 통화부터 적용돼요."
    static let loading = "불러오는 중이에요."
    static let saving = "저장하는 중이에요."

    // 켜기 전 안내
    static let consentTitle = "켜기 전에 확인해 주세요"
    static let consentScope = "헤드 프로필의 다른 Hermes 음성 기능(데스크톱 통화, 음성 입력, 메신저 음성 메모)에도 적용돼요. 글로 하는 대화와 다른 직원은 그대로예요."
    static let consentAudio = "통화하는 동안 내 말소리가 OpenAI로 전송돼요. HEJO는 소리를 저장하지 않아요."
    static let consentAccount = "ChatGPT 계정으로만 쓰고, 요금제의 음성 한도 안에서 통화해요."
    static let consentUndo = "언제든 끌 수 있고, 끄면 켜기 전 값으로 되돌려요."
    static let enable = "음성대화 켜기"
    static let enabling = "켜는 중이에요."
    static let enabled = "음성대화를 켰어요."

    /// 켜면 계정 방식이 무엇으로 바뀌는지.
    static func consentAuth(_ auth: String) -> String {
        switch auth {
        case "api_key": "지금은 OpenAI API 키 방식이에요. 켜면 ChatGPT 계정으로 바뀌어요."
        case "nous": "지금은 Nous 크레딧 방식이에요. 켜면 ChatGPT 계정으로 바뀌어요."
        case "auto": "지금은 Hermes가 계정을 자동으로 골라요. 켜면 ChatGPT 계정만 쓰도록 바뀌어요."
        default: "지금은 ‘\(auth)’ 방식이에요. 켜면 ChatGPT 계정으로 바뀌어요."
        }
    }

    // 서버 값
    static let account = "음성 계정"
    static let accountNote = "ChatGPT 요금제의 음성 한도를 써요."
    static let accountValue = "ChatGPT 계정"
    static let model = "가벼운 모델"
    static let modelNote = "평소 음성 질문에 빠르게 답해요. 고급 답을 요청하면 헤드의 원래 모델이 답해요."
    static let modelNone = "정하지 않음"
    static let modelNoneNote = "정하지 않으면 헤드의 원래 모델이 추론 없이 답해서 느릴 수 있어요."
    static let modelsLoading = "모델 목록을 불러오는 중이에요."
    static let modelsEmpty = "Hermes가 고를 수 있는 모델을 주지 않았어요."
    static let voice = "목소리"
    static let voiceDefault = "기본"
    static let instructions = "말투"
    static let instructionsNote = "헤드가 말할 때 지킬 점이에요. Enter로 저장하고 Shift+Enter로 줄을 바꿔요."
    static let instructionsPlaceholder = "예) 짧고 편안한 존댓말로 말해 줘"
    static let save = "저장"
    static let discard = "되돌리기"
    static let saved = "저장했어요. 다음 통화부터 적용돼요."

    /// 남은 글자 또는 넘친 글자.
    static func remaining(_ count: Int) -> String {
        count >= 0 ? "\(count)자 남음" : "\(-count)자 넘었어요. 줄이면 저장할 수 있어요."
    }

    static func voiceName(_ voice: String) -> String { voice.isEmpty ? voiceDefault : voice.capitalized }

    // 끄기
    static let turnOff = "음성대화 끄기"
    static let turningOff = "되돌리는 중이에요."
    static let turnOffNote = "HEJO가 바꾼 값만 켜기 전으로 돌아가요. 그 사이 직접 고친 값은 그대로 둬요."
    static let turnOffTitle = "음성대화를 끌까요?"
    static let turnOffMessage = turnOffNote + " 통화 중이면 통화도 끝나요."
    static let turnOffConfirm = "끄기"
    static let restore = "이전 값으로 되돌리기"
    static let restoreNote = "HEJO가 전에 바꾼 음성 값이 남아 있어요. " + turnOffNote
    static let restoreMissingNote = "헤드를 해제하기 전에 음성대화를 켰다면 여기서 되돌릴 수 있어요. " + turnOffNote
    static let restoreTitle = "이전 값으로 되돌릴까요?"
    static let restoreConfirm = "되돌리기"
    static let turnedOff = "켜기 전 값으로 되돌렸어요."
    static let turnedOffStillReady = "켜기 전 값으로 되돌렸어요. 켜기 전에도 ChatGPT 계정 방식이어서 음성대화를 계속 쓸 수 있어요."
    static let nothingToRestore = "HEJO가 바꾼 값이 없어 되돌릴 것이 없어요."

    // 이 Mac
    static let thisMac = "이 Mac의 통화 설정"
    static let greeting = "연결되면 먼저 인사하기"
    static let keepsWhenClosed = "터미널을 닫아도 통화 이어가기"
    static let idle = "조용하면 자동으로 끊기"
    static let idleNote = "말이 없는데 통화가 켜져 있는 일을 막아요."

    // 상태
    static let reload = "다시 불러오기"
    static let moved = "다른 곳에서 헤드나 음성 설정이 바뀌어 지금 값을 다시 불러왔어요. 확인하고 다시 해 주세요."

    static func problem(_ error: HeadVoiceSettingsError) -> String {
        switch error {
        case .headMissing: "헤드를 먼저 정해 주세요. 위의 ‘헤드’에서 직원을 고르면 음성대화를 켤 수 있어요."
        case .unsupported: "서버의 hejo_app 플러그인이 음성대화를 아직 몰라요. 플러그인을 업데이트한 뒤 다시 불러와 주세요."
        case .disconnected: "서버에 연결되어 있지 않아요. 연결한 뒤 다시 해 주세요."
        case .hermes: "Hermes가 음성 설정을 처리하지 못했어요. 잠시 뒤 다시 해 주세요."
        case .failed(let message): message
        }
    }
}

@MainActor
final class VoiceSettingsModel: ObservableObject {
    enum State: Equatable {
        /// 화면에 없다. 값을 들고 있지 않는다.
        case idle
        case loading
        case loaded(HeadVoice)
        case failed(HeadVoiceSettingsError)
    }

    /// 진행 중인 저장. 안내도 이 자리에 보인다.
    enum Action: Equatable { case enabling, model, voice, instructions, turningOff }

    struct Notice: Equatable {
        var place: Action
        var text: String
        var isProblem: Bool
    }

    /// 누른 사이에 헤드나 설정이 바뀌어 보내지 않았다.
    private struct Moved: Error { let voice: HeadVoice }

    let preferences: VoicePreferences
    /// 끄기(되돌리기)에 성공했을 때. `App/`가 진행 중인 통화를 끝내도록 잇는다.
    var onTurnedOff: () -> Void = {}

    @Published private(set) var state: State = .idle
    @Published private(set) var action: Action?
    @Published private(set) var notice: Notice?
    @Published private(set) var modelOptions: ModelOptions?
    @Published private(set) var modelOptionsState: AgentSettingsModel.ModelOptionsState = .idle
    /// 아직 저장하지 않은 말투. 없으면 서버 값을 보인다.
    @Published private var draft: String?
    /// 입력이 아닌 일로 말투 칸의 글이 바뀔 때마다 오른다. 화면은 칸을 새로 만든다
    /// (글만 바꿔 넣으면 앞선 입력의 실행 취소 기록이 새 글과 어긋나 ⌘Z가 예외를 던진다).
    @Published private(set) var instructionsRevision = 0

    private let api: any SettingsServerAPI
    private let confirmation: any ConfirmationPrompting
    /// 화면을 떠나거나 다시 읽는 동안 맡아 둔 말투(메모리만). 같은 헤드를 다시 읽으면 돌려놓는다.
    private var keptDraft: (profile: String, text: String)?
    /// 화면 값의 세대. 지난 세대의 응답은 화면에 쓰지 않는다.
    private var request = 0
    /// 연결의 세대. 서버가 바뀌면 지난 저장의 결과를 모두 버린다.
    private var epoch = 0
    /// 관제실 화면이 마지막으로 안 헤드.
    private var head: String?

    init(api: any SettingsServerAPI, confirmation: any ConfirmationPrompting, preferences: VoicePreferences) {
        self.api = api
        self.confirmation = confirmation
        self.preferences = preferences
    }

    // MARK: 계산된 값

    var voice: HeadVoice? {
        if case .loaded(let voice) = state { voice } else { nil }
    }

    /// 켜진 뒤의 값. 켜기 전에는 `nil`이라 값을 고치는 동작이 아무것도 보내지 않는다.
    private var enabled: HeadVoice? { voice.flatMap { $0.ready ? $0 : nil } }

    var canTurnOff: Bool { voice?.restorable ?? (state == .failed(.headMissing)) }

    var modelChoice: AgentModelChoice {
        AgentModelChoice(options: modelOptions, current: voice?.model.map { AgentModelRef(provider: $0.provider, id: $0.id) })
    }

    /// 말투 칸의 글.
    var instructions: String { draft ?? voice?.instructions ?? "" }
    /// 남은 글자(서버와 같이 코드 포인트로 센다). 넘치면 음수다. 넘친 글은 잘라 내지 않고 저장만 막는다.
    var instructionsRemaining: Int { HeadVoice.instructionsMaxCharacters - instructions.unicodeScalars.count }
    var instructionsChanged: Bool { draft != nil }
    var canSaveInstructions: Bool { enabled != nil && instructionsChanged && instructionsRemaining >= 0 && action == nil }

    // MARK: 읽기

    /// 화면이 나타날 때와 '다시 불러오기'. 이전 값은 먼저 비운다.
    func load() async {
        invalidate(to: .loading)
        // 저장이 끝나기 전에 읽으면 저장 전 값일 수 있다. 끝난 뒤 `write`가 다시 읽는다.
        guard action == nil else { return }
        let request = request
        do {
            let voice = try await api.headVoice()
            guard request == self.request else { return }
            accept(voice)
            await loadModels()
        } catch {
            guard request == self.request else { return }
            state = error is CancellationError ? .idle : .failed(HeadVoiceSettingsError(error))
        }
    }

    /// 화면을 떠날 때.
    func leave() { invalidate(to: .idle) }

    func loadModels() async {
        guard let voice = enabled else { return }
        let request = request
        modelOptionsState = .loading
        do {
            let options = try await api.modelOptions(profile: voice.profile)
            guard request == self.request else { return }
            modelOptions = options
            modelOptionsState = .loaded
        } catch {
            guard request == self.request else { return }
            modelOptionsState = .failed((error as? SettingsAPIError)?.displayText ?? "모델 목록을 불러오지 못했어요.")
        }
    }

    /// 다른 서버에 연결됐다. 저장하지 않은 글까지 모두 버린다.
    func connectionChanged() {
        epoch += 1
        action = nil
        head = nil
        let visible = state != .idle
        invalidate(to: visible ? .loading : .idle)
        keptDraft = nil
        if visible { Task { await load() } }
    }

    /// 관제실 화면이 아는 헤드가 바뀌었다. `nil`은 아직 모른다는 뜻이다.
    func headChanged(to profile: String?) {
        guard let profile, profile != head else { return }
        let first = head == nil
        head = profile
        switch state {
        case .idle: return
        case .loaded(let voice) where voice.profile == profile: return
        case .failed(.headMissing): if profile.isEmpty { return }
        // 화면을 열며 헤드와 음성 설정을 함께 읽는 중이다.
        case .loading, .failed: if first { return }
        case .loaded: break
        }
        invalidate(to: .loading)
        Task { await load() }
    }

    private func invalidate(to next: State) {
        if let voice, let draft { keptDraft = (voice.profile, draft) }
        request += 1
        draft = nil
        instructionsRevision += 1
        notice = nil
        modelOptions = nil
        modelOptionsState = .idle
        state = next
    }

    private func accept(_ voice: HeadVoice) {
        let before = instructions
        defer { if instructions != before { instructionsRevision += 1 } }
        state = .loaded(voice)
        if let kept = keptDraft {
            if kept.profile != voice.profile {
                keptDraft = nil
            } else if voice.ready {
                keptDraft = nil
                draft = kept.text
            }
        }
        if draft == voice.instructions { draft = nil }
    }

    // MARK: 켜기·끄기

    /// 영향 안내 아래의 '음성대화 켜기'를 누른 때만 부른다.
    func enable() async {
        guard let shown = voice, !shown.ready else { return }
        // 안내에 보인 헤드와 계정 방식이 그대로일 때만 켠다.
        await write(.enabling, HeadVoiceChange(), shown: shown) { !$0.ready && $0.auth == shown.auth }
    }

    func turnOff() async {
        guard canTurnOff, action == nil else { return }
        let epoch = epoch
        let on = enabled != nil
        let ok = await confirmation.confirm(
            title: on ? VoiceSettingsText.turnOffTitle : VoiceSettingsText.restoreTitle,
            message: on ? VoiceSettingsText.turnOffMessage : VoiceSettingsText.turnOffNote,
            confirmTitle: on ? VoiceSettingsText.turnOffConfirm : VoiceSettingsText.restoreConfirm)
        guard ok, epoch == self.epoch else { return }
        await perform(.turningOff) { [api] in try await api.resetHeadVoice().voice }
    }

    // MARK: 값 바꾸기

    /// `nil`은 '정하지 않음'이다.
    func setModel(_ model: AgentModelRef?) async {
        let next = model.map { ModelRef(provider: $0.provider, id: $0.id) }
        guard let shown = enabled, next != shown.model else { return }
        await write(.model, HeadVoiceChange(model: next.map { .set($0) } ?? .clear), shown: shown) { $0.ready }
    }

    func setVoice(_ name: String) async {
        guard let shown = enabled, name != shown.voice, name.isEmpty || shown.voices.contains(name) else { return }
        await write(.voice, HeadVoiceChange(voice: name), shown: shown) { $0.ready }
    }

    func editInstructions(_ text: String) {
        guard let voice = enabled else { return }
        let next = text == voice.instructions ? nil : text
        guard next != draft else { return }
        draft = next
        if notice?.place == .instructions { notice = nil }
    }

    func discardInstructions() {
        guard draft != nil else { return }
        draft = nil
        instructionsRevision += 1
        if notice?.place == .instructions { notice = nil }
    }

    func saveInstructions() async {
        guard canSaveInstructions, let shown = enabled, let text = draft else { return }
        await write(.instructions, HeadVoiceChange(instructions: text), shown: shown) { $0.ready }
    }

    // MARK: 저장

    /// 보내기 직전에 헤드와 켜짐을 다시 확인한다. 채팅이나 다른 기기에서 헤드가 바뀌었으면 새 헤드에 쓰지 않고 새 값을 보인다.
    private func write(
        _ kind: Action, _ change: HeadVoiceChange, shown: HeadVoice, unchanged: (HeadVoice) -> Bool
    ) async {
        let epoch = epoch
        await perform(kind) { [api] in
            let fresh = try await api.headVoice()
            guard epoch == self.epoch else { throw CancellationError() }
            guard fresh.profile == shown.profile, unchanged(fresh) else { throw Moved(voice: fresh) }
            return try await api.setHeadVoice(change)
        }
    }

    private func perform(_ kind: Action, _ work: () async throws -> HeadVoice?) async {
        guard action == nil else { return }
        let epoch = epoch, request = request
        action = kind
        notice = nil
        let result: Result<HeadVoice?, any Error>
        do { result = .success(try await work()) } catch { result = .failure(error) }
        guard epoch == self.epoch else { return }
        action = nil
        if kind == .turningOff, case .success = result { onTurnedOff() }
        guard request == self.request else {
            if state == .loading { await load() }
            return
        }
        switch result {
        case .success(let voice?):
            accept(voice)
            notice = Notice(place: kind, text: Self.doneText(kind, voice), isProblem: false)
        case .success(nil):
            invalidate(to: .failed(.headMissing))
            notice = Notice(place: kind, text: VoiceSettingsText.turnedOff, isProblem: false)
        case .failure(let moved as Moved):
            invalidate(to: .loading)
            accept(moved.voice)
            // 새 값에는 그 칸이 없을 수 있어 늘 보이는 맨 위 자리에 알린다.
            notice = Notice(place: .enabling, text: VoiceSettingsText.moved, isProblem: true)
        case .failure(let error):
            let problem = HeadVoiceSettingsError(error)
            if problem == .headMissing || problem == .unsupported {
                invalidate(to: .failed(problem))
            } else {
                // 고르기 칸은 마지막으로 읽은 서버 값으로 돌아가고, 말투 칸의 글은 남는다.
                notice = Notice(place: kind, text: VoiceSettingsText.problem(problem), isProblem: true)
            }
        }
        if modelOptionsState == .idle { await loadModels() }
    }

    private static func doneText(_ kind: Action, _ voice: HeadVoice) -> String {
        switch kind {
        case .enabling: VoiceSettingsText.enabled
        case .turningOff: voice.ready ? VoiceSettingsText.turnedOffStillReady : VoiceSettingsText.turnedOff
        case .model, .voice, .instructions: VoiceSettingsText.saved
        }
    }
}
