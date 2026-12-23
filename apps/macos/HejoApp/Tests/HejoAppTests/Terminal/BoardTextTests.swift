// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 글자판 문자열 규칙: 편명 5칸·상태 8칸 고정, 공백 채움, 긴 단어 자르기.
@Suite struct BoardTextTests {
    // 규칙: 편명 5칸 표시는 HejoCore FlightNumber 표(handoff AC11)와 같다.
    @Test(arguments: [
        (1, "HJ001"), (999, "HJ999"), (1000, "H1000"), (9999, "H9999"),
        (10000, "10000"), (99999, "99999"), (100000, "*0000"), (123456, "*3456"),
    ])
    func flightTextFollowsTheBoardTable(flightNo: Int, expected: String) {
        #expect(BoardText.flightText(flightNo: flightNo) == expected)
        #expect(BoardText.flightCells(flightNo: flightNo).count == 5)
        #expect(String(BoardText.flightCells(flightNo: flightNo)) == expected)
    }

    // 규칙: 화면 글자판은 HejoCore FlightNumber와 같은 표를 쓴다(따로 만든 표가 아니다).
    @Test func flightTextEqualsHejoCoreForEveryBoundaryNeighbour() throws {
        for number in [1, 2, 108, 998, 999, 1000, 1001, 9998, 9999, 10000, 10001, 99998, 99999, 100000, 100001, 123456, 999_999] {
            let core = try #require(FlightNumber(number: number)).boardText
            #expect(BoardText.flightText(flightNo: number) == core)
            #expect(core.count == 5)
        }
    }

    // 규칙: 비정상 편명(1보다 작음)은 5칸 자리표시로, 칸 수는 그대로 5다.
    @Test func invalidFlightNumberKeepsFiveCells() {
        #expect(BoardText.flightText(flightNo: 0) == "-----")
        #expect(BoardText.flightCells(flightNo: -3).count == 5)
    }

    // 규칙: 상태 글자판은 항상 8칸이고 모자란 칸은 오른쪽 공백으로 채운다.
    @Test(arguments: [
        ("OPEN", "OPEN    "), ("HOLDING", "HOLDING "), ("PAGING", "PAGING  "),
        ("BOARDING", "BOARDING"), ("DEPARTED", "DEPARTED"), ("DELAYED", "DELAYED "), ("STANDBY", "STANDBY "),
    ])
    func statusPadsToEightCells(word: String, expected: String) {
        #expect(BoardText.statusText(word) == expected)
        #expect(BoardText.statusCells(word).count == 8)
    }

    // 규칙: 8칸보다 긴 단어는 앞 8글자만 쓰고(칸 수를 넘기지 않는다), 소문자는 글자판 대문자로 바꾼다.
    @Test func longStatusWordIsCutAtEightCells() {
        #expect(BoardText.statusText("UNKNOWNSTATUS") == "UNKNOWNS")
        #expect(BoardText.statusText("open") == "OPEN    ")
        #expect(BoardText.statusText("") == "        ")
    }

    // 규칙: 계약의 모든 상태 단어가 글자판 8칸에 잘리지 않고 들어간다.
    @Test func everyContractStatusWordFitsWithoutCutting() {
        let words = TopicStatus.allCases.map(\.rawValue) + MemberStatus.allCases.map(\.rawValue) + ProjectStatus.allCases.map(\.rawValue)
        for word in words {
            #expect(word.count <= BoardText.statusCellCount)
            #expect(BoardText.statusText(word).trimmingCharacters(in: .whitespaces) == word)
        }
    }

    // 규칙: 허락·질문 대기는 호박, 작업 중은 초록, 끝남·쉼은 흐림, 오류는 빨강(시안 색 의미).
    @Test func statusToneFollowsColorMeaning() {
        #expect(StatusTone(TopicStatus.holding) == .waiting)
        #expect(StatusTone(TopicStatus.paging) == .waiting)
        #expect(StatusTone(TopicStatus.boarding) == .running)
        #expect(StatusTone(TopicStatus.departed) == .idle)
        #expect(StatusTone(TopicStatus.delayed) == .error)
        #expect(StatusTone(MemberStatus.standby) == .idle)
        #expect(StatusTone(ProjectStatus.open) == .idle)
    }

    // 규칙: 직원 카드는 작업 중이면 초록 테두리, 허락·질문 대기면 호박 테두리, 그 밖에는 기본.
    @Test func crewEmphasisFollowsMemberStatus() {
        #expect(CrewEmphasis(.boarding) == .working)
        #expect(CrewEmphasis(.holding) == .waiting)
        #expect(CrewEmphasis(.paging) == .waiting)
        #expect(CrewEmphasis(.standby) == .normal)
        #expect(CrewEmphasis(.delayed) == .normal)
    }

    @Test func roleLabelsAreKorean() {
        #expect(RoleLabel.text(for: "developer") == "개발자")
        #expect(RoleLabel.text(for: "custom-role") == "custom-role")
        #expect(RoleLabel.text(for: nil) == "직원")
    }
}
