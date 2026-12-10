import Foundation

/// 편명. 서버는 정수 `flight_no`와 전체 `flight_code`를 주고, 글자판 5칸 표시는 이 순수 함수가 만든다(AC11).
///
/// 5칸 규칙: 1–999 → `HJ001`–`HJ999`, 1000–9999 → `H1000`–`H9999`,
/// 10000–99999 → `10000`–`99999`, 100000 이상 → `*` + 끝 4자리.
public struct FlightNumber: Sendable, Hashable {
    public let number: Int

    /// 편명은 1부터 시작한다(계약 9.2절). 1보다 작으면 `nil`.
    public init?(number: Int) {
        guard number >= 1 else { return nil }
        self.number = number
    }

    /// 전체 편명 `flight_code`: `HJ` + 최소 3자리 0채움(예: `HJ001`, `HJ1000`, `HJ123456`).
    public var fullCode: String {
        "HJ" + Self.zeroPadded(number, width: 3)
    }

    /// 글자판 5칸 표시 문자열(항상 5글자).
    public var boardText: String {
        switch number {
        case 1...999: return "HJ" + Self.zeroPadded(number, width: 3)
        case 1_000...9_999: return "H" + String(number)
        case 10_000...99_999: return String(number)
        default: return "*" + Self.zeroPadded(number % 10_000, width: 4)
        }
    }

    /// 편명이 유효하지 않을 때 글자판에 쓰는 5칸 자리표시.
    public static let invalidBoardText = "-----"

    private static func zeroPadded(_ value: Int, width: Int) -> String {
        let s = String(value)
        return String(repeating: "0", count: max(0, width - s.count)) + s
    }
}
