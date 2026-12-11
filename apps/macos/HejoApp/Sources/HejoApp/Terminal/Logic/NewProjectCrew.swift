// HEJO v1 10단계 추가 6(갈래 D, G3m). 새 프로젝트 창의 '참여 직원' 고르기 규칙(순수 로직).
import CoreGraphics
import HejoCore

/// 새 프로젝트 창이 만드는 요청의 직원 부분: 고른 직원(고른 순서)과 담당 하나.
/// 담당은 고른 직원 중에서만 정할 수 있다. 처음 고른 직원이 기본 담당이고, 담당을 체크 해제하면 남은 첫 직원으로 옮긴다.
struct NewProjectCrewDraft: Equatable {
    private(set) var selected: [String] = []
    private(set) var lead: String?

    init() {}

    func isSelected(_ profile: String) -> Bool { selected.contains(profile) }
    func isLead(_ profile: String) -> Bool { lead == profile }

    /// 1명 이상 골라야 만들 수 있다.
    var canCreate: Bool { !selected.isEmpty }

    /// 안내 문구: 아무도 안 골랐을 때만 보인다.
    var hint: String? { canCreate ? nil : NewProjectText.noMemberHint }

    /// 체크를 눌렀다. 켜면 고른 순서 끝에 붙고(처음이면 담당), 끄면 빠진다(담당이었다면 남은 첫 직원이 담당).
    mutating func toggle(_ profile: String) {
        if let index = selected.firstIndex(of: profile) {
            selected.remove(at: index)
            if lead == profile { lead = selected.first }
        } else {
            selected.append(profile)
            if lead == nil { lead = profile }
        }
    }

    /// 담당 선택. 고르지 않은 직원은 담당이 될 수 없다(무시).
    mutating func setLead(_ profile: String) {
        guard selected.contains(profile) else { return }
        lead = profile
    }

    /// 직원 목록이 바뀌었을 때(다시 불러오기) 목록에 없는 직원은 고른 것에서 뺀다.
    mutating func prune(keeping profiles: Set<String>) {
        selected.removeAll { !profiles.contains($0) }
        if let current = lead, !selected.contains(current) { lead = selected.first }
    }
}

enum NewProjectText {
    static let membersTitle = "참여 직원"
    static let leadTitle = "담당"
    static let noMemberHint = "참여할 직원을 1명 이상 골라 주세요"
    static let loading = "직원 목록을 불러오는 중…"
    static let retryTitle = "다시 불러오기"
    static let createTitle = "만들기"
    /// 404 `profile_not_found`: 고른 직원이 그 사이 사라졌다.
    static let profileNotFound = "고른 직원을 찾지 못했어요. 직원 목록을 다시 불러와 주세요."
    /// 422 `not_a_member`: 담당이 참여 직원 안에 없다.
    static let leadNotMember = "담당은 참여 직원 중에서 골라 주세요."

    /// 참여 직원 줄의 AX 이름 · 담당 선택의 AX 이름.
    static func memberAccessibilityName(_ name: String) -> String { "참여 직원 \(name)" }
    static func leadAccessibilityName(_ name: String) -> String { "\(name) 담당으로 지정" }

    /// 작업 폴더 미리 보기: 이름을 입력하는 대로 바뀐다. 이름이 비었을 때만 `project`.
    static func folderPreview(name: String) -> String { WorkspaceText.defaultPreview(forProjectName: name) }
}

/// 직원 목록 높이: 한 줄 높이 × 줄 수, 최대 6줄까지(넘으면 스크롤).
enum NewProjectCrewLayout {
    static let rowHeight: CGFloat = 36
    static let maxVisibleRows = 6
    static func listHeight(rowCount: Int) -> CGFloat { CGFloat(min(max(rowCount, 0), maxVisibleRows)) * rowHeight }
}
