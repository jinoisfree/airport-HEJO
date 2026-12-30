// 설정 > 업무 관리 > 관제실의 서버 상태(헤드 지정·정리 담당·정리 상태·직원별 헤드 관리·기억 다시 만들기)와
// 직원 탭의 '관제탑 관리'·'고용 템플릿', 펫 탭의 '관제실 칸'(이 Mac 설정). 작업 head-control-room, 계약 V7.5·V7.6.
// 먼저 말 걸기(`GET`·`PUT /head/proactive`, V7.8)도 이 모델이 맡는다.
// 서버 값은 바꾼 뒤 서버가 돌려준 값(또는 다시 읽은 값)으로만 화면을 정한다.
import Foundation
import HejoCore

enum ControlRoomSettingsText {
    static let releaseTitle = "헤드를 해제할까요?"
    static let releaseNote = "해제해도 헤드 기억과 관제실의 지난 대화는 남아요. 기억 주입·자동 정리만 멈추고, 다시 지정하면 그대로 이어 써요."
    static let unassigned = "지정 안 함"
    static let automaticMemory = "자동 (hejo-memory)"
    static let memoryProfileHint = "자동으로 두면 기억 정리 전용 프로필을 필요할 때 만들어요. 사용할 수 없으면 헤드가 별도 세션에서 정리해요. 직접 지정할 때는 프로젝트에 속하지 않은 프로필을 골라 주세요."
    static let hiddenRolesNote = "정리 담당과 고용 템플릿으로 정한 프로필은 직원 목록과 구성원 후보에 나오지 않아요."
    static let revisionConflict = "다른 곳(채팅 등)에서 헤드 지정이 먼저 바뀌었어요. 지금 값을 다시 불러왔으니 확인하고 다시 골라 주세요."
    static let scopeExplain = "켬 = 관제탑이 이 직원의 대화를 기억하고 이 직원에게 일을 연결해요. 기본은 켬이에요."
    static let scopeChatHint = "헤드가 지정돼 있으면 헤드에게 직원 이름을 말하고 관리를 켜거나 꺼 달라고 할 수 있어요. 변경은 바로 적용돼요."
    static let managedOffMessage = "이 직원에게서만 나온 기억이 지워지고 섞인 주제는 다시 정리돼요. 관제탑이 이 직원에게 연결하지 않아요."
    static func managedOffTitle(_ name: String) -> String { "\(name)의 헤드 관리를 끌까요?" }
    static let headSelfLocked = "헤드 자신은 관리를 끌 수 없어요."
    static let independent = "독립 운영"
    static let agentManagedToggle = "관제탑이 이 직원의 대화를 기억하고 일을 연결해요"
    static let agentManagedOffNote = "끄면 독립 운영이에요. 이 직원의 대화는 헤드가 기억하지 않아요."
    static let agentManagedHeadNote = "이 직원은 지금의 헤드라 관리를 끌 수 없어요."
    static let rebuildTitle = "기억을 다시 만들까요?"
    static let rebuildMessage = "사용자가 고친 기억은 그대로 두고, 나머지를 지난 대화에서 처음부터 다시 만들어요. 대화가 많으면 시간이 걸려요."
    static let rebuildStarted = "기억 다시 만들기를 시작했어요. 정리 상태에서 진행을 볼 수 있어요."
    static let headNotAssigned = "헤드를 먼저 지정해 주세요."
    static let requestConflict = "같은 요청이 다른 내용으로 이미 있어요. 잠시 뒤 다시 눌러 주세요."
    static let hireTemplateNone = "자동 (hejo-hire)"
    static let hireTemplateNote = "새 직원을 만들 때 선택한 프로필을 복제해요. 자동으로 두면 고용 전용 프로필을 필요할 때 만들어 복제해요."
    static let hireTemplateMissing = "지정된 고용 템플릿 프로필이 Hermes에 없어요. 다른 프로필을 고르거나 자동을 선택해 주세요."
    static let profileMissing = "Hermes에 없는 프로필이에요. 목록을 다시 불러왔어요."
    static let hireTemplateLink = "고용 템플릿은 직원 탭에서 정해요"
    static func internalRoleTitle(_ role: String) -> String { "\(role)으로 정할까요?" }
    static func internalRoleMessage(_ name: String, role: String) -> String {
        "‘\(name)’을(를) \(role)으로 정하면 이 프로필은 직원 목록과 프로젝트 구성원 후보에 나오지 않아요."
    }

