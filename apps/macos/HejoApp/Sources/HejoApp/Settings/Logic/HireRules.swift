// HEJO v1 10단계 추가 4(갈래 S). S26 새 직원 고용의 입력 규칙과 문구(순수 함수·상수).
// 터미널에 있던 고용 화면의 규칙을 그대로 옮겼다: 템플릿을 골라야 하고, 이름은 앞뒤 공백을 뗀 뒤 비면 안 되며, 표시 이름은 선택이다(비면 보내지 않는다).
// 프로필 이름 규칙(영문 등)은 서버가 검사하고(400 `invalid_value`) 화면은 그 문구를 그대로 보여 준다.
import Foundation

enum HireRules {
    /// 이 창의 고용 시트에서 받은 프로필과 실제 선택이 일치해야 기본 설정으로 이동한다.
    static func shouldShowModel(hired: String?, selected: String?) -> Bool {
        guard let hired, !hired.isEmpty else { return false }
        return hired == selected
    }

    static func normalizedName(_ text: String) -> String { text.trimmingCharacters(in: .whitespaces) }

    /// 표시 이름은 선택 입력. 앞뒤 공백을 떼고 비면 `nil`(본문에서 뺀다).
    static func normalizedDisplayName(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func canSubmit(template: String?, name: String, busy: Bool) -> Bool {
        !busy && template != nil && !normalizedName(name).isEmpty
    }

    /// 선택한 템플릿의 '기본 도구' 안내. 도구가 없으면 `nil`. 연결이 필요한 도구는 `(연결 필요)`를 붙인다.
    static func toolsetsLine(for template: SettingsHireTemplate?) -> String? {
        guard let template, !template.toolsets.isEmpty else { return nil }
        return "기본 도구: " + template.toolsets.map { $0.name + ($0.configured ? "" : " (연결 필요)") }.joined(separator: ", ")
    }
}

enum HireText {
    static let button = "＋ 새 직원 고용"
    static let title = "직원 고용"
    static let nameField = "이름 (영문 프로필 이름)"
    static let displayNameField = "표시 이름 (선택)"
    /// 고용만 하고 어느 프로젝트에도 넣지 않으므로 입장 방법을 알린다.
    static let enterProjectNotice = "프로젝트에 넣으려면 프로젝트의 ＋에서 입장시켜 주세요."
    static func hired(_ displayName: String) -> String { "\(displayName) 님을 고용했어요" }
    static func needsConnection(_ tools: [String]) -> String { "연결이 필요한 도구: " + tools.joined(separator: ", ") }
}
