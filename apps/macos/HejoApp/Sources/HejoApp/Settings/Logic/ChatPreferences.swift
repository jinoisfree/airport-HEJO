// HEJO v1 7단계 신규(갈래 S). 채팅 탭 값(S13–S16)을 읽는 공개 창구.
// 터미널 갈래(D)는 이 값을 읽어 입력창 키 처리·전송 mode 기본값·작업 줄·메시지 버튼을 바꾼다.
// 값은 UserDefaults 키 `ChatPreferences.Keys.*`에 문자열로 저장된다(코드 상수가 원본, 문서 아님).
import Foundation
import HejoCore

/// 전송 mode(HejoCore `SendMode`와 같은 두 값: queue 대기, steer 끼워 넣기).
typealias ChatSendMode = SendMode

extension SendMode {
    var settingsTitle: String { self == .queue ? "대기" : "끼워 넣기 시도" }
}

/// 메시지 아래 버튼 종류(S16).
enum ChatMessageButton: String, CaseIterable, Sendable { case copy, retry }

struct ChatPreferences: @unchecked Sendable {
    /// UserDefaults 키(저장 값은 각 enum의 `rawValue`).
    enum Keys {
        /// `SendKeyChoice.rawValue`: `enter`(기본) · `commandEnter`
        static let sendKey = SettingsKeys.chatSendKey
        /// `SendMode.rawValue`: `queue` · `steer`(분할 지원이 확인된 일반 대화 기본)
        static let defaultSendMode = SettingsKeys.chatDefaultSendMode
        /// `ToolDisplayMode.rawValue`: `detailed`(기본) · `summary` · `off`
        static let toolDisplay = SettingsKeys.chatToolDisplay
        /// Bool, 기본 true
        static let messageButtons = SettingsKeys.chatMessageButtons
    }

    private let defaults: UserDefaults
    let supportsSplitReplies: Bool
    init(defaults: UserDefaults = .standard, supportsSplitReplies: Bool = false) {
        self.defaults = defaults
        self.supportsSplitReplies = supportsSplitReplies
    }

    var sendKey: SendKeyChoice { defaults.string(forKey: Keys.sendKey).flatMap(SendKeyChoice.init(rawValue:)) ?? .enter }
    var defaultSendMode: ChatSendMode { defaults.string(forKey: Keys.defaultSendMode).flatMap(SendMode.init(rawValue:)) ?? (supportsSplitReplies ? .steer : .queue) }
    var toolDisplay: ToolDisplayMode { defaults.string(forKey: Keys.toolDisplay).flatMap(ToolDisplayMode.init(rawValue:)) ?? .detailed }
    var showsMessageButtons: Bool { defaults.object(forKey: Keys.messageButtons) as? Bool ?? true }

    // MARK: S13·S14 입력창 키 처리

    /// 기존 `ComposerKeyPolicy`의 결정에 설정을 입힌다.
    /// - ⌘↩ 보내기 설정이면 수식키 없는 Enter는 줄바꿈이다(@ 목록이 열려 있거나 입력기 조합 중이면 그대로 둔다).
    /// - 답하는 중이거나 분할을 지원하면 기본 mode(대기·끼워 넣기)로 보낸다. ⌥↩는 기본의 반대 mode다.
    func resolve(_ event: ComposerKeyEvent, context: ComposerKeyContext) -> ComposerKeyAction {
        var adjusted = event
        let plainReturn = event.key == .returnKey && !event.shift && !event.option && !event.command && !event.control
        if sendKey == .commandEnter, plainReturn, !event.hasMarkedText, !context.mentionOpen {
            adjusted.shift = true // 수식키 없는 Enter를 Shift+Enter(줄바꿈)로 본다
        }
        let action = ComposerKeyPolicy.decide(adjusted, context: context)
        guard case .send = action, context.running || supportsSplitReplies, !event.hasMarkedText else { return action }
        if event.key == .returnKey, event.option, !event.command {
            return .send(defaultSendMode == .queue ? .steer : .queue)
        }
        return .send(defaultSendMode)
    }

    // MARK: S15 도구·스킬 표시

    /// 작업 줄에 쓸 활동 한 줄. 끔이면 `nil`, 요약이면 요약 글·파일 경로 없이 이름까지, 자세히면 전부.
    func activityLine(for activity: Activity) -> String? {
        switch toolDisplay {
        case .off: return nil
        case .detailed: return ActivityText.line(for: activity, detail: true)
        case .summary: return ActivityText.line(for: activity, detail: false)
        }
    }

    /// 작업 줄 현재 글. 끔이면 도구 이름을 드러내지 않고 진행 안내만 한다.
    func workLine(activities: [Activity], hasText: Bool) -> String {
        switch toolDisplay {
        case .off: return ActivityText.idleText(hasText: hasText)
        case .detailed: return ActivityText.workLine(activities: activities, hasText: hasText, detail: true)
        case .summary: return ActivityText.workLine(activities: activities, hasText: hasText, detail: false)
        }
    }

    /// 작업 줄 위의 지나간 단계. 끔이면 비고, 요약·자세히는 같은 규칙으로 글만 다르다.
    func workSteps(activities: [Activity]) -> WorkSteps {
        switch toolDisplay {
        case .off: return .empty
        case .detailed: return ActivityText.pastSteps(activities: activities, detail: true)
        case .summary: return ActivityText.pastSteps(activities: activities, detail: false)
        }
    }

    /// 끝난 답 아래 접힌 줄(`도구 2개 · 스킬 1개 사용`). 끔이면 `nil`.
    func usageLine(_ activities: [Activity]) -> String? {
        toolDisplay == .off ? nil : ActivityText.usageSummary(activities)
    }

    /// 사용 목록을 펼쳤을 때 보여 줄 활동. 끔이면 비고, 요약이면 도구·스킬 이름만(생각 제외), 자세히면 전부.
    func listedActivities(_ activities: [Activity]) -> [Activity] {
        switch toolDisplay {
        case .off: return []
        case .detailed: return activities
        case .summary: return activities.filter { $0.kind != .thinking }
        }
    }

    // MARK: S16 메시지 버튼

    func visibleButtons(_ available: [ChatMessageButton]) -> [ChatMessageButton] {
        showsMessageButtons ? available : []
    }
}