    /// `role_conflict`의 `details.role`을 한국어 역할 이름으로. 모르는 값은 글자 그대로.
    static func roleName(_ role: String?) -> String {
        switch role {
        case "head": "헤드"
        case "memory_profile": "기억 정리 담당"
        case "hire_template": "고용 템플릿"
        case "member": "프로젝트 구성원"
        case "finance_lead": "금융 총괄"
        case "dev_lead": "개발팀장"
        case let other?: other
        case nil: "다른 역할"
        }
    }

    /// 409 `role_conflict` 안내. `target`은 지정하려던 자리와 조사(헤드로·기억 정리 담당으로·고용 템플릿으로).
    static func roleConflict(_ role: String?, target: String) -> String {
        "이 프로필은 이미 \(roleName(role)) 역할을 맡고 있어 \(target) 정할 수 없어요. 역할이 겹치지 않는 프로필을 골라 주세요."
    }

    /// `Head.tool`. 모르는 값은 글자 그대로.
    static func tool(_ tool: String) -> String {
        switch tool {
        case "ready": "헤드 도구(hejo_head) 켜짐"
        case "unsupported": "이 Hermes에는 헤드 도구가 없어요. 지정과 기억 주입은 되지만 기억 찾기·다른 직원 연결은 할 수 없어요."
        default: "헤드 도구: \(tool)"
        }
    }

    /// `HeadMemoryStatus.pause_reason`. 모르는 코드는 글자 그대로.
    static func pauseReason(_ code: String?) -> String {
        switch code {
        case "rate_limit": "요율 제한으로 잠시 멈췄어요. 시간이 지나면 다시 이어서 정리해요."
        case "memory_profile_missing": "정리 담당 프로필이 Hermes에서 사라져 멈췄어요. 정리 담당을 다시 골라 주세요."
        case "hermes_unavailable": "Hermes에 연결되지 않아 잠시 멈췄어요. 시간이 지나면 다시 이어서 정리해요."
        case let other?: other
        case nil: "일시 정지 중이에요."
        }
    }

    // MARK: 먼저 말 걸기 (V7.8)

    static let proactiveExplain = "헤드가 다시 볼 날짜가 된 일을 관제실의 ‘챙길 일’ 주제에 먼저 알려 줘요."
    static let proactiveToggle = "먼저 말 걸기"
    static let proactiveDailyLimit = "하루 최대 횟수"
    static func proactiveDailyLimitValue(_ limit: Int) -> String { "하루 최대 \(limit)번" }
    static func proactiveSentToday(_ count: Int) -> String { "오늘 \(count)번 보냄" }
    static let proactiveRequestedOnly = "0번이면 내가 부탁한 알림만 보내요."
    static let proactiveRequestedNote = "내가 직접 부탁한 알림은 횟수에 세지 않아요."
    static let proactiveQuiet = "조용히 할 시간"
    static let proactiveQuietStart = "시작"
    static let proactiveQuietEnd = "끝"
    static let proactiveQuietNone = "시작과 끝이 같아 조용한 시간 없음이에요."
    static let proactiveQuietNote = "조용한 시간에 때가 된 알림은 조용한 시간이 끝난 뒤 알려요."
    static let proactiveTimeZone = "시간은 한국 시간 기준이에요."
    static let proactiveHeadUnassigned = "헤드를 지정해야 먼저 말을 걸어요. 설정은 미리 바꿔 둘 수 있어요."
    static let proactiveConflict = "다른 곳에서 먼저 말 걸기 설정이 바뀌어 지금 값을 다시 불러왔어요. 확인하고 다시 바꿔 주세요."

    /// `HeadProactive.hold`(깨우기 보류 까닭). 보류가 아니면 `nil`, 모르는 값은 보류 중으로만 알린다.
    static func proactiveHold(_ code: String?) -> String? {
        switch code {
        case nil: nil
        case "guard_unavailable": "이 Hermes에서는 먼저 말 걸기를 쓸 수 없어요. Hermes를 업데이트한 뒤 다시 확인해 주세요."
        case "retry_wait": "직전 알림을 보내지 못했어요. 잠시 뒤 다시 시도해요."
        default: "지금은 먼저 말 걸기가 보류 중이에요."
        }
    }

    /// 서버 시각(ts)을 이 Mac 시간대의 짧은 글로. 없으면 '아직 없어요', 읽지 못하면 글자 그대로.
    static func time(_ value: String?, timeZone: TimeZone = .current) -> String {
        guard let value, !value.isEmpty else { return "아직 없어요" }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = parser.date(from: value)
        if date == nil {
            parser.formatOptions = [.withInternetDateTime]
            date = parser.date(from: value)
        }
        guard let date else { return value }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "M월 d일 HH:mm"
        return formatter.string(from: date)
    }

