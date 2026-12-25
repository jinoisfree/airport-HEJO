// 시간대의 벽시계와 실제 시각 사이의 변환. 벽시계는 1970-01-01 00:00부터 센 분으로 다룬다.
import Foundation

struct ScheduleWallClock {
    let zone: TimeZone

    func minute(of date: Date) -> Int {
        Self.floorDiv(Int(date.timeIntervalSince1970.rounded(.down)) + zone.secondsFromGMT(for: date), 60)
    }

    /// 벽시계의 그 분이 가리키는 실제 시각. Hermes(파이썬 `fold` 0, 1)와 같은 순서다.
    /// 두 번 오는 시각은 앞의 것부터, 여름 시간에 사라진 시각은 한 시간 밀린 것부터 준다.
    func instants(_ minute: Int) -> [Date] {
        let local = Double(minute * 60)
        let before = Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: local - 86400)))
        let after = Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: local + 86400)))
        let first = Date(timeIntervalSince1970: local - before)
        if before == after { return [first] }
        let second = Date(timeIntervalSince1970: local - after)
        let firstHolds = Double(zone.secondsFromGMT(for: first)) == before
        let secondHolds = Double(zone.secondsFromGMT(for: second)) == after
        if firstHolds == secondHolds { return [first, second] }
        return [firstHolds ? first : second]
    }

    // MARK: 날짜

    /// 1970-01-01부터 센 날. 없는 날짜는 `nil`.
    static func day(_ year: Int, _ month: Int, _ day: Int) -> Int? {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        let shifted = month <= 2 ? year - 1 : year
        let era = floorDiv(shifted, 400), ofEra = shifted - era * 400
        let ofYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146_097 + ofEra * 365 + ofEra / 4 - ofEra / 100 + ofYear - 719_468
        return civil(days) == (year, month, day) ? days : nil
    }

    static func civil(_ days: Int) -> (year: Int, month: Int, day: Int) {
        let shifted = days + 719_468
        let era = floorDiv(shifted, 146_097), ofEra = shifted - era * 146_097
        let yearOfEra = (ofEra - ofEra / 1460 + ofEra / 36524 - ofEra / 146_096) / 365
        let ofYear = ofEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let part = (5 * ofYear + 2) / 153
        let month = part < 10 ? part + 3 : part - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, ofYear - (153 * part + 2) / 5 + 1)
    }

    /// 일요일 0.
    static func weekday(_ days: Int) -> Int { ((days + 4) % 7 + 7) % 7 }

    static func floorDiv(_ value: Int, _ by: Int) -> Int {
        value >= 0 ? value / by : -((-value + by - 1) / by)
    }
}
