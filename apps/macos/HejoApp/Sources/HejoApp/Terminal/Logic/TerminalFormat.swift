// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 화면에 보이는 짧은 문구 만들기(시각·게이트 번호·컨텍스트). 시간대와 현재 시각은 인자로 받아 시험할 수 있다.
enum TerminalFormat {
    /// 프로젝트 박스 코드(`G1`, `G2`…). 불러온 목록에서의 위치(1부터)다.
    static func gateCode(position: Int) -> String { "G\(max(1, position))" }

    /// 위쪽 막대 시계 `HH:mm`.
    static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("HH:mm", timeZone).string(from: date)
    }

    /// 계약의 UTC ISO-8601 시각을 `HH:mm`(현지 시간)으로. 읽지 못하면 `nil`.
    static func clock(iso: String?, timeZone: TimeZone = .current) -> String? {
        guard let iso, let date = Timestamp.date(from: iso) else { return nil }
        return clock(date, timeZone: timeZone)
    }

    /// 입국 도장의 날짜 줄(`10 DEC · 10:21`).
    static func stampDate(iso: String?, timeZone: TimeZone = .current) -> String {
        guard let iso, let date = Timestamp.date(from: iso) else { return "" }
        let day = formatter("d MMM", timeZone, locale: Locale(identifier: "en_US_POSIX")).string(from: date).uppercased()
        return day + " · " + clock(date, timeZone: timeZone)
    }

    /// 컨텍스트 사용 비율(0…100). `percent`를 우선하고, 없으면 `used / limit`. 알 수 없으면 `nil`.
    static func contextPercent(used: Int?, limit: Int?, percent: Int?) -> Int? {
        if let percent { return min(100, max(0, percent)) }
        guard let used, let limit, limit > 0 else { return nil }
        let fraction = Double(min(limit, max(0, used))) / Double(limit)
        return Int((fraction * 100).rounded())
    }

    /// 토큰 수를 `72K` 모양으로.
    static func tokens(_ value: Int?) -> String {
        guard let value else { return "알 수 없음" }
        if value >= 1_000_000 { return oneDecimal(Double(value) / 1_000_000) + "M" }
        if value >= 1_000 { return oneDecimal(Double(value) / 1_000) + "K" }
        return String(value)
    }

    /// 토큰과 첨부 크기는 소수 첫째 자리까지 표시하고 끝의 .0은 생략한다.
    static func oneDecimal(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    private static func formatter(_ format: String, _ timeZone: TimeZone, locale: Locale = Locale(identifier: "en_US_POSIX")) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}