    /// 정리 상태 표의 줄.
    static func statusRows(_ memory: HeadMemoryStatus) -> [ControlRoomStatusRow] {
        var rows = [
            ControlRoomStatusRow(label: "기억", value: "\(memory.items)건"),
            ControlRoomStatusRow(label: "대기", value: "\(memory.queued)건"),
            ControlRoomStatusRow(label: "실패", value: "\(memory.failed)건"),
            ControlRoomStatusRow(label: "마지막 정리", value: time(memory.lastSummaryAt)),
            ControlRoomStatusRow(label: "마지막 정리 시간", value: time(memory.lastConsolidatedAt)),
            ControlRoomStatusRow(label: "정리 방식 세대", value: "\(memory.gen)"),
        ]
        rows.append(ControlRoomStatusRow(
            label: "일시 정지", value: memory.paused ? pauseReason(memory.pauseReason) : "아니요"))
        if memory.fallbackReason == "internal_profile_unavailable" {
            rows.append(ControlRoomStatusRow(
                label: "정리 담당", value: "전용 프로필을 사용할 수 없어 헤드가 별도 세션에서 정리해요."))
        }
        return rows
    }
}

struct ControlRoomStatusRow: Equatable, Identifiable {
    var label: String
    var value: String
    var id: String { label }
}

/// 먼저 말 걸기의 조용한 시간 한 끝(`HH:MM`, 서버의 한국 시간 벽시계 값).
/// 기기 시간대·달력과 무관하게 시·분만 다룬다(`Date`로 바꾸지 않는다).
struct ProactiveClockTime: Equatable, Hashable, Sendable {
    let hour: Int
    let minute: Int

    static let hours = Array(0...23)
    static let minuteStep = 5

    /// 00~23시, 00~59분만 받는다.
    init?(hour: Int, minute: Int) {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        self.hour = hour
        self.minute = minute
    }

    /// 정확히 두 자리 `HH:MM`만 읽는다(`9:00`·`24:00`·`12:60`·`12:00:00`은 `nil`).
    init?(text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
        self.init(hour: hour, minute: minute)
    }

    /// 서버에 보내는 두 자리 `HH:MM`.
    var text: String { String(format: "%02d:%02d", hour, minute) }

    /// 분 고르기 목록: 5분 간격에, 지금 값이 간격에 없으면 그 값도 넣는다.
    static func minuteChoices(including current: Int?) -> [Int] {
        var list = Array(stride(from: 0, to: 60, by: minuteStep))
        if let current, (0...59).contains(current), !list.contains(current) {
            list.append(current)
            list.sort()
        }
        return list
    }
}

/// 고르기 목록의 한 줄. `profile`이 빈 값이면 '지정 안 함'·'자동' 같은 기본 자리다.
struct ControlRoomCandidate: Equatable, Identifiable {
    var profile: String
    var title: String
    var id: String { profile }
}

@MainActor
final class ControlRoomSettingsModel: ObservableObject {
    /// 헤드 지정 쪽 요청의 자리(안내를 어느 카드에 보일지).
    enum HeadField { case head, memoryProfile }

    private let api: any SettingsServerAPI
    private let confirmation: any ConfirmationPrompting
    /// 다시 만들기 요청 id(1~64자). 시험은 고정값을 넣는다.
    var makeRequestID: () -> String = { "settings-rebuild-" + UUID().uuidString.lowercased() }
    /// 결과를 모르는 지난 다시 만들기 요청 번호(연결이 끊긴 뒤 다시 누르면 같은 번호를 보낸다).
    private var rebuildRequests = HeadRebuildRequests()

    @Published private(set) var head: Head?
    @Published private(set) var agents: [SettingsAgentSummary] = []
    @Published private(set) var scope: [HeadScopeAgent] = []
    /// 고용 템플릿 프로필(빈 값은 미지정). 아직 못 읽었으면 `nil`.
    @Published private(set) var hireTemplate: String?
    @Published private(set) var headMessage: String?
    @Published private(set) var memoryProfileMessage: String?
    @Published private(set) var scopeMessage: String?
    @Published private(set) var memoryMessage: String?
    @Published private(set) var hireTemplateMessage: String?
    @Published private(set) var busy = false

    @Published private(set) var ratingFeedback: Bool?
    @Published private(set) var ratingFeedbackMessage: String?
    @Published private(set) var ratingFeedbackBusy = false

