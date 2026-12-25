// cron식 다섯 칸. Hermes가 쓰는 croniter와 같은 뜻으로 읽는다(처음과 끝이 같은 범위, 거꾸로 적은 범위, 날과 요일의 관계).
import Foundation

struct ScheduleCron {
    enum Failure: Error {
        /// Hermes는 알지만 이 앱은 계산하지 못한다(`L`, `W`, 초와 해를 적은 여섯·일곱 칸).
        case unsupported
        case invalid
    }

    /// 값마다 한 비트.
    private(set) var minutes: UInt64 = 0
    private(set) var hours: UInt64 = 0
    private(set) var days: UInt64 = 0
    private(set) var months: UInt64 = 0
    /// 일요일 0.
    private(set) var weekdays: UInt64 = 0
    /// 날과 요일을 둘 다 적었다. 하나만 맞아도 돈다.
    private var eitherDay = false

    init(_ expression: String) throws(Failure) {
        let fields = Self.fields(expression).map { $0.lowercased() }
        guard (5...7).contains(fields.count), fields.allSatisfy({ $0.allSatisfy(Self.isAllowed) }) else { throw .invalid }
        guard fields.count == 5, !Self.hasLastOrNearest(day: fields[2], weekday: fields[4]) else { throw .unsupported }
        minutes = try Self.bits(fields[0], 0...59)
        hours = try Self.bits(fields[1], 0...23)
        days = try Self.bits(fields[2], 1...31)
        months = try Self.bits(fields[3], 1...12, names: Self.monthNames)
        weekdays = try Self.bits(fields[4], 0...6, names: Self.dayNames)
        eitherDay = !Self.isAny(fields[2], full: days.nonzeroBitCount == 31, other: fields[4])
            && !Self.isAny(fields[4], full: weekdays.nonzeroBitCount == 7, other: fields[2])
    }

    static func fields(_ expression: String) -> [String] { expression.split(whereSeparator: \.isWhitespace).map(String.init) }

    var timesPerDay: Int { minutes.nonzeroBitCount * hours.nonzeroBitCount }

    /// `minute`(벽시계) 뒤에 처음 맞는 분. 실행되는 날이 없으면 `nil`.
    func next(after minute: Int) -> Int? {
        let start = minute + 1
        let today = ScheduleWallClock.floorDiv(start, 1440)
        // 윤년이 아닌 세기의 해를 끼면 2월 29일은 8년 만에 온다.
        for day in today...(today + 9 * 366) where matches(day: day) {
            if let time = firstTime(from: day == today ? start - today * 1440 : 0) { return day * 1440 + time }
        }
        return nil
    }

    private func matches(day: Int) -> Bool {
        let date = ScheduleWallClock.civil(day)
        guard Self.has(months, date.month) else { return false }
        let onDay = Self.has(days, date.day), onWeekday = Self.has(weekdays, ScheduleWallClock.weekday(day))
        return eitherDay ? onDay || onWeekday : onDay && onWeekday
    }

    private func firstTime(from minute: Int) -> Int? {
        for hour in (minute / 60)..<24 where Self.has(hours, hour) {
            // 지난 분의 비트를 지운다.
            let left = hour == minute / 60 ? minutes & (~0 << UInt64(minute % 60)) : minutes
            if left != 0 { return hour * 60 + left.trailingZeroBitCount }
        }
        return nil
    }

    // MARK: 읽기

    private static let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let dayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    private static func has(_ bits: UInt64, _ value: Int) -> Bool { bits >> UInt64(value) & 1 == 1 }

    /// Hermes가 받는 글자. `#`과 `?`는 Hermes도 거절한다.
    private static func isAllowed(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || "*,-/".contains(character))
    }

    private static func hasLastOrNearest(day: String, weekday: String) -> Bool {
        day.split(separator: ",").contains { part in
            let bare = part.hasPrefix("w") ? part.dropFirst() : part.hasSuffix("w") ? part.dropLast() : ""
            return part == "l" || part.hasSuffix("-l") || Int(bare).map { (1...31).contains($0) } == true
        } || weekday.split(separator: ",").contains { $0.hasPrefix("l") && Int($0.dropFirst()).map { (0...7).contains($0) } == true }
    }

    /// 이 칸이 "아무 날이나"인가. 모든 값을 적은 칸은 상대 칸에 `*`이 있을 때만 그렇게 읽힌다.
    private static func isAny(_ field: String, full: Bool, other: String) -> Bool {
        field.split(separator: ",").contains("*") || (full && other.contains("*"))
    }

    private static func bits(_ field: String, _ range: ClosedRange<Int>, names: [String] = []) throws(Failure) -> UInt64 {
        var bits: UInt64 = 0
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            for value in try values(part, range, names: names) {
                guard range.contains(value) else { throw .invalid }
                bits |= 1 << UInt64(value)
            }
        }
        return bits
    }

    private static func values(_ part: Substring, _ range: ClosedRange<Int>, names: [String]) throws(Failure) -> [Int] {
        let halves = part.split(separator: "/", omittingEmptySubsequences: false)
        guard halves.count <= 2, let step = halves.count == 2 ? Int(halves[1]) : 1, step > 0 else { throw .invalid }
        if halves[0] == "*" { return Array(stride(from: range.lowerBound, through: range.upperBound, by: step)) }
        let bounds = halves[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count <= 2, let low = value(bounds[0], range, names: names) else { throw .invalid }
        if bounds.count == 1, halves.count == 1 { return [low] }
        // `10/5`는 10부터 끝까지다.
        guard let high = bounds.count == 2 ? value(bounds[1], range, names: names) : range.upperBound,
              max(low, high) <= range.upperBound
        else { throw .invalid }
        if low < high { return Array(stride(from: low, through: high, by: step)) }
        // `mon-mon`은 한 바퀴 전체를 뜻한다.
        if low == high { return Array(stride(from: range.lowerBound, through: range.upperBound, by: step)) }
        // `22-6`은 끝을 지나 처음으로 이어진다. 이어지는 자리는 croniter의 셈을 그대로 따른다.
        let head = Array(stride(from: low, through: range.upperBound, by: step))
        let left = range.upperBound - (head.last ?? low)
        return head + stride(from: range.lowerBound + (left + 1 < step ? step - left : 0), through: high, by: step)
    }

    private static func value(_ text: Substring, _ range: ClosedRange<Int>, names: [String]) -> Int? {
        let number = names.firstIndex(of: String(text)).map { $0 + range.lowerBound } ?? Int(text)
        // 일요일은 7로도 적는다.
        return range == 0...6 && number == 7 ? 0 : number
    }
}
