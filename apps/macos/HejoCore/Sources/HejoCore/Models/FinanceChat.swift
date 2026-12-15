import Foundation

// 계약 17절 "금융 총괄 대화 (V7.4)"와 "변경 기록과 되돌리기 (V7.4)", 6절 "금융 화면 맥락 finance_context".
// 금융 대화 자체는 일반 채팅 경로(내장 금융 공간의 주제)로 돈다. `POST /finance`에는 총괄 지정 명령 둘만 남는다.

/// 금융 총괄 지정 명령.
public enum FinanceChatCommand: Sendable {
    case state
    /// 빈 `profile`은 해제다.
    case assign(revision: String, profile: String)

    public var fields: [String: String] {
        switch self {
        case .state:
            return ["action": "chat_state"]
        case let .assign(revision, profile):
            return ["action": "chat_assign", "revision": revision, "profile": profile]
        }
    }
}

/// `chat_state`의 `tool`. `unsupported`면 대화는 되지만 금융 자료 도구가 없다. 그 밖의 값은 `ready`로 읽는다.
public enum FinanceToolState: String, Sendable, Equatable {
    case ready, unsupported
}

/// 지정할 수 있는 직원 한 명(`chat_agent` 행). `name`은 서버가 정한 표시 이름 그대로다(비어 있으면 프로필 id).
public struct FinanceChatAgent: Identifiable, Equatable, Sendable {
    public let profile: String
    public let name: String

    public var id: String { profile }

    public init?(_ row: [String: String]) {
        guard row["type"] == "chat_agent", let profile = row["profile"], !profile.isEmpty else { return nil }
        self.profile = profile
        let display = row["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        name = display.isEmpty ? profile : display
    }
}

/// `chat_state` 결과: 첫 행(금융 총괄·판 번호·내장 금융 공간·도구)과 이어지는 후보 직원 행.
public struct FinanceChatState: Equatable, Sendable {
    /// 금융 총괄 프로필. 미지정은 빈 값.
    public let profile: String
    public let revision: String
    /// 내장 금융 공간의 프로젝트 id. 서버가 만들 수 없었으면 빈 값.
    public let projectID: String
    public let tool: FinanceToolState
    public let agents: [FinanceChatAgent]
}

/// 변경 기록 한 줄의 상태. 모르는 값은 되돌릴 수 없는 것(`locked`)으로 읽는다.
public enum FinanceChangeStatus: String, Sendable, Equatable {
    case undoable, undone, locked
}

/// 금융 총괄이 도구로 장부를 바꾼 기록 한 건(`change` 행).
public struct FinanceChange: Identifiable, Equatable, Sendable {
    public let id: String
    /// 변경 시각(시간대 포함 ISO 8601, 서버 값 그대로).
    public let at: String
    public let profile: String
    public let action: String
    public let summary: String
    public let status: FinanceChangeStatus

    public init?(_ row: [String: String]) {
        guard row["type"] == "change", let id = row["id"], !id.isEmpty else { return nil }
        self.id = id
        at = row["at"] ?? ""
        profile = row["profile"] ?? ""
        action = row["action"] ?? ""
        summary = row["summary"] ?? ""
        status = FinanceChangeStatus(rawValue: row["status"] ?? "") ?? .locked
    }
}

extension FinanceResponse {
    /// `chat_state` 응답 해석. 첫 행이 `chat_state`가 아니거나 `revision`·`profile`이 없으면 `nil`.
    /// `project_id`가 없는 응답은 빈 값으로 읽는다(금융 대화를 열 수 없다).
    public var chatState: FinanceChatState? {
        guard let first = rows.first, first["type"] == "chat_state",
              let revision = first["revision"], let profile = first["profile"] else { return nil }
        return FinanceChatState(
            profile: profile, revision: revision, projectID: first["project_id"] ?? "",
            tool: first["tool"] == FinanceToolState.unsupported.rawValue ? .unsupported : .ready,
            agents: rows.dropFirst().compactMap(FinanceChatAgent.init))
    }

    /// `changes` 응답의 change 행(서버 순서 그대로, 새 것부터).
    public var changes: [FinanceChange] { rows.compactMap(FinanceChange.init) }
}

/// 금융 창에서 금융 주제로 보내는 글에 싣는 화면 맥락(메시지 전송·주제 시작의 선택 필드 `finance_context`).
/// 일반 프로젝트의 주제에 보내면 서버가 `400 invalid_request`로 거절한다.
public struct FinanceContext: Sendable, Equatable, Encodable {
    /// 금융 창의 탭.
    public enum Page: String, Sendable, Encodable, CaseIterable {
        case home, ledger, assets, goals, inbox, accounts, connections, changes
    }

    public enum FocusKind: String, Sendable, Encodable, CaseIterable {
        case transaction, movement, inbox
    }

    /// 입력창 위에 붙인 항목 하나(그 항목의 금융 행 id).
    public struct Focus: Sendable, Equatable, Encodable {
        public var kind: FocusKind
        public var id: String

        public init(kind: FocusKind, id: String) {
            self.kind = kind
            self.id = id
        }
    }

    /// 금융 창에서 선택한 달(`YYYY-MM`).
    public var month: String
    public var page: Page
    /// 없으면 본문에 키 자체가 없다.
    public var focus: Focus?

    public init(month: String, page: Page, focus: Focus? = nil) {
        self.month = month
        self.page = page
        self.focus = focus
    }
}