    @Published private(set) var macPreviewEnabled: Bool?
    @Published private(set) var macPreviewMessage: String?
    @Published private(set) var macPreviewBusy = false
    var onMacPreviewEnabled: (() -> Void)?

    @Published private(set) var claudeSettings: ClaudeMemorySettings?
    @Published private(set) var claudeMessage: String?
    @Published private(set) var claudeBusy = false
    @Published private var discovered: [ClaudeMemoryCandidate] = []
    private var claudeRequest = 0
    private var savingClaude = false

    /// 먼저 말 걸기 설정(서버가 돌려준 값 또는 다시 읽은 값). 아직 못 읽었으면 `nil`.
    @Published private(set) var proactive: HeadProactive?
    @Published private(set) var proactiveMessage: String?
    /// 읽거나 저장하는 중(카드 조작을 막는다).
    @Published private(set) var proactiveBusy = false
    /// 요청 세대 번호. 읽기·저장마다 올리고, 지난 세대의 응답은 화면에 쓰지 않는다.
    private var proactiveRequest = 0
    private var savingProactive = false
    /// 하루 최대 횟수 범위(계약 3절 `HEAD_WAKE_DAILY_LIMIT_MAX` = 20).
    static let proactiveDailyLimitRange = 0...20

    init(api: any SettingsServerAPI, confirmation: any ConfirmationPrompting) {
        self.api = api
        self.confirmation = confirmation
    }

    // MARK: 읽기

    /// 관제실 탭을 열 때: 헤드·직원 목록·관리 범위를 읽는다.
    func load() async {
        await loadHead()
        await loadAgents()
        await loadScope()
    }

    func loadHead() async {
        do {
            head = try await api.head()
            headMessage = nil
        } catch {
            headMessage = SettingsAPIError.displayText(for: error)
        }
    }

    func loadAgents() async {
        if let list = try? await api.agents() { agents = list }
    }

    func loadScope() async {
        do {
            scope = try await api.headScope()
            scopeMessage = nil
        } catch {
            scopeMessage = SettingsAPIError.displayText(for: error)
        }
    }

    func loadHireTemplate() async {
        do {
            hireTemplate = try await api.hireTemplateProfile()
            hireTemplateMessage = nil
        } catch {
            hireTemplateMessage = SettingsAPIError.displayText(for: error)
        }
    }

    // MARK: 답 평가 전달 (모든 직원 공통, 기본값은 서버에서 결정)

    /// 설정을 다시 열 때마다 서버 값을 확인한다. 채팅의 바로 끄기와 다른 기기도 같은 값을 바꾼다.
    func updateMacPreview(_ enabled: Bool? = nil) async {
        guard !macPreviewBusy else { return }
        macPreviewBusy = true
        defer { macPreviewBusy = false }
        macPreviewMessage = nil
        do {
            if let enabled {
                macPreviewEnabled = try await api.setMacPreviewEnabled(enabled)
                if enabled && macPreviewEnabled == true { onMacPreviewEnabled?() }
            } else {
                macPreviewEnabled = nil
                macPreviewEnabled = try await api.macPreviewEnabled()
            }
        } catch {
            macPreviewEnabled = nil
            macPreviewMessage = "서버의 미니 모니터 설정을 확인하지 못했어요."
        }
    }

    func loadRatingFeedback() async {
        guard !ratingFeedbackBusy else { return }
        ratingFeedbackBusy = true
        defer { ratingFeedbackBusy = false }
        ratingFeedbackMessage = nil
        do {
            ratingFeedback = try await api.ratingFeedback()
        } catch {
            ratingFeedback = nil
            ratingFeedbackMessage = SettingsAPIError.displayText(for: error)
        }
    }

    func setRatingFeedback(enabled: Bool) async {
        guard let current = ratingFeedback, current != enabled, !ratingFeedbackBusy else { return }
        ratingFeedbackBusy = true
        defer { ratingFeedbackBusy = false }
        do {
            ratingFeedback = try await api.setRatingFeedback(enabled: enabled)
            ratingFeedbackMessage = nil
        } catch {
            ratingFeedbackMessage = SettingsAPIError.displayText(for: error)
        }
    }

    // MARK: 클로드 기억 (헤드 지정과 독립)

    var claudeCandidates: [ClaudeMemoryCandidate] {
        guard let settings = claudeSettings else { return [] }
        var paths = Set(settings.folders.map(\.path))
        return (discovered + settings.candidates).filter { paths.insert($0.path).inserted }
    }

