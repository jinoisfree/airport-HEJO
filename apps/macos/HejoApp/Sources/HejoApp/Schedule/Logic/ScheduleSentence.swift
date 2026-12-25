// `평일 아침 9시에 일정을 정리해 줘`에서 일정을 읽는다. 말을 자르는 일은 `SchedulePhraseReader`가 하고, 여기서는 무엇을 일정으로 볼지 정한다.
import Foundation

struct ScheduleSentence: Equatable {
    /// 읽은 일정을 `base`에 덧쓴 값.
    var rule: ScheduleRuleDraft
    /// 일정을 뺀 할 일.
    var rest: String
    /// 일정을 하나라도 읽었다.
    var found = false
    /// 두 가지로 읽히거나 나타낼 수 없다. 추측하지 않고 고르게 한다. 이때 `rule`은 `base` 그대로다.
    var ambiguous = false

    static func read(_ text: String, base: ScheduleRuleDraft, now: Date, zone: TimeZone = .current) -> ScheduleSentence {
        let clock = ScheduleWallClock(zone: ScheduleRule.zone(of: base, fallback: zone) ?? zone)
        let minute = clock.minute(of: now)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // 일정이 있는 첫 줄만 본다. 다음 줄의 시각은 할 일이다.
        for index in lines.indices {
            let line = Array(lines[index])
            let phrases = SchedulePhraseReader.phrases(in: line, today: ScheduleWallClock.floorDiv(minute, 1440))
            switch choose(phrases) {
            case .nothing:
                continue
            case .unclear:
                return ScheduleSentence(rule: base, rest: text, ambiguous: true)
            case .schedule(let whole, let used):
                guard let rule = rule(whole, base: base, now: minute) else { return ScheduleSentence(rule: base, rest: text, ambiguous: true) }
                lines[index] = removing(used, from: line)
                if lines[index].isEmpty { lines.remove(at: index) }
                return ScheduleSentence(rule: rule, rest: lines.joined(separator: "\n"), found: true)
            }
        }
        return ScheduleSentence(rule: base, rest: text)
    }

