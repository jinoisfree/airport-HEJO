// HEJO v1 10단계 추가 3(갈래 D). 가운데 영역(CenterView) 안 고정 크기와 최소 너비.
// 뷰와 시험이 같은 상수를 쓰도록 모았다. 최소 너비는 `CenterMinimumWidthTests`가 실제 뷰로 재어 확인한다.
import CoreGraphics

enum CenterMetrics {
    /// 카드 안쪽 여백(좌우 각각).
    static let cardPadding: CGFloat = 20
    /// 출발 안내판 바깥·안쪽 여백(좌우 각각).
    static let boardPadding: CGFloat = 12
    static let boardRowPadding: CGFloat = 4
    /// 카드 아래 여백. GATES의 `+ New Project`도 같은 값을 아래에 두어 `+ New Topic`과 같은 높이에 놓인다(REQ-HV11-07).
    static let cardBottomPadding: CGFloat = 16
    /// 안내판 열: FLIGHT·STATUS의 칸 너비와 열 사이 간격(v1-1 REQ-HV11-05: 받는 직원 열을 없앴다).
    static let flightColumn: CGFloat = 78
    static let statusColumn: CGFloat = 116
    static let columnSpacing: CGFloat = 12
    /// 주제 열이 줄 수 있는 가장 작은 너비. 예전 96에 없앤 받는 직원 열의 폭(26)과 그 앞 간격(12)을 더한 값이다
    /// (그 폭을 주제 열이 넘겨받아 안내판 한 줄 최소 너비와 가운데 최소 너비 424는 그대로다).
    static let topicColumnMinimum: CGFloat = 134

    /// 직원 줄: 카드 한 장이 줄 수 있는 가장 작은 너비(이름 + 역할이 다 보이는 자연 너비를 잰 값). 카드 폭은 `CrewFlowLayout`이 정한다
    /// (3칸 폭, ＋는 흐름의 마지막 칸 44pt). 담당 카드는 역할 뒤에 ' · 담당'이 붙어 더 길다.
    static let crewCardMinimum: CGFloat = 104

    /// 안내판 한 줄(FLIGHT·주제·STATUS + 열 간격 2 + 줄 좌우 여백)의 최소 너비.
    static var boardRowMinimum: CGFloat {
        flightColumn + topicColumnMinimum + statusColumn + columnSpacing * 2 + boardRowPadding * 2
    }
    /// 출발 안내판 최소 너비(줄 최소 + 안내판 좌우 여백).
    static var boardMinimum: CGFloat { boardRowMinimum + boardPadding * 2 }
    /// 직원 줄 최소 너비: 카드 3장 + 사이 간격 둘(＋는 같은 흐름이라 따로 더하지 않는다).
    static var crewRowMinimum: CGFloat {
        crewCardMinimum * CGFloat(CrewFlowLayout.columns) + CrewFlowLayout.spacing * CGFloat(CrewFlowLayout.columns - 1)
    }

    /// 가운데 영역 최소 너비 = 카드 좌우 여백 + 가장 넓게 요구하는 칸(안내판 424−40 = 384). 안내판 머리(DEPARTURES + 필터 세 개)는
    /// 세 자리 수 개수까지 약 370이라 이보다 좁다. `CenterMinimumWidthTests`가 실제 뷰로 재어 확인한다.
    static var minimumWidth: CGFloat { cardPadding * 2 + max(boardMinimum, crewRowMinimum) }
}