    static let claudeFolderLimit = 8

    func recall(_ request: RecallRequest) async throws -> RecallResponse {
        let response = try await api.recall(request)
        try Task.checkCancellation()
        return response
    }

    func clearClaudeMemory() {
        claudeRequest += 1
        claudeSettings = nil
        discovered = []
        claudeMessage = nil
        claudeBusy = false
    }

    func loadClaudeMemory(notice: String? = nil) async {
        clearClaudeMemory()
        let request = claudeRequest
        claudeBusy = true
        defer { if request == claudeRequest { claudeBusy = false } }
        do {
            let result = try await api.claudeMemorySettings()
            guard request == claudeRequest else { return }
            claudeSettings = result
            claudeMessage = notice
        } catch {
            guard request == claudeRequest else { return }
            claudeMessage = SettingsAPIError.displayText(for: error)
        }
    }

    func discoverClaudeMemory(root: String) async {
        guard claudeSettings != nil, !claudeBusy, !root.isEmpty else { return }
        let request = claudeRequest
        claudeBusy = true
        discovered = []
        claudeMessage = nil
        defer { if request == claudeRequest { claudeBusy = false } }
        do {
            let result = try await api.discoverClaudeMemory(root: root)
            guard request == claudeRequest else { return }
            discovered = result
            if result.isEmpty { claudeMessage = "추가할 기억 폴더를 찾지 못했어요." }
        } catch {
            guard request == claudeRequest else { return }
            claudeMessage = SettingsAPIError.displayText(for: error)
        }
    }

    enum ClaudeChange {
        case add(ClaudeMemoryCandidate)
        case toggle(ClaudeMemoryFolder, Bool)
        case remove(ClaudeMemoryFolder)
    }

    func changeClaudeMemory(_ change: ClaudeChange) async {
        guard let settings = claudeSettings, !claudeBusy, !savingClaude else { return }
        var folders = settings.folders.map { ClaudeMemorySelection(path: $0.path, enabled: $0.enabled) }
        switch change {
        case .add(let candidate):
            guard folders.count < Self.claudeFolderLimit, claudeCandidates.contains(candidate) else { return }
            folders.append(.init(path: candidate.path, enabled: true))
        case .toggle(let folder, let enabled):
            guard let index = settings.folders.firstIndex(of: folder), enabled != folder.enabled else { return }
            folders[index] = .init(path: folder.path, enabled: enabled)
        case .remove(let folder):
            guard let index = settings.folders.firstIndex(of: folder) else { return }
            folders.remove(at: index)
        }
        let request = claudeRequest
        claudeBusy = true
        savingClaude = true
        claudeMessage = nil
        defer {
            savingClaude = false
            if request == claudeRequest { claudeBusy = false }
        }
        do {
            let result = try await api.saveClaudeMemorySettings(revision: settings.revision, folders: folders)
            NotificationCenter.default.post(name: Notification.Name("hejo.claudeMemorySettingsChanged"), object: nil)
            guard request == claudeRequest else {
                // 저장 중 탭을 다시 열었다면 새 연결에서 다시 읽는다.
                if claudeSettings != nil || claudeBusy { await loadClaudeMemory() }
                return
            }
            claudeSettings = result
        } catch SettingsAPIError.conflict("revision_conflict", _, _) {
            guard request == claudeRequest else { return }
            await loadClaudeMemory(notice: "다른 곳에서 클로드 기억 설정을 바꿨어요. 새 설정을 확인하고 다시 시도해 주세요.")
        } catch {
            guard request == claudeRequest else { return }
            claudeMessage = SettingsAPIError.displayText(for: error)
        }
    }

    // MARK: 먼저 말 걸기 (헤드 지정과 독립, V7.8)

    /// `GET /head/proactive`. `notice`는 읽은 뒤 카드에 보일 안내(판 충돌 뒤 다시 읽기).
    func loadProactive(notice: String? = nil) async {
        proactiveRequest += 1
        let request = proactiveRequest
        proactiveBusy = true
        defer { if request == proactiveRequest { proactiveBusy = false } }
        do {
            let result = try await api.headProactive()
            guard request == proactiveRequest else { return }
            proactive = result
            proactiveMessage = notice
        } catch {
            guard request == proactiveRequest else { return }
            proactiveMessage = SettingsAPIError.displayText(for: error)
        }
    }

    func setProactiveEnabled(_ on: Bool) async {
        guard let current = proactive, on != current.enabled else { return }
        await putProactive(enabled: on)
    }

