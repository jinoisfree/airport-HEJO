// HEJO v1 7단계(갈래 D). 설정 창 채팅 값(S13 보내기 키·S14 기본 mode)이 보내기 버튼에 미치는 영향. 순수 함수라 시험한다.
import Foundation
import HejoCore

enum ComposerSendHints {
    /// 보내기 버튼을 눌렀을 때 쓸 mode. 분할 지원 서버에서는 첫 목록 전에도 설정의 기본(대기·끼워 넣기)을 따른다.
    static func buttonMode(_ preferences: ChatPreferences, running: Bool) -> SendMode {
        running || preferences.supportsSplitReplies ? preferences.defaultSendMode : .queue
    }

    /// 보내기 키를 글로 쓴 것(`↩` 또는 `⌘↩`).
    static func keyLabel(_ preferences: ChatPreferences) -> String {
        preferences.sendKey == .commandEnter ? "⌘↩" : "↩"
    }

    /// 보내기 버튼 도움말. 진행 중이면 기본 mode와 ⌥↩(반대 mode)를 알린다.
    /// 끼워 넣기(steer)의 문구는 `SteerBehavior` 하나로 정한다.
    static func help(_ preferences: ChatPreferences, running: Bool, steer: SteerBehavior = .current) -> String {
        guard running else { return "보내기 (\(keyLabel(preferences)))" }
        let key = preferences.sendKey == .commandEnter ? "⌘↩, " : ""
        switch preferences.defaultSendMode {
        case .queue:
            guard steer.showsShortcutHint else { return "대기열에 보내기" }
            return "대기열에 보내기 (\(key)⌥↩ \(steer.helpText))"
        case .steer:
            return "\(steer.helpText) (\(key)⌥↩ 대기열)"
        }
    }
}
