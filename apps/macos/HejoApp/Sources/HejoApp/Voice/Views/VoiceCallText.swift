// 음성 통화 화면의 문구와 버튼을 정하는 순수 함수(확정 시안 docs/changes/e6630f25…/design.html).
// 그리지 않고 시험할 수 있게 화면과 분리한다. Hermes 원문 오류와 모르는 설정값은 문구에 싣지 않는다.
import Foundation
import HejoCore

/// 물결 표시와 테두리의 색 뜻.
enum VoiceTone: Equatable {
    case ok, quiet, accent, speaking, error
}

/// 통화 줄의 버튼.
enum VoiceBarAction: Hashable {
    case deep, cancelTurn, stopSpeaking, mute, hangUp
    /// 통화 시작을 다시 부른다. 글자는 `VoiceBarContent.retryTitle`.
    case retry
    case enable, openMicrophoneSettings, openHeadSettings, dismiss
}

/// 통화 줄 하나에 보일 내용.
struct VoiceBarContent: Equatable {
    /// 켜기 안내의 한 줄.
    struct Point: Equatable {
        var text: String
        /// 지금 쓰는 방식이 바뀌는 것처럼 꼭 봐야 하는 줄.
        var important = false
    }

    enum Wave: Equatable {
        /// 소리가 오간다.
        case moving
        /// 기다린다.
        case pulsing
        case still
    }

    var title: String
    var detail: String
    /// `detail`이 통화 중 실제로 한 말(자막)인가.
    var isCaption = false
    var tone: VoiceTone
    var wave: Wave = .still
    /// 제목 옆에 '고급'을 붙인다(제목에 이미 적힌 상태는 제외).
    var showsDeepBadge = false
    var points: [Point] = []
    var actions: [VoiceBarAction]
    var retryTitle = "다시 시도"
}

enum VoiceCallText {
    static let start = "헤드 통화"
    static let deep = "고급"
    static let enable = "음성대화 켜기"
    static let enabling = "켜는 중…"
    static let callAgain = "다시 통화"

    // MARK: 통화 줄

