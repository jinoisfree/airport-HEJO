import Testing

@testable import HejoCore

// 보호하는 계약: AC11 편명 5칸 표시 규칙, 계약 9.2절 `flight_code`(HJ + 최소 3자리 0채움).
@Suite("편명 표시(AC11·계약 9.2절)")
struct FlightNumberTests {
    @Test("5칸 표시 경계값", arguments: [
        (1, "HJ001"), (999, "HJ999"), (1000, "H1000"), (9999, "H9999"),
        (10000, "10000"), (99999, "99999"), (100000, "*0000"), (123456, "*3456"),
        (108, "HJ108"), (10, "HJ010"), (1_000_000, "*0000"), (1_234_567, "*4567"),
    ])
    func boardText(number: Int, expected: String) throws {
        let flight = try #require(FlightNumber(number: number))
        #expect(flight.boardText == expected)
        #expect(flight.boardText.count == 5, "글자판은 항상 5칸")
    }

    @Test("전체 flight_code: HJ + 최소 3자리 0채움, 넘치면 그대로", arguments: [
        (1, "HJ001"), (108, "HJ108"), (999, "HJ999"), (1000, "HJ1000"), (123456, "HJ123456"),
    ])
    func fullCode(number: Int, expected: String) throws {
        #expect(try #require(FlightNumber(number: number)).fullCode == expected)
    }

    @Test("편명은 1부터: 0과 음수는 만들 수 없고 Topic 표시는 자리표시 5칸")
    func invalidNumbers() {
        #expect(FlightNumber(number: 0) == nil)
        #expect(FlightNumber(number: -5) == nil)
        let topic = Topic(
            id: "t", projectID: "p", title: "x", flightNo: 0, flightCode: "", status: .departed,
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z")
        #expect(topic.flightBoardText == "-----")
        #expect(topic.flightBoardText.count == 5)
    }
}
