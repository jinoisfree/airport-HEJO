// HEJO v1 7단계 신규(갈래 S). 설정 창이 다루는 값 종류. 모두 UserDefaults에 문자열·불리언·정수로만 저장한다(비밀값 없음).
import Foundation
import HejoCore

/// 설정 창의 탭(controls.md '설정 창' 표의 탭 열).
enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general, connection, notifications, chat, pet, agents, controlRoom, safety, vault, projects, about
    /// 관제 기록부(헤드 기억 화면). 새 탭은 끝에 둔다(기존 순서 보존).
    case headMemory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "일반"
        case .connection: return "연결"
        case .notifications: return "알림"
        case .chat: return "채팅"
        case .pet: return "펫"
        case .agents: return "직원"
        case .controlRoom: return "관제실"
        case .safety: return "안전"
        case .vault: return "금고"
        case .projects: return "프로젝트"
        case .about: return "정보"
        case .headMemory: return "관제 기록부"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .connection: return "network"
        case .notifications: return "bell"
        case .chat: return "bubble.left.and.bubble.right"
        case .pet: return "pawprint"
        case .agents: return "person.2"
        case .controlRoom: return "antenna.radiowaves.left.and.right"
        case .safety: return "lock.shield"
        case .vault: return "lock.shield"
        case .projects: return "folder"
        case .about: return "info.circle"
        case .headMemory: return "books.vertical"
        }
    }
}

/// S4 테마.
enum ThemeChoice: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "시스템 따름"
        case .light: return "라이트"
        case .dark: return "다크"
        }
    }
}

/// S5 동작 줄이기.
enum ReduceMotionSetting: String, CaseIterable, Identifiable, Sendable {
    case followSystem, alwaysOn
    var id: String { rawValue }
    var title: String { self == .followSystem ? "시스템 따름" : "항상 켬" }
}

/// S13 보내기 키.
enum SendKeyChoice: String, CaseIterable, Identifiable, Sendable {
    case enter, commandEnter
    var id: String { rawValue }
    var title: String { self == .enter ? "Enter로 보내기 (Shift+Enter 줄바꿈)" : "⌘↩로 보내기 (Enter 줄바꿈)" }
}

/// S15 도구·스킬 표시.
enum ToolDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case detailed, summary, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .detailed: return "자세히"
        case .summary: return "요약"
        case .off: return "끔"
        }
    }
}

/// S11 알림 종류.
enum NotificationKind: String, CaseIterable, Identifiable, Sendable {
    case approval, question, completed, failed
    var id: String { rawValue }
    var title: String {
        switch self {
        case .approval: return "허락 대기"
        case .question: return "질문"
        case .completed: return "답 완료"
        case .failed: return "실패"
        }
    }
}

/// S12 알림 표시 방식.
enum NotificationDisplay: String, CaseIterable, Identifiable, Sendable {
    case system, petBubble
    var id: String { rawValue }
    var title: String { self == .system ? "시스템 알림" : "펫 말풍선" }
}

/// S21 승인 모드(Hermes `approvals.mode`).
enum SettingsApprovalMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case manual, smart, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .manual: return "항상 묻기(manual)"
        case .smart: return "스마트(smart)"
        case .off: return "묻지 않기(off)"
        }
    }
}

/// 질문 대기 시간(초, 계약 6절 `approvals.question_timeout`). `0`은 제한 없음이고 읽기만 된다.
enum QuestionTimeoutRule {
    static let range = ContractConstants.approvalTimeoutMin...ContractConstants.approvalTimeoutMax
    static let unlimited = "제한 없음"

    /// 입력 글을 정수로 읽고 범위를 검사한다. 맞지 않으면 `nil`.
    static func parse(_ text: String) -> Int? {
        guard let value = Int(text.trimmingCharacters(in: .whitespaces)), range.contains(value) else { return nil }
        return value
    }

    /// 입력칸에 넣을 글. 제한 없음은 보낼 수 없는 값이라 비워 둔다.
    static func fieldText(_ seconds: Int?) -> String {
        guard let seconds, seconds > 0 else { return "" }
        return String(seconds)
    }

    static func display(_ seconds: Int) -> String { seconds > 0 ? "\(seconds)초" : unlimited }

    static var hint: String { "\(range.lowerBound)–\(range.upperBound)초 사이의 정수" }
}

/// 전역 단축키 조합. 수식키 값은 Carbon 값(`cmdKey` 256, `shiftKey` 512, `optionKey` 2048, `controlKey` 4096)과 같다.
struct HotKeyModifiers: OptionSet, Equatable, Sendable {
    let rawValue: UInt32
    static let command = HotKeyModifiers(rawValue: 256)
    static let shift = HotKeyModifiers(rawValue: 512)
    static let option = HotKeyModifiers(rawValue: 2048)
    static let control = HotKeyModifiers(rawValue: 4096)
}

struct HotKeyCombo: Equatable, Sendable {
    /// 자판 배치와 무관한 가상 키 코드(`kVK_*`).
    var keyCode: UInt32
    var modifiers: HotKeyModifiers

    /// 기본 조합 ⌃⌥H.
    static let `default` = HotKeyCombo(keyCode: 4, modifiers: [.control, .option])

    /// 전역 단축키는 수식키(⌘·⌥·⌃) 하나 이상이 있어야 한다(글자만으로는 모든 입력을 가로챈다).
    var isValid: Bool {
        HotKeyCatalog.label(forKeyCode: keyCode) != nil
            && !modifiers.intersection([.command, .option, .control]).isEmpty
    }

    var displayString: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + (HotKeyCatalog.label(forKeyCode: keyCode) ?? "?")
    }
}

/// 고를 수 있는 키(영문 A–Z, 숫자, 스페이스).
enum HotKeyCatalog {
    static let keys: [(code: UInt32, label: String)] = [
        (0, "A"), (11, "B"), (8, "C"), (2, "D"), (14, "E"), (3, "F"), (5, "G"), (4, "H"), (34, "I"), (38, "J"),
        (40, "K"), (37, "L"), (46, "M"), (45, "N"), (31, "O"), (35, "P"), (12, "Q"), (15, "R"), (1, "S"), (17, "T"),
        (32, "U"), (9, "V"), (13, "W"), (7, "X"), (16, "Y"), (6, "Z"),
        (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6"), (26, "7"), (28, "8"), (25, "9"), (29, "0"),
        (49, "Space"),
    ]

    static func label(forKeyCode code: UInt32) -> String? {
        keys.first { $0.code == code }?.label
    }
}
