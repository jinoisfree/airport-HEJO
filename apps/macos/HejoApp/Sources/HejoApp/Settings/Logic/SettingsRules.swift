// HEJO v1 7단계 신규(갈래 S). 설정 값 검사 규칙(순수 함수).
import Foundation
import HejoCore

/// S5 동작 줄이기. 활주로·비행기·펫 움직임을 멈출지.
enum MotionPolicy {
    /// 시스템 따름이면 시스템의 '동작 줄이기' 값, 항상 켬이면 언제나 줄인다.
    static func isReduced(setting: ReduceMotionSetting, systemReduceMotion: Bool) -> Bool {
        switch setting {
        case .followSystem: return systemReduceMotion
        case .alwaysOn: return true
        }
    }

    /// 터미널·펫이 읽는 창구. 시스템 값은 호출자가 넘긴다(`NSWorkspace.accessibilityDisplayShouldReduceMotion`).
    static func isReduced(defaults: UserDefaults, systemReduceMotion: Bool) -> Bool {
        let setting = defaults.string(forKey: SettingsKeys.reduceMotion).flatMap(ReduceMotionSetting.init(rawValue:)) ?? .followSystem
        return isReduced(setting: setting, systemReduceMotion: systemReduceMotion)
    }
}

/// S2: 메뉴 막대 아이콘을 숨기면 펫 우클릭 메뉴에 '설정 열기'를 둔다.
enum PetMenuPolicy {
    static func showsOpenSettings(menuBarIconVisible: Bool) -> Bool { !menuBarIconVisible }
}

/// S22 승인 시간 제한(초).
enum ApprovalTimeoutRule {
    static let range = ContractConstants.approvalTimeoutMin...ContractConstants.approvalTimeoutMax
    static let defaultSeconds = 300

    /// 입력 글을 정수로 읽고 범위를 검사한다. 맞지 않으면 `nil`.
    static func parse(_ text: String) -> Int? {
        guard let value = Int(text.trimmingCharacters(in: .whitespaces)), range.contains(value) else { return nil }
        return value
    }

    static var hint: String { "\(range.lowerBound)–\(range.upperBound)초 사이의 정수" }
}

/// S19 기본 추론 단계(Hermes 프로필 `agent.reasoning_effort`). `none`은 추론 끔이다.
/// 빈 문자열 `""`은 서버가 400으로 거절하므로 선택지에도, 보내는 값에도 없다(기본으로 되돌리기는 `null`).
enum ReasoningChoices {
    static let all = ["none", "minimal", "low", "medium", "high", "xhigh"]
}

/// S23 새 프로젝트 기본 폴더. 홈 아래만 쓴다.
enum WorkspaceRootRule {
    enum Failure: Error, Equatable {
        case empty
        case notUnderHome
        case parentReference
        case notAbsolute
    }

    static let fallback = "~/HEJO"


    /// 입력을 검사해 서버에 보낼 값을 돌려준다.
    /// - `~/…`는 서버가 자기 홈으로 풀므로 그대로 보낸다(`~` 단독은 홈 자체라 거절).
    /// - 절대 경로는 `home`(이 Mac의 홈) 아래일 때만 받는다. `home`을 모르면(원격 서버) 절대 경로는 받지 않는다.
    /// - `..` 구성 요소는 거절한다.
    static func validate(_ input: String, home: String?) -> Result<String, Failure> {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.contains("..") { return .failure(.parentReference) }
        let clean = parts.filter { $0 != "." }
        if trimmed == "~" || trimmed == "~/" || (trimmed.hasPrefix("~/") && clean.dropFirst().isEmpty) {
            return .failure(.notUnderHome)
        }
        if trimmed.hasPrefix("~/") { return .success("~/" + clean.dropFirst().joined(separator: "/")) }
        guard trimmed.hasPrefix("/") else { return .failure(.notAbsolute) }
        guard let home else { return .failure(.notUnderHome) }
        let homeParts = home.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard clean.count > homeParts.count, Array(clean.prefix(homeParts.count)) == homeParts else {
            return .failure(.notUnderHome)
        }
        return .success("/" + clean.joined(separator: "/"))
    }

    static func text(for failure: Failure) -> String {
        switch failure {
        case .empty: return "폴더 위치를 입력해 주세요."
        case .notUnderHome: return "홈 폴더 아래의 폴더만 쓸 수 있어요. 예: ~/HEJO"
        case .parentReference: return "'..'는 쓸 수 없어요."
        case .notAbsolute: return "~/ 또는 /로 시작하는 경로를 입력해 주세요."
        }
    }
}
