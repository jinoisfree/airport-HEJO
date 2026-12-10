// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 출발 안내판 글자판(고정 칸 수) 문자열 규칙. 화면 쪽은 이 순수 함수만 쓴다.
/// 편명 5칸 규칙은 HejoCore `FlightNumber`가 원본이다(여기서 다시 정의하지 않는다).
enum BoardText {
    /// 편명 칸 수(시안 v23 `FLIGHT` 열).
    static let flightCellCount = 5
    /// 상태 칸 수(시안 v23 `STATUS` 열). 가장 긴 상태 단어 `BOARDING`·`DEPARTED`가 8글자다.
    static let statusCellCount = 8

    /// 편명 5칸 글자판 문자열. `flight_no`가 1보다 작은 비정상 값이면 `-----`.
    static func flightText(flightNo: Int) -> String {
        FlightNumber(number: flightNo)?.boardText ?? FlightNumber.invalidBoardText
    }

    /// 편명 5칸(글자 하나씩).
    static func flightCells(flightNo: Int) -> [Character] {
        fixedCells(flightText(flightNo: flightNo), count: flightCellCount)
    }

    /// 상태 8칸 문자열. 모자라면 오른쪽을 공백으로 채우고, 넘치면 앞 8글자만 쓴다(칸 수는 항상 8).
    static func statusText(_ word: String) -> String {
        String(statusCells(word))
    }

    /// 상태 8칸(글자 하나씩).
    static func statusCells(_ word: String) -> [Character] {
        fixedCells(word, count: statusCellCount)
    }

    /// 글자판 한 줄: 대문자로 바꾸고, `count`칸에 맞춰 오른쪽을 공백으로 채우거나 자른다.
    static func fixedCells(_ text: String, count: Int) -> [Character] {
        let upper = Array(text.uppercased().prefix(max(0, count)))
        return upper + Array(repeating: " ", count: max(0, count - upper.count))
    }
}

/// 상태 단어의 색 의미(시안 v23: 호박 = 사람 손이 필요함, 초록 = 작업 중, 흐림 = 끝남·쉼).
enum StatusTone: Equatable {
    /// HOLDING·PAGING: 사용자의 답이 필요하다.
    case waiting
    /// BOARDING: 작업 중.
    case running
    /// DEPARTED·STANDBY·OPEN: 끝났거나 쉬는 중.
    case idle
    /// DELAYED: 오류.
    case error

    init(_ status: TopicStatus) {
        switch status {
        case .holding, .paging: self = .waiting
        case .boarding: self = .running
        case .departed: self = .idle
        case .delayed: self = .error
        }
    }

    init(_ status: MemberStatus) {
        switch status {
        case .holding, .paging: self = .waiting
        case .boarding: self = .running
        case .standby: self = .idle
        case .delayed: self = .error
        }
    }

    init(_ status: ProjectStatus) {
        switch status {
        case .holding, .paging: self = .waiting
        case .boarding: self = .running
        case .open, .departed: self = .idle
        case .delayed: self = .error
        }
    }
}

/// 직원 카드의 모양(시안 v23: 작업 중 = 테두리 회전 빛, 허락·질문 대기 = 호박 테두리).
enum CrewEmphasis: Equatable {
    case working
    case waiting
    case normal

    init(_ status: MemberStatus) {
        switch status {
        case .boarding: self = .working
        case .holding, .paging: self = .waiting
        case .standby, .delayed: self = .normal
        }
    }
}

/// 직원 역할 표시 문구(계약 5절 `Member.role` 값). 모르는 값은 그대로 보인다.
enum RoleLabel {
    static func text(for role: String?) -> String {
        switch role {
        case "researcher": return "리서처"
        case "writer": return "작가"
        case "developer": return "개발자"
        case "assistant": return "비서"
        case "analyst": return "분석가"
        case let other?: return other
        case nil: return "직원"
        }
    }
}