    /// `idle`이면 `nil`(아무것도 보이지 않는다).
    static func bar(
        phase: VoicePhase, muted: Bool = false, deepNext: Bool = false, caption: VoiceCaption? = nil,
        settings: HeadVoice? = nil, canOpenHeadSettings: Bool = false
    ) -> VoiceBarContent? {
        let spoken = caption.flatMap { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        switch phase {
        case .idle:
            return nil
        case .connecting:
            return VoiceBarContent(
                title: "연결하는 중", detail: "마이크와 음성 엔진을 준비하고 있어요",
                tone: .quiet, wave: .pulsing, actions: [.mute, .hangUp])
        case .listening:
            return listening(muted: muted, deepNext: deepNext, caption: spoken)
        case .thinking(let deep):
            return captioned(VoiceBarContent(
                title: deep ? "고급 모델로 생각하는 중" : "답을 준비하는 중",
                detail: deep ? "더 말하면 이 답 다음에 이어서 답해요" : "잠시만 기다려 주세요",
                tone: deep ? .accent : .quiet, wave: .pulsing,
                actions: [deep ? .cancelTurn : .deep, .mute, .hangUp]), spoken)
        case .speaking(let deep):
            // 직전에 내가 한 말이 헤드의 말처럼 보이지 않게 헤드 자막만 쓴다.
            return captioned(VoiceBarContent(
                title: "말하는 중", detail: "헤드가 답을 읽고 있어요", tone: .speaking, wave: .moving,
                showsDeepBadge: deep, actions: [.stopSpeaking, .mute, .hangUp]),
                spoken?.role == .assistant ? spoken : nil)
        case .asking:
            return VoiceBarContent(
                title: "화면에서 확인해 주세요", detail: "말로는 답할 수 없어요. 채팅의 카드에서 골라 주세요",
                tone: .accent, actions: [.mute, .hangUp])
        case .needsSetup(let need):
            return setup(need, settings: settings, canOpenHeadSettings: canOpenHeadSettings)
        case .failed(let failure):
            return failed(failure)
        }
    }

    private static func listening(muted: Bool, deepNext: Bool, caption: VoiceCaption?) -> VoiceBarContent {
        let actions: [VoiceBarAction] = [.deep, .mute, .hangUp]
        if muted {
            return VoiceBarContent(
                title: "음소거됨", detail: "마이크가 꺼져 있어요. 헤드는 내 말을 듣지 못해요", tone: .quiet, actions: actions)
        }
        let content = VoiceBarContent(
            title: "듣는 중", detail: deepNext ? "다음 요청은 고급 모델로 답해요. 말씀하세요" : "말씀하세요",
            tone: .ok, wave: .moving, actions: actions)
        // 헤드가 마지막으로 한 말은 채팅에 남아 있다. 고급을 고른 뒤에는 새로 말하기 전까지 안내를 보인다.
        guard let caption, caption.role == .user, !(deepNext && caption.final) else { return content }
        return captioned(content, caption)
    }

    private static func captioned(_ content: VoiceBarContent, _ caption: VoiceCaption?) -> VoiceBarContent {
        guard let caption else { return content }
        var content = content
        // 자막은 한 줄이라 줄바꿈을 빈칸으로 바꾼다.
        content.detail = caption.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        content.isCaption = true
        return content
    }

    private static func setup(_ need: VoiceSetupNeed, settings: HeadVoice?, canOpenHeadSettings: Bool) -> VoiceBarContent {
        switch need {
        case .headMissing:
            return VoiceBarContent(
                title: "헤드를 먼저 정해 주세요", detail: "설정 › 관제실에서 헤드를 정하면 통화할 수 있어요.",
                tone: .quiet, actions: [canOpenHeadSettings ? .openHeadSettings : .retry, .dismiss], retryTitle: "다시 확인")
        case .unsupported:
            return VoiceBarContent(
                title: "Hermes 업데이트가 필요해요", detail: "음성대화는 Hermes 1.0.4 이상과 최신 HEJO 플러그인에서 쓸 수 있어요.",
                tone: .quiet, actions: [.retry, .dismiss], retryTitle: "다시 확인")
        case .signIn:
            return VoiceBarContent(
                title: "ChatGPT 로그인이 필요해요", detail: "헤드가 쓰는 Hermes에서 ChatGPT 계정으로 로그인한 뒤 다시 확인해 주세요.",
                tone: .quiet, actions: [.retry, .dismiss], retryTitle: "다시 확인")
        case .enable:
            return VoiceBarContent(
                title: "음성대화를 켤까요?", detail: "", tone: .quiet,
                points: enablePoints(settings), actions: [.enable, .dismiss])
        case .microphoneDenied:
            return VoiceBarContent(
                title: "마이크를 쓸 수 없어요", detail: "시스템 설정에서 HEJO의 마이크 사용을 허용해 주세요. 마이크는 통화할 때만 켜져요.",
                tone: .quiet, actions: [.openMicrophoneSettings, .retry, .dismiss])
        }
    }

    /// 켜기를 누르기 전에 보이는 영향 안내(handoff 4.3절).
    static func enablePoints(_ settings: HeadVoice?) -> [VoiceBarContent.Point] {
        [
            .init(text: "헤드 프로필의 다른 Hermes 음성 기능에도 적용돼요."),
            .init(text: "통화 중 말소리는 OpenAI로 전송돼요."),
            .init(text: "ChatGPT 계정으로만 통화해요."),
            accountPoint(settings?.auth),
            .init(text: "설정에서 끄면 켜기 전으로 되돌릴 수 있어요."),
        ].compactMap { $0 }
    }

    /// 지금 계정 방식과 켠 뒤의 방식. 읽지 못했거나 모르는 값이면 그렇다고 밝히고 추측하지 않는다.
    private static func accountPoint(_ auth: String?) -> VoiceBarContent.Point? {
        switch auth {
        case "subscription": nil
        case "api_key": .init(text: "지금은 OpenAI API 키 방식이에요. 켜면 ChatGPT 계정으로 바뀌어요.", important: true)
        case "nous": .init(text: "지금은 Nous 크레딧 방식이에요. 켜면 ChatGPT 계정으로 바뀌어요.", important: true)
        case "auto": .init(text: "지금은 자동 선택이에요. 켜면 ChatGPT 계정만 쓰도록 바뀌어요.")
        default: .init(text: "지금 계정 방식은 확인하지 못했어요. 켜면 ChatGPT 계정 방식이 돼요.", important: true)
        }
    }

    private static func failed(_ failure: VoiceFailure) -> VoiceBarContent {
        switch failure {
        case .costProtection:
            return VoiceBarContent(
                title: "요금 보호로 통화를 막았어요", detail: "ChatGPT 계정으로 연결되는지 확인하지 못해 통화를 열지 않았어요.",
                tone: .error, actions: [.retry, .dismiss])
        case .quota:
            // 다시 걸어도 같은 이유로 막히므로 다시 시도를 권하지 않는다.
            return VoiceBarContent(
                title: "ChatGPT 음성 한도를 다 썼어요", detail: "한도가 다시 차면 통화할 수 있어요. 글로는 계속 대화할 수 있어요.",
                tone: .error, actions: [.dismiss])
        case .microphoneTimeout:
            return VoiceBarContent(
                title: "마이크가 열리지 않았어요", detail: "마이크 연결을 확인하고 다시 시도해 주세요.",
                tone: .error, actions: [.retry, .dismiss])
        case .connectionLost:
            return VoiceBarContent(
                title: "통화가 끊겼어요", detail: "인터넷 연결을 확인해 주세요. 헤드가 하던 일은 계속돼요.",
                tone: .error, actions: [.retry, .dismiss], retryTitle: "다시 연결")
        case .startFailed:
            return VoiceBarContent(
                title: "통화를 시작하지 못했어요", detail: "잠시 뒤 다시 시도해 주세요.",
                tone: .error, actions: [.retry, .dismiss])
        }
    }

    // MARK: 위쪽 버튼

    struct Pill: Equatable {
        var title: String
        var tone: VoiceTone
        var wave: VoiceBarContent.Wave
    }

    /// 통화 표시로 바뀔 때의 모습. `nil`이면 '헤드 통화' 버튼이다.
    /// 음성 주제가 없는 실패는 돌아갈 곳이 없으므로 시작 버튼을 그대로 둔다(이유는 통화 줄이 보인다).
    static func pill(phase: VoicePhase, muted: Bool, hasTopic: Bool) -> Pill? {
        switch phase {
        case .idle, .needsSetup: return nil
        case .failed(let failure):
            guard hasTopic else { return nil }
            return Pill(title: failure == .connectionLost ? "통화 끊김" : "통화 안 됨", tone: .error, wave: .still)
        case .connecting: return Pill(title: "연결 중", tone: .quiet, wave: .pulsing)
        case .listening, .thinking, .speaking, .asking:
            guard let bar = bar(phase: phase, muted: muted) else { return nil }
            if muted { return Pill(title: "음소거됨", tone: phase == .asking ? .accent : .quiet, wave: .still) }
            return Pill(title: "통화 중", tone: bar.tone, wave: bar.wave)
        }
    }

    // MARK: 통화 종료 기록

    static func ended(_ record: VoiceEndedRecord) -> String {
        let seconds = Int(record.duration.rounded(.down))
        return seconds > 0 ? "통화 종료 · \(duration(seconds))" : "통화 종료"
    }

    /// 저절로 끊긴 이유. 사용자가 끊었으면 `nil`.
    static func endReason(_ reason: VoiceEndReason) -> String? {
        switch reason {
        case .user, .spoken: nil
        case .idle: "한동안 조용해서 끊었어요"
        case .screenLocked: "화면이 잠겨서 끊었어요"
        case .sleep: "Mac이 잠자기에 들어가 끊었어요"
        case .appQuit: "앱을 종료해서 끊었어요"
        case .serverChanged: "서버가 바뀌어 끊었어요"
        case .headChanged: "헤드가 바뀌어 끊었어요"
        case .terminalClosed: "터미널을 닫아서 끊었어요"
        case .turnedOff: "음성대화를 꺼서 끊었어요"
        case .connectionLost: "연결이 끊겼어요"
        }
    }

    // MARK: 시간

    /// 통화 중 시간 `00:31`, 한 시간부터 `1:02:03`.
    static func clock(from start: Date, to now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(start)))
        let rest = String(format: "%02d:%02d", total / 60 % 60, total % 60)
        return total >= 3600 ? "\(total / 3600):\(rest)" : rest
    }

    /// `3분 12초`, `1시간 5분`.
    static func duration(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = seconds / 60 % 60, rest = seconds % 60
        let parts = hours > 0 ? [(hours, "시간"), (minutes, "분")] : [(minutes, "분"), (rest, "초")]
        return parts.filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined(separator: " ")
    }
}