    func setProactiveDailyLimit(_ limit: Int) async {
        guard let current = proactive, limit != current.dailyLimit else { return }
        guard Self.proactiveDailyLimitRange.contains(limit) else { objectWillChange.send(); return }
        await putProactive(dailyLimit: limit)
    }

    func setProactiveQuietStart(_ time: ProactiveClockTime) async {
        guard let current = proactive, time.text != current.quietStart else { return }
        await putProactive(quietStart: time.text)
    }

    func setProactiveQuietEnd(_ time: ProactiveClockTime) async {
        guard let current = proactive, time.text != current.quietEnd else { return }
        await putProactive(quietEnd: time.text)
    }

    /// `PUT /head/proactive`. 바꾼 값 하나만 지금 아는 판(revision)과 함께 보낸다(낙관적 갱신 없음).
    /// 성공하면 서버가 돌려준 값, `revision_conflict`면 다시 읽은 값, 그 밖의 오류면 마지막으로 읽은 값을 보인다.
    private func putProactive(
        enabled: Bool? = nil, dailyLimit: Int? = nil, quietStart: String? = nil, quietEnd: String? = nil
    ) async {
        guard let current = proactive, !savingProactive else { objectWillChange.send(); return }
        proactiveRequest += 1
        let request = proactiveRequest
        proactiveBusy = true
        savingProactive = true
        proactiveMessage = nil
        defer {
            savingProactive = false
            if request == proactiveRequest { proactiveBusy = false }
        }
        do {
            let result = try await api.putHeadProactive(
                revision: current.revision, enabled: enabled, dailyLimit: dailyLimit,
                quietStart: quietStart, quietEnd: quietEnd)
            guard request == proactiveRequest else {
                // 저장 중에 다시 읽기가 시작됐다면 그 읽기가 저장 전 값을 볼 수 있으니 한 번 더 읽는다.
                await loadProactive()
                return
            }
            proactive = result
        } catch SettingsAPIError.conflict("revision_conflict", _, _) {
            guard request == proactiveRequest else { return }
            await loadProactive(notice: ControlRoomSettingsText.proactiveConflict)
        } catch {
            guard request == proactiveRequest else { return }
            proactiveMessage = SettingsAPIError.displayText(for: error)
            // 화면 값(토글·스테퍼·시각)은 마지막으로 읽은 서버 값으로 되돌린다.
            objectWillChange.send()
        }
    }

    // MARK: 계산된 값

    func displayName(_ profile: String) -> String {
        agents.first { $0.profile == profile }?.displayName
            ?? scope.first { $0.profile == profile }?.displayName
            ?? profile
    }

    func scopeRow(_ profile: String) -> HeadScopeAgent? { scope.first { $0.profile == profile } }

    private var headProfile: String? {
        if let head { return head.profile }
        return scope.first(where: \.head)?.profile
    }

    /// 헤드 후보: 직원 목록 + (목록에 없으면) 지금 헤드. 미지정이면 맨 앞에 '지정 안 함'(고를 수 없는 표시용).
    var headCandidates: [ControlRoomCandidate] {
        var list = agents.map { ControlRoomCandidate(profile: $0.profile, title: $0.displayName) }
        if let current = head?.profile, !current.isEmpty, !list.contains(where: { $0.profile == current }) {
            list.insert(ControlRoomCandidate(profile: current, title: displayName(current)), at: 0)
        }
        if head?.isAssigned != true { list.insert(ControlRoomCandidate(profile: "", title: ControlRoomSettingsText.unassigned), at: 0) }
        return list
    }

    /// 정리 담당 후보: 자동 + 헤드가 아닌 직원 + (목록에 없으면) 지금 정리 담당.
    var memoryProfileCandidates: [ControlRoomCandidate] {
        var list = [ControlRoomCandidate(profile: "", title: ControlRoomSettingsText.automaticMemory)]
        list += agents.filter { $0.profile != headProfile }.map { ControlRoomCandidate(profile: $0.profile, title: $0.displayName) }
        if let current = head?.memoryProfile, !current.isEmpty, !list.contains(where: { $0.profile == current }) {
            list.insert(ControlRoomCandidate(profile: current, title: current), at: 1)
        }
        return list
    }

