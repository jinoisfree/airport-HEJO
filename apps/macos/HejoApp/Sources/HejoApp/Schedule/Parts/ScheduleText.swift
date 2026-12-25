// 예약 화면의 시각과 짧은 말. 화면마다 같은 모양으로 적게 한곳에 둔다. 시각은 이 Mac의 시간대로 보인다.
import Foundation

struct ScheduleText {
    var calendar: Calendar

    init(calendar: Calendar = .current) { self.calendar = calendar }

    static let dayNames = ["일", "월", "화", "수", "목", "금", "토"]

    /// `09:05`
    func clock(_ date: Date) -> String {
        let part = calendar.dateComponents([.hour, .minute], from: date)
        return Self.pad(part.hour ?? 0) + ":" + Self.pad(part.minute ?? 0)
    }

    /// `오전 9:05`
    func koreanClock(_ date: Date) -> String {
        let part = calendar.dateComponents([.hour, .minute], from: date)
        return Self.koreanClock(minutes: (part.hour ?? 0) * 60 + (part.minute ?? 0))
    }

    static func koreanClock(minutes: Int) -> String {
        let hour = minutes / 60 % 24
        return "\(hour < 12 ? "오전" : "오후") \(hour % 12 == 0 ? 12 : hour % 12):\(pad(minutes % 60))"
    }

    /// `어제`, `오늘`, `내일`, 그 밖은 `12/26 토`.
    func relativeDay(_ date: Date, now: Date) -> String {
        switch days(from: now, to: date) {
        case -1: return "어제"
        case 0: return "오늘"
        case 1: return "내일"
        default:
            let part = calendar.dateComponents([.month, .day, .weekday], from: date)
            return "\(part.month ?? 0)/\(part.day ?? 0) \(Self.dayNames[(part.weekday ?? 1) - 1])"
        }
    }

    /// `12월 26일(토) 오전 11:00`
    func full(_ date: Date) -> String { "\(day(date)) \(koreanClock(date))" }

    /// `12월 26일(토)`
    func day(_ date: Date) -> String {
        let part = calendar.dateComponents([.month, .day, .weekday], from: date)
        return "\(part.month ?? 0)월 \(part.day ?? 0)일(\(Self.dayNames[(part.weekday ?? 1) - 1]))"
    }

    /// 다음 실행까지: `곧`, `12분 뒤`, `3시간 5분 뒤`, 하루가 넘으면 `relativeDay`.
    func until(_ date: Date, now: Date) -> String {
        let minutes = Int((date.timeIntervalSince(now) / 60).rounded())
        if minutes < 1 { return "곧" }
        if minutes < 60 { return "\(minutes)분 뒤" }
        if minutes < 1440 { return "\(minutes / 60)시간 \(minutes % 60 == 0 ? "" : "\(minutes % 60)분 ")뒤" }
        return relativeDay(date, now: now)
    }

    /// 달력의 날 차이.
    func days(from start: Date, to end: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 0
    }

    /// `38초`, `1분 12초`, `1시간 3분`
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)초" }
        if total < 3600 { return total % 60 == 0 ? "\(total / 60)분" : "\(total / 60)분 \(total % 60)초" }
        return total % 3600 < 60 ? "\(total / 3600)시간" : "\(total / 3600)시간 \(total % 3600 / 60)분"
    }

    private static func pad(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
}

extension ScheduleMark {
    var label: String {
        switch self {
        case .next: "예정"
        case .running: "실행 중"
        case .ok: "성공"
        case .failed: "실패"
        case .missed: "놓침"
        case .stopped: "중지함"
        case .sending: "보내는 중"
        case .undelivered: "못 보냄"
        case .unknown: "결과 모름"
        case .needsAnswer: "내 답 기다림"
        }
    }

    var symbol: String {
        switch self {
        case .next, .running: "airplane"
        case .ok: "checkmark"
        case .failed, .undelivered: "exclamationmark.triangle"
        case .missed, .stopped: "minus"
        case .sending: "paperplane"
        case .unknown: "questionmark"
        case .needsAnswer: "exclamationmark.bubble"
        }
    }
}
