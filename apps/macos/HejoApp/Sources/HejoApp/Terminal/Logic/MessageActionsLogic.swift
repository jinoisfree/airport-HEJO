// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import AppKit
import Foundation
import HejoCore

/// 클립보드. 화면은 `NSPasteboard`를, 시험은 기록하는 가짜를 넣는다(H6).
@MainActor
protocol Clipboard: AnyObject {
    func copy(_ text: String)
}

@MainActor
final class SystemClipboard: Clipboard {
    func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }
}

/// Finder에서 폴더를 보여 주는 동작(G6). 화면은 `NSWorkspace`를, 시험은 기록하는 가짜를 넣는다.
@MainActor
protocol FileRevealer: AnyObject {
    func reveal(path: String)
}

@MainActor
final class SystemFileRevealer: FileRevealer {
    func reveal(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

/// 프로젝트 작업 폴더 글(G3+·G6–G8).
enum WorkspaceText {
    static let revealDisabledHelp = "서버 Mac에서만 열 수 있어요"

    /// 새 프로젝트에서 작업 폴더를 비웠을 때 미리 보여 주는 기본 폴더. 서버 규칙을 따른다:
    /// 이름의 `/`·`:`·제어 문자는 `-`, 앞뒤 공백·점 제거, 비면 `project`. (같은 이름이 이미 있으면 서버가 ` 2`를 붙인다.)
    static func defaultPreview(forProjectName name: String) -> String {
        let replaced = String(name.unicodeScalars.map { scalar -> Character in
            scalar == "/" || scalar == ":" || CharacterSet.controlCharacters.contains(scalar) ? "-" : Character(scalar)
        })
        let trimmed = replaced.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return "~/HEJO/" + (trimmed.isEmpty ? "project" : trimmed)
    }

    /// 자동완성을 물어볼 만한 입력인가(비었거나 홈 기준 경로가 아니면 묻지 않는다).
    static func shouldComplete(_ input: String) -> Bool {
        let value = input.trimmingCharacters(in: .whitespaces)
        return value.hasPrefix("~") || value.hasPrefix("/")
    }
}

/// 중지된 답 아래 '되돌리기 요청'(H8)이 보내는 문구. 기존 hejo의 되돌리기 문구와 같다.
enum UndoRequest {
    static let text = "이미 바꾼 것을 먼저 목록으로 보여 주고, 확인 뒤 되돌려 줘"
}

/// 이름 입력 카드(새 프로젝트·새 주제·이름 바꾸기)의 확인 버튼 규칙(G3).
enum NameRules {
    static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 빈칸이거나 글자 수 한도를 넘으면 `false`(만들기 버튼 비활성).
    static func canSubmit(_ name: String, limit: Int) -> Bool {
        let value = trimmed(name)
        return !value.isEmpty && value.count <= limit
    }
}

/// 질문 카드의 선택·제출 규칙(H2).
enum QuestionAnswers {
    /// 선택지를 눌렀을 때의 새 답. 여러 개 고르기(`multi_select`)는 `, `로 이어 한 문자열로 만든다(형식은 계약의 [미확인] 항목).
    static func toggled(current: String?, choice: String, multiSelect: Bool) -> String {
        var values = (current ?? "").components(separatedBy: ", ").filter { !$0.isEmpty }
        if multiSelect {
            if let index = values.firstIndex(of: choice) { values.remove(at: index) } else { values.append(choice) }
        } else {
            values = [choice]
        }
        return values.joined(separator: ", ")
    }

    static func isSelected(current: String?, choice: String) -> Bool {
        (current ?? "").components(separatedBy: ", ").contains(choice)
    }

    /// 카드 대신 대화창에 직접 답했을 때 카드에 넣는 답. 끼워 넣은 글이 늦게 닿아도 답을 잃지 않게 글을 그대로 담고,
    /// 같은 글이 대화에도 전달되므로 두 번 처리하지 않게 알린다.
    static func directReply(_ text: String) -> String {
        "사용자가 선택지를 고르지 않고 대화창에 직접 답했습니다. 선택지보다 이 글을 우선하세요. 같은 글이 대화에도 전달되니 한 번만 처리하세요.\n\n\(text)"
    }

    /// 대화창에 쓴 글이 답이 되는 질문: 이 주제에서 바로 그 글을 받는 직원이 연 것만(헤드가 넘긴 다른 주제의 질문은 아니다).
    static func answeredByReply(_ items: [Pending], topicID: String, recipients: [String]) -> [QuestionPending] {
        items.compactMap { item in
            guard case .question(let question) = item, question.topicID == topicID, recipients.contains(question.profile) else { return nil }
            return question
        }
    }

    /// 제출 본문: 모든 `qid`를 담고, 답하지 않은 것은 `nil`(건너뜀).
    static func payload(for question: QuestionPending, answers: [String: String]) -> [String: String?] {
        Dictionary(uniqueKeysWithValues: question.questions.map { entry in
            let value = answers[entry.qid] ?? ""
            return (entry.qid, value.isEmpty ? nil : value)
        })
    }
}

/// 입력창과 직원 정보가 같은 우선순위로 보여 주는 모델과 추론.
struct AgentSelectionDisplay {
    let model: ModelRef?
    let modelTitle: String
    let reasoningTitle: String

    init(settings: AgentSettings?, profileConfig: AgentConfig?, models: ModelList?) {
        let override = settings?.model.value
        model = override ?? profileConfig?.model ?? models?.current
        if let model {
            let name = ModelCatalog.displayName(for: model.id)
            modelTitle = name + (override == nil ? ReasoningName.defaultSuffix : "")
        } else {
            modelTitle = "모델"
        }
        if let level = settings?.reasoning.value {
            reasoningTitle = level.rawValue
        } else if let level = profileConfig?.reasoning, !level.isEmpty {
            reasoningTitle = ReasoningName.display(level) + ReasoningName.defaultSuffix
        } else {
            reasoningTitle = ReasoningName.hermesDefault
        }
    }
}

/// 직원 정보 팝오버(C8) 글.
struct AgentInfoSummary: Equatable {
    var name: String
    var role: String
    var status: String
    var model: String
    var reasoning: String
    var permission: String
    /// 켜진 도구(연결도 된 것).
    var enabledToolsets: [String]
    /// 켜진 스킬.
    var enabledSkills: [String]
    /// 연결이 필요한 도구(`configured == false`).
    var needsConnection: [String]
    /// 이 프로젝트의 작업 폴더(서버 경로). 모르면 빈 글.
    var workspacePath: String

    static func make(
        member: Member?, info: AgentInfo?, settings: AgentSettings?, profileConfig: AgentConfig?, models: ModelList?, workspacePath: String
    ) -> AgentInfoSummary {
        let profile = info?.profile ?? member?.profile ?? ""
        let name = [info?.displayName, member?.displayName].compactMap { $0 }.first { !$0.isEmpty } ?? profile
        let selection = AgentSelectionDisplay(settings: settings, profileConfig: profileConfig, models: models)
        return AgentInfoSummary(
            name: name,
            role: RoleLabel.text(for: info?.role ?? member?.role),
            status: member?.status.rawValue ?? "알 수 없음",
            model: selection.modelTitle,
            reasoning: selection.reasoningTitle,
            permission: (settings?.permission.value ?? .ask).rawValue,
            enabledToolsets: (info?.toolsets ?? []).filter { $0.enabled && $0.configured }.map(\.name),
            enabledSkills: (info?.skills ?? []).filter(\.enabled).map(\.name),
            needsConnection: (info?.toolsets ?? []).filter { !$0.configured }.map(\.name), workspacePath: workspacePath)
    }
}