    /// 고용 템플릿 후보: 자동 + 헤드가 아닌 직원 + (목록에 없으면) 지금 템플릿. 직원 탭은 자기 직원 목록을 넘긴다.
    func hireTemplateCandidates(agents source: [SettingsAgentSummary]) -> [ControlRoomCandidate] {
        var list = [ControlRoomCandidate(profile: "", title: ControlRoomSettingsText.hireTemplateNone)]
        list += source.filter { $0.profile != headProfile }.map { ControlRoomCandidate(profile: $0.profile, title: $0.displayName) }
        if let current = hireTemplate, !current.isEmpty, !list.contains(where: { $0.profile == current }) {
            list.insert(ControlRoomCandidate(profile: current, title: current), at: 1)
        }
        return list
    }

    // MARK: 헤드 지정·해제·정리 담당

    /// 헤드를 고른다. 빈 값은 해제이고 먼저 확인한다(기억·관제실은 남는다).
    func assignHead(_ profile: String) async {
        guard let current = head, profile != current.profile else { return }
        if profile.isEmpty {
            let ok = await confirmation.confirm(
                title: ControlRoomSettingsText.releaseTitle, message: ControlRoomSettingsText.releaseNote, confirmTitle: "해제")
            guard ok else { objectWillChange.send(); return }
        }
        await putHead(profile: profile, memoryProfile: nil, field: .head)
    }

    func releaseHead() async { await assignHead("") }

    /// 정리 담당을 고른다(빈 값은 자동). 다른 프로필은 내부 프로필이 되므로 먼저 확인한다.
    func setMemoryProfile(_ profile: String) async {
        guard let current = head, profile != current.memoryProfile else { return }
        if !profile.isEmpty {
            let ok = await confirmation.confirm(
                title: ControlRoomSettingsText.internalRoleTitle("기억 정리 담당"),
                message: ControlRoomSettingsText.internalRoleMessage(displayName(profile), role: "기억 정리 담당"),
                confirmTitle: "정하기")
            guard ok else { objectWillChange.send(); return }
        }
        await putHead(profile: current.profile, memoryProfile: profile, field: .memoryProfile)
    }

    /// `PUT /head`. 판(revision)은 지금 아는 값을 그대로 보내고, 409 `revision_conflict`면 다시 읽고 안내한다.
    private func putHead(profile: String, memoryProfile: String?, field: HeadField) async {
        guard let current = head else { return }
        busy = true
        defer { busy = false }
        do {
            head = try await api.setHead(profile: profile, revision: current.revision, memoryProfile: memoryProfile)
            set(nil, field)
            // 헤드 표시(관리 범위)와 내부 프로필(직원 목록)이 바뀐다.
            await loadAgents()
            await loadScope()
        } catch let error as SettingsAPIError {
            switch error {
            case .conflict("revision_conflict", _, _):
                await loadHead()
                set(ControlRoomSettingsText.revisionConflict, field)
            case .conflict("role_conflict", _, let role):
                set(ControlRoomSettingsText.roleConflict(
                    role, target: field == .head ? "헤드로" : "기억 정리 담당으로"), field)
            case .profileNotFound:
                await loadAgents()
                await loadHead()
                set(ControlRoomSettingsText.profileMissing, field)
            default:
                await loadHead()
                set(error.displayText, field)
            }
        } catch {
            set(SettingsAPIError.displayText(for: error), field)
        }
    }

    private func set(_ message: String?, _ field: HeadField) {
        switch field {
        case .head: headMessage = message
        case .memoryProfile: memoryProfileMessage = message
        }
    }

    // MARK: 직원별 헤드 관리

    /// 직원의 헤드 관리 켬/끔. 헤드 자신은 끌 수 없고, 끌 때는 먼저 확인한다. 성공하면 `true`.
    @discardableResult
    func setManaged(_ profile: String, managed: Bool) async -> Bool {
        guard let row = scopeRow(profile), row.managed != managed else { return false }
        if row.head && !managed {
            scopeMessage = ControlRoomSettingsText.headSelfLocked
            objectWillChange.send()
            return false
        }
        if !managed {
            let ok = await confirmation.confirm(
                title: ControlRoomSettingsText.managedOffTitle(row.displayName),
                message: ControlRoomSettingsText.managedOffMessage, confirmTitle: "끄기")
            guard ok else { objectWillChange.send(); return false }
        }
        busy = true
        defer { busy = false }
        do {
            let updated = try await api.setHeadScope(profile: profile, managed: managed)
            if let index = scope.firstIndex(where: { $0.profile == updated.profile }) { scope[index] = updated }
            scopeMessage = nil
            return updated.managed == managed
        } catch let error as SettingsAPIError {
            switch error {
            case .conflict("head_scope_conflict", _, _): scopeMessage = ControlRoomSettingsText.headSelfLocked
            case .profileNotFound: scopeMessage = ControlRoomSettingsText.profileMissing
            default: scopeMessage = error.displayText
            }
            let message = scopeMessage
            await loadScope()
            scopeMessage = message
            return false
        } catch {
            scopeMessage = SettingsAPIError.displayText(for: error)
            return false
        }
    }