    /// 할 일에서 지은 짧은 이름(18자까지).
    static func title(_ ask: String) -> String {
        let line = ask.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init) ?? ""
        var title = line
            .replacing(#/이라고\s*알려\s*(줘|주세요)[.!?]?\s*$/#, with: "")
            .replacing(#/(으)?라고\s*알려\s*(줘|주세요)[.!?]?\s*$/#, with: "기")
            .replacing(#/(정리|요약|추천|확인|작성)?\s*(해|알려|골라|써|만들어|보여)\s*(줘|주세요|줄래)[.!?]?\s*$/#) { String($0.1 ?? "") }
            .trimmingCharacters(in: .whitespaces)
        // `영어 단어를`에 남은 조사만 뗀다. `가을`의 `을`은 받침이 맞지 않아 남는다.
        if let last = title.last, last == "을" || last == "를", let before = title.dropLast().last, endsWithConsonant(before) == (last == "을") {
            title.removeLast()
        }
        if title.isEmpty { title = line }
        return title.count > 18 ? title.prefix(17) + "…" : title
    }

    private static func endsWithConsonant(_ character: Character) -> Bool? {
        guard let code = character.unicodeScalars.first?.value, (0xAC00...0xD7A3).contains(code) else { return nil }
        return (code - 0xAC00) % 28 != 0
    }

    // MARK: 무엇이 일정인가

    private enum Choice {
        case nothing, unclear
        case schedule(SchedulePhrase, used: [Range<Int>])
    }

    private static func choose(_ phrases: [SchedulePhrase]) -> Choice {
        var whole: SchedulePhrase?, used: [Range<Int>] = [], windows: [SchedulePhrase] = []
        for (index, phrase) in phrases.enumerated() {
            // `내일부터 매일`, `12월 31일까지 매일`은 시작과 끝을 정하는 말이라 나타낼 수 없다.
            if index > 0, phrases[index - 1].bounds(phrase) { return .unclear }
            if phrase.isWindowOnly {
                windows.append(phrase)
                continue
            }
            // 시각까지 읽은 뒤의 날은 할 일의 말이다: `매일 21시에 내일 일정을 알려 줘`.
            let settled = whole.map { $0.hasTime && ($0.day != nil || $0.every != nil || !phrase.isRepeat) } ?? false
            if settled, !phrase.hasTime { continue }
            switch phrase.reading {
            case .task: continue
            case .unclear: return .unclear
            case .schedule:
                guard let merged = whole.map({ $0.merging(phrase) }) ?? phrase else { return .unclear }
                whole = merged
                used.append(phrase.range)
            }
        }
        guard var whole else { return .nothing }
        // 떨어져 적은 `9시부터 18시까지`는 간격 예약의 시간대다.
        if let window = windows.first, whole.clock == nil, whole.window == nil {
            guard windows.count == 1, whole.every != nil, let merged = whole.merging(window) else { return .unclear }
            whole = merged
            used.append(window.range)
        }
        return .schedule(whole, used: used.sorted { $0.lowerBound < $1.lowerBound })
    }

    /// 일정과 그 조사를 빼고 앞뒤를 한 칸으로 잇는다.
    private static func removing(_ ranges: [Range<Int>], from line: [Character]) -> String {
        var line = line
        for range in ranges.reversed() {
            var head = line[..<range.lowerBound], tail = line[range.upperBound...]
            while head.last?.isWhitespace == true { head.removeLast() }
            while let first = tail.first, first.isWhitespace || first == "," { tail.removeFirst() }
            line = Array(head) + (head.isEmpty || tail.isEmpty || ".!?".contains(tail[tail.startIndex]) ? [] : [" "]) + tail
        }
        return String(line)
    }

    // MARK: 일정 만들기

    /// 하나로 정해지지 않으면 `nil`.
    private static func rule(_ phrase: SchedulePhrase, base: ScheduleRuleDraft, now: Int) -> ScheduleRuleDraft? {
        var rule = base
        if let every = phrase.every {
            rule.kind = .every
            rule.interval = every.count
            rule.unit = every.unit
            if every.unit == .days {
                guard phrase.day == nil, phrase.window == nil else { return nil }
                if let clock = phrase.clock {
                    guard let time = clock.single, time < 1440 else { return nil }
                    rule.time = time
                }
            } else {
                guard phrase.day == nil || phrase.day == .daily, phrase.clock == nil else { return nil }
                rule.window = nil
                if let window = phrase.window {
                    guard let hours = window.hours else { return nil }
                    rule.window = hours
                }
            }
            // 창의 일정으로 나타낼 수 없는 간격은 고르게 한다.
            var whole = rule
            whole.time = rule.time ?? 0
            if case .failure = ScheduleRule.plan(whole, zone: .gmt) { return nil }
            return rule
        }
        guard phrase.window == nil else { return nil }
        let today = ScheduleWallClock.floorDiv(now, 1440)

        if let delay = phrase.delay {
            guard phrase.day == nil, phrase.clock == nil else { return nil }
            let at = now + delay, day = ScheduleWallClock.floorDiv(at, 1440)
            return once(day, time: at - day * 1440, base: rule)
        }
        var time: Int?
        if let clock = phrase.clock {
            var readings = clock.readings
            // `오늘 9시`가 하나만 남아 있으면 그때다.
            if phrase.day == .today, readings.count > 1 { readings = readings.filter { today * 1440 + $0 > now } }
            guard readings.count == 1 else { return nil }
            // `자정`이 그날의 시작인지 끝인지는 매일과 오늘만 분명하다.
            if clock.isMidnight, let day = phrase.day, day != .daily, day != .today { return nil }
            time = readings[0]
        }
        // `밤 12시`는 그날이 끝나는 때다.
        let late = (time ?? 0) >= 1440
        if let time { rule.time = time % 1440 }
        switch phrase.day {
        case nil:
            if phrase.isRepeat { rule.kind = .daily }
        case .daily:
            rule.kind = .daily
        case .weekdays:
            rule.kind = late ? .weekly : .weekdays
            if late { rule.weekdays = [2, 3, 4, 5, 6] }
        case .weekly(let days):
            rule.kind = .weekly
            rule.weekdays = late ? Set(days.map { ($0 + 1) % 7 }) : days
        case .monthly(let day):
            guard !late else { return nil }
            rule.kind = .monthly
            rule.dayOfMonth = day
        case .today:
            return once(today + (late ? 1 : 0), time: nil, base: rule)
        case .date(let day):
            return once(day + (late ? 1 : 0), time: nil, base: rule)
        case .vague, .past:
            return nil
        }
        return rule
    }

    private static func once(_ day: Int, time: Int?, base: ScheduleRuleDraft) -> ScheduleRuleDraft {
        let date = ScheduleWallClock.civil(day)
        var rule = base
        rule.kind = .once
        rule.date = DateComponents(year: date.year, month: date.month, day: date.day)
        if let time { rule.time = time }
        return rule
    }
}
