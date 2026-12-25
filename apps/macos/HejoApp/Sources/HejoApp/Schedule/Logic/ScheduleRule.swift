// 다섯 칸 창의 일정(`ScheduleRuleDraft`)과 Hermes 일정 문자열 사이의 변환, 화면에 보일 말.
import Foundation
import HejoCore

enum ScheduleRule {
    /// Hermes에 보낼 일정. `every 30m`, ISO 시각, cron식 다섯 칸 중 하나다. 아직 정하지 못했으면 `nil`.
    static func hermes(_ rule: ScheduleRuleDraft, now: Date) -> String? {
        guard problem(rule, now: now) == nil, let zone = zone(of: rule, fallback: .current),
              case .success(let plan) = plan(rule, zone: zone)
        else { return nil }
        switch plan {
        case .cron(let expression): return expression
        case .interval(let minutes): return minutes % 60 == 0 ? "every \(minutes / 60)h" : "every \(minutes)m"
        case .once(let date): return date.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: zone))
        }
    }

    /// 저장할 수 없는 까닭: `언제 할지 골라 주세요`, `시각을 정해 주세요`, `이미 지난 시각이에요` …
    static func problem(_ rule: ScheduleRuleDraft, now: Date) -> String? {
        guard let zone = zone(of: rule, fallback: .current) else { return "알 수 없는 시간대예요" }
        switch plan(rule, zone: zone) {
        case .failure(let refusal):
            return refusal.reason
        case .success(.once(let date)):
            return date > now ? nil : "이미 지난 시각이에요"
        case .success(.cron(let expression)):
            // 앱이 계산하지 못하는 식은 Hermes가 판단한다.
            guard let cron = try? ScheduleCron(expression) else { return nil }
            return cron.next(after: ScheduleWallClock(zone: zone).minute(of: now)) == nil ? "실행되는 날이 없는 일정이에요" : nil
        case .success(.interval):
            return nil
        }
    }

    // MARK: 실행 방식

    enum Plan: Equatable {
        case cron(String), once(Date)
        case interval(minutes: Int)
    }

    struct Refusal: Error, Equatable { let reason: String }

    /// 정하지 않은 시간대는 `fallback`이다. 모르는 이름이면 `nil`.
    static func zone(of rule: ScheduleRuleDraft, fallback: TimeZone) -> TimeZone? {
        rule.timeZone.map { TimeZone(identifier: $0) } ?? fallback
    }

    static func plan(_ rule: ScheduleRuleDraft, zone: TimeZone) -> Result<Plan, Refusal> {
        func refuse(_ reason: String) -> Result<Plan, Refusal> { .failure(Refusal(reason: reason)) }
        func daily(_ day: String, _ weekday: String) -> Result<Plan, Refusal> {
            guard let time = rule.time, (0..<1440).contains(time) else { return refuse("시각을 정해 주세요") }
            return .success(.cron("\(time % 60) \(time / 60) \(day) * \(weekday)"))
        }
        switch rule.kind {
        case nil: return refuse("언제 할지 골라 주세요")
        case .daily: return daily("*", "*")
        case .weekdays: return daily("*", "1-5")
        case .weekly:
            let days = rule.weekdays.filter((0...6).contains).sorted()
            return days.isEmpty ? refuse("요일을 골라 주세요") : daily("*", days.map(String.init).joined(separator: ","))
        case .monthly:
            return (1...31).contains(rule.dayOfMonth) ? daily("\(rule.dayOfMonth)", "*") : refuse("날짜를 골라 주세요")
        case .once:
            guard let date = rule.date, let day = ScheduleWallClock.day(date.year ?? 0, date.month ?? 0, date.day ?? 0)
            else { return refuse("날짜를 골라 주세요") }
            guard let time = rule.time, (0..<1440).contains(time) else { return refuse("시각을 정해 주세요") }
            return .success(.once(ScheduleWallClock(zone: zone).instants(day * 1440 + time)[0]))
        case .every:
            guard rule.interval >= 1 else { return refuse("간격을 1 이상으로 정해 주세요") }
            if rule.unit == .days {
                return rule.interval <= 15 ? daily("*/\(rule.interval)", "*") : refuse("날 간격은 1일부터 15일까지 고를 수 있어요")
            }
            return every(rule)
        case .cron:
            do { _ = try ScheduleCron(rule.cron) } catch .invalid { return refuse("형식을 확인해 주세요. 다섯 칸이어야 해요") } catch {}
            return .success(.cron(rule.cron))
        }
    }

    private static func every(_ rule: ScheduleRuleDraft) -> Result<Plan, Refusal> {
        func refuse(_ reason: String) -> Result<Plan, Refusal> { .failure(Refusal(reason: reason)) }
        let step = rule.interval, hours = rule.unit == .hours
        guard let window = rule.window else {
            // 한 해보다 긴 간격은 잘못 적은 것으로 본다.
            return step <= 525_600 / (hours ? 60 : 1) ? .success(.interval(minutes: hours ? step * 60 : step)) : refuse("간격이 너무 길어요")
        }
        guard (0...23).contains(window.from), (0...23).contains(window.to), window.from <= window.to
        else { return refuse("끝 시각을 시작 시각보다 늦게 골라 주세요") }
        // croniter에서 `9-9`는 하루 전체를 뜻하므로 하나만 적는다.
        let one = window.from == window.to
        let span = one ? "\(window.from)" : "\(window.from)-\(window.to)"
        if hours {
            guard step <= 23 else { return refuse("시간대를 정하면 23시간까지 고를 수 있어요") }
            return .success(.cron("0 \(one ? span : "\(span)/\(step)") * * *"))
        }
        guard step <= 60, 60 % step == 0 else { return refuse("시간대를 정하면 10분, 15분, 30분처럼 60을 나누는 간격만 돼요") }
        return .success(.cron("*/\(step) \(span) * * *"))
    }

    // MARK: 되돌리기

    /// 저장된 예약의 일정을 창의 값으로 되돌린다. 알아보지 못하면 cron 직접 쓰기로 둔다.
    static func draft(of job: ScheduleJob) -> ScheduleRuleDraft {
        let timing = job.timing
        var rule: ScheduleRuleDraft
        switch timing.kind {
        case .cron: rule = draft(cron: timing.expr ?? timing.display)
        case .interval: rule = timing.minutes.flatMap(draft(minutes:)) ?? .init(kind: .cron, cron: timing.display)
        case .once:
            let zone = job.timezone.flatMap(TimeZone.init(identifier:)) ?? .current
            rule = timing.runAt.map { draft(once: $0, zone: zone) } ?? .init(kind: .cron, cron: timing.display)
        case .other: rule = .init(kind: .cron, cron: timing.display)
        }
        rule.timeZone = job.timezone
        return rule
    }

    /// Hermes 견본의 일정 문자열을 창의 값으로 되돌린다.
    static func draft(schedule: String, timeZone: String?) -> ScheduleRuleDraft? {
        let text = schedule.trimmingCharacters(in: .whitespacesAndNewlines)
        let zone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        guard var rule = duration(text) ?? moment(text, zone: zone) ?? readableCron(text) else { return nil }
        rule.timeZone = timeZone
        return rule
    }

    private static func readableCron(_ text: String) -> ScheduleRuleDraft? {
        do { _ = try ScheduleCron(text) } catch .invalid { return nil } catch {}
        return draft(cron: text)
    }

    private static func draft(minutes: Int) -> ScheduleRuleDraft? {
        guard minutes > 0 else { return nil }
        return minutes % 60 == 0
            ? .init(kind: .every, interval: minutes / 60, unit: .hours) : .init(kind: .every, interval: minutes, unit: .minutes)
    }

    private static func draft(once date: Date, zone: TimeZone) -> ScheduleRuleDraft {
        let minute = ScheduleWallClock(zone: zone).minute(of: date)
        let days = ScheduleWallClock.floorDiv(minute, 1440)
        let day = ScheduleWallClock.civil(days)
        return .init(kind: .once, time: minute - days * 1440, date: DateComponents(year: day.year, month: day.month, day: day.day))
    }

    /// 같은 뜻인 식만 바꾸고 나머지는 한 글자도 건드리지 않는다.
    private static func draft(cron expression: String) -> ScheduleRuleDraft {
        let direct = ScheduleRuleDraft(kind: .cron, cron: expression)
        guard let cron = try? ScheduleCron(expression) else { return direct }
        let field = ScheduleCron.fields(expression)
        guard field[3] == "*" else { return direct }
        if let minute = Int(field[0]), let hour = Int(field[1]) {
            let time = hour * 60 + minute
            if field[2] == "*" {
                let days = Set((0...6).filter { cron.weekdays >> UInt64($0) & 1 == 1 })
                if days.count == 7 { return .init(kind: .daily, time: time) }
                return days == Set(1...5) ? .init(kind: .weekdays, time: time) : .init(kind: .weekly, time: time, weekdays: days)
            }
            guard field[4] == "*" else { return direct }
            if let day = Int(field[2]) { return .init(kind: .monthly, time: time, dayOfMonth: day) }
            if field[2].hasPrefix("*/"), let step = Int(field[2].dropFirst(2)), step <= 15 {
                return .init(kind: .every, time: time, interval: step, unit: .days)
            }
            return direct
        }
        guard field[2] == "*", field[4] == "*" else { return direct }
        return windowed(minute: field[0], hour: field[1]) ?? direct
    }

    /// `0 9-21/3`과 `*/30 9-18`.
    private static func windowed(minute: String, hour: String) -> ScheduleRuleDraft? {
        guard !hour.contains(",") else { return nil }
        let halves = hour.split(separator: "/")
        let bounds = halves[0].split(separator: "-").compactMap { Int($0) }
        let window: ScheduleRuleDraft.Window
        if halves[0] == "*" {
            window = .init(from: 0, to: 23)
        } else if bounds.count == 2, bounds[0] < bounds[1] {
            window = .init(from: bounds[0], to: bounds[1])
        } else if bounds.count == 1, halves.count == 1 {
            window = .init(from: bounds[0], to: bounds[0])
        } else {
            return nil
        }
        if Int(minute) == 0 {
            let step = halves.count == 2 ? Int(halves[1]) ?? 0 : 1
            return (1...23).contains(step) ? .init(kind: .every, interval: step, unit: .hours, window: window) : nil
        }
        guard halves.count == 1, let step = minute == "*" ? 1 : minute.hasPrefix("*/") ? Int(minute.dropFirst(2)) : nil,
              step <= 60, 60 % step == 0
        else { return nil }
        return .init(kind: .every, interval: step, unit: .minutes, window: window)
    }

    /// `every 30m`, `2h`. Hermes에서 앞말 없는 길이도 되풀이하는 간격이다.
    private static func duration(_ text: String) -> ScheduleRuleDraft? {
        let pattern = #/(?:every\s+)?(\d{1,6})\s*(m|min|mins|minute|minutes|h|hr|hrs|hour|hours|d|day|days)/#.ignoresCase()
        guard let match = text.wholeMatch(of: pattern), let count = Int(match.1) else { return nil }
        let unit = match.2.lowercased()
        return draft(minutes: count * (unit.hasPrefix("m") ? 1 : unit.hasPrefix("h") ? 60 : 1440))
    }

    private static func moment(_ text: String, zone: TimeZone) -> ScheduleRuleDraft? {
        let pattern = #/(\d{4})-(\d\d)-(\d\d)[T ](\d\d):(\d\d)(?::(\d\d)(?:\.\d+)?)?(Z|[+-]\d\d:?\d\d)?/#
        guard let match = text.wholeMatch(of: pattern), let hour = Int(match.4), let minute = Int(match.5), hour < 24, minute < 60,
              let day = ScheduleWallClock.day(Int(match.1) ?? 0, Int(match.2) ?? 0, Int(match.3) ?? 0)
        else { return nil }
        let wall = day * 1440 + hour * 60 + minute
        guard let offset = match.7 else {
            return .init(kind: .once, time: hour * 60 + minute,
                         date: DateComponents(year: Int(match.1), month: Int(match.2), day: Int(match.3)))
        }
        let digits = offset.filter(\.isNumber)
        let shift = offset == "Z" ? 0 : ((Int(digits.prefix(2)) ?? 0) * 60 + (Int(digits.suffix(2)) ?? 0)) * (offset.hasPrefix("-") ? -1 : 1)
        return draft(once: Date(timeIntervalSince1970: Double((wall - shift) * 60)), zone: zone)
    }

    // MARK: 화면의 말

    /// `평일 오후 2:00`, 시간대가 이 Mac과 다르면 `, 뉴욕 시각`을 붙인다.
    static func words(_ rule: ScheduleRuleDraft, local: TimeZone = .current) -> String {
        guard let kind = rule.kind else { return "" }
        let clock = rule.time.map { ScheduleText.koreanClock(minutes: $0) }
        var parts: [String]
        switch kind {
        case .once:
            let day = rule.date.map { "\($0.month ?? 0)월 \($0.day ?? 0)일" }
            parts = [day, clock, "한 번"].compactMap(\.self)
        case .every where rule.unit != .days:
            parts = [rhythm(rule), rule.window.map { "(\($0.from)시~\($0.to)시)" }].compactMap(\.self)
        case .cron:
            parts = [rhythm(rule), rule.cron]
        default:
            parts = [rhythm(rule), clock].compactMap(\.self)
        }
        // 흐른 시간으로 세는 간격에는 시간대가 뜻이 없다.
        let hasClock = kind != .every || rule.unit == .days || rule.window != nil
        if hasClock, let zone = rule.timeZone, zone != local.identifier { parts[parts.count - 1] += ", \(zoneName(zone)) 시각" }
        return parts.joined(separator: " ")
    }

    /// 목록에 쓰는 짧은 말: `매일`, `평일`, `매주 월`, `3시간마다`.
    static func rhythm(_ rule: ScheduleRuleDraft) -> String {
        switch rule.kind {
        case nil: return ""
        case .once: return "한 번"
        case .daily: return "매일"
        case .weekdays: return "평일"
        case .weekly:
            // 월요일부터 적는다.
            let days = [1, 2, 3, 4, 5, 6, 0].filter(rule.weekdays.contains).map { ScheduleText.dayNames[$0] }
            return days.isEmpty ? "매주" : "매주 " + days.joined(separator: "·")
        case .monthly: return "매월 \(rule.dayOfMonth)일"
        case .every:
            let unit = switch rule.unit { case .minutes: "분"; case .hours: "시간"; case .days: "일" }
            return "\(rule.interval)\(unit)마다"
        case .cron: return "직접 쓴 일정"
        }
    }

    /// 요일 점(일요일 0). 매일·평일·매주가 아니면 `nil`.
    static func weekdays(_ rule: ScheduleRuleDraft) -> Set<Int>? {
        switch rule.kind {
        case .daily: Set(0...6)
        case .weekdays: Set(1...5)
        case .weekly: rule.weekdays
        default: nil
        }
    }

    /// 하루에 여러 번 도는가.
    static func repeatsWithinDay(_ rule: ScheduleRuleDraft) -> Bool {
        switch plan(rule, zone: .gmt) {
        case .success(.interval(let minutes)): minutes < 1440
        case .success(.cron(let expression)): (try? ScheduleCron(expression)).map { $0.timesPerDay > 1 } ?? false
        default: false
        }
    }

    /// 시간대의 한국어 이름: `한국`, `뉴욕`. 모르는 곳은 IANA 이름의 도시.
    static func zoneName(_ identifier: String) -> String {
        zoneNames[identifier] ?? identifier.split(separator: "/").last.map { String($0.replacing("_", with: " ")) } ?? identifier
    }

    private static let zoneNames = [
        "Asia/Seoul": "한국", "Asia/Tokyo": "도쿄", "Asia/Shanghai": "상하이", "Asia/Hong_Kong": "홍콩", "Asia/Taipei": "타이베이",
        "Asia/Singapore": "싱가포르", "Asia/Bangkok": "방콕", "Asia/Ho_Chi_Minh": "호찌민", "Asia/Dubai": "두바이",
        "Australia/Sydney": "시드니", "Europe/London": "런던", "Europe/Paris": "파리", "Europe/Berlin": "베를린",
        "America/New_York": "뉴욕", "America/Chicago": "시카고", "America/Denver": "덴버", "America/Los_Angeles": "로스앤젤레스",
        "Pacific/Honolulu": "호놀룰루", "UTC": "세계 표준", "GMT": "세계 표준",
    ]
}