    // MARK: 기억 다시 만들기

    /// 전체 다시 만들기(`scope: all`). 먼저 확인한다. 시작하면 `true`.
    @discardableResult
    func rebuildMemory() async -> Bool {
        guard head?.isAssigned == true else { memoryMessage = ControlRoomSettingsText.headNotAssigned; return false }
        let ok = await confirmation.confirm(
            title: ControlRoomSettingsText.rebuildTitle, message: ControlRoomSettingsText.rebuildMessage, confirmTitle: "다시 만들기")
        guard ok else { return false }
        busy = true
        defer { busy = false }
        let requestID = rebuildRequests.requestID(for: .all, make: makeRequestID)
        do {
            _ = try await api.rebuildHeadMemory(requestID: requestID)
            rebuildRequests.finish(.all, outcomeKnown: true)
            memoryMessage = ControlRoomSettingsText.rebuildStarted
            await loadHead()
            return true
        } catch let error as SettingsAPIError {
            rebuildRequests.finish(.all, outcomeKnown: !HeadRebuildRequests.outcomeUnknown(error))
            switch error {
            case .conflict("head_not_assigned", _, _):
                memoryMessage = ControlRoomSettingsText.headNotAssigned
                await loadHead()
            case .conflict("request_conflict", _, _): memoryMessage = ControlRoomSettingsText.requestConflict
            default: memoryMessage = error.displayText
            }
            return false
        } catch {
            memoryMessage = SettingsAPIError.displayText(for: error)
            return false
        }
    }

    // MARK: 고용 템플릿

    /// 고용 템플릿을 정하거나(빈 값은 비우기) 서버가 저장한 값으로 맞춘다. 다른 프로필은 내부 프로필이 되므로 먼저 확인한다.
    /// 성공하면 `true`(직원 목록이 바뀌므로 부르는 쪽이 다시 읽는다).
    @discardableResult
    func setHireTemplate(_ profile: String, displayName name: String? = nil) async -> Bool {
        guard profile != hireTemplate else { return false }
        if !profile.isEmpty {
            let ok = await confirmation.confirm(
                title: ControlRoomSettingsText.internalRoleTitle("고용 템플릿"),
                message: ControlRoomSettingsText.internalRoleMessage(name ?? displayName(profile), role: "고용 템플릿"),
                confirmTitle: "정하기")
            guard ok else { objectWillChange.send(); return false }
        }
        busy = true
        defer { busy = false }
        do {
            hireTemplate = try await api.setHireTemplateProfile(profile)
            hireTemplateMessage = nil
            await loadAgents()
            return true
        } catch let error as SettingsAPIError {
            let message: String
            switch error {
            case .conflict("role_conflict", _, let role):
                message = ControlRoomSettingsText.roleConflict(role, target: "고용 템플릿으로")
            case .conflict("hire_template_missing", _, _): message = ControlRoomSettingsText.hireTemplateMissing
            case .profileNotFound: message = ControlRoomSettingsText.profileMissing
            default: message = error.displayText
            }
            await loadHireTemplate()
            hireTemplateMessage = message
            return false
        } catch {
            hireTemplateMessage = SettingsAPIError.displayText(for: error)
            return false
        }
    }
}

/// 설정 > 펫의 '관제실 칸'(보이기·누르면 갈 곳). 값은 `ControlRoomPreferences`(UserDefaults, 인증 정보 없음)이고
/// 바꾸면 `hejoSettingsDidChange`로 터미널에 알린다.
@MainActor
final class ControlRoomBoxSettingsModel: ObservableObject {
    private let store: SettingsStore

    init(store: SettingsStore) { self.store = store }

    private var preferences: ControlRoomPreferences { ControlRoomPreferences(defaults: store.defaults) }

    var visible: Bool { preferences.visible }
    var clickTarget: ControlRoomClickTarget { preferences.clickTarget }

    func setVisible(_ on: Bool) {
        objectWillChange.send()
        preferences.visible = on
        store.announceChange(ControlRoomPreferences.visibleKey)
    }

    func setClickTarget(_ target: ControlRoomClickTarget) {
        objectWillChange.send()
        preferences.clickTarget = target
        store.announceChange(ControlRoomPreferences.clickTargetKey)
    }
}
