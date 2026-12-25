// 한 줄에서 때를 나타내는 말을 찾는다. 이어서 적은 말(`매주 월요일 오후 3시 반에`)이 한 묶음(`SchedulePhrase`)이다.
import Foundation

/// 사람이 말한 시각. 오전·오후를 말하지 않으면 두 가지로 읽힌다.
struct ScheduleSpokenClock: Equatable {
    var period: String?
    var hour: Int
    var minute = 0
    /// `07:30`처럼 24시간으로 적었다.
    var exact = false
    var isMidnight = false

    /// 그날 0시부터 센 분. 1440 이상은 그날이 끝난 뒤다. 말이 되지 않으면 비어 있다.
    var readings: [Int] {
        if isMidnight { return [1440] }
        guard minute < 60, hour < 24 || (hour == 24 && minute == 0) else { return [] }
        func pick(_ morning: ClosedRange<Int>?, _ afternoon: ClosedRange<Int>?) -> [Int] {
            if let morning, morning.contains(hour) { return [hour * 60 + minute] }
            if let afternoon, afternoon.contains(hour) { return [(hour + 12) * 60 + minute] }
            // `저녁 19시`
            if let afternoon, hour > 12, afternoon.contains(hour - 12) { return [hour * 60 + minute] }
            return []
        }
        switch period {
        case nil:
            if exact || hour == 0 || hour > 12 { return [hour * 60 + minute] }
            return hour == 12 ? [720 + minute, 1440 + minute] : [hour * 60 + minute, (hour + 12) * 60 + minute]
        case "오전": return hour == 12 ? [minute] : pick(0...11, nil)
        case "오후": return hour == 12 ? [720 + minute] : pick(nil, 1...11)
        case "새벽": return hour == 12 ? [minute] : pick(1...6, nil)
        case "아침": return pick(4...11, nil)
        case "점심": return pick(11...12, 1...3)
        case "낮": return pick(10...12, 1...5)
        case "저녁": return pick(nil, 5...11)
        // `밤 1시`는 어느 날의 밤인지 알 수 없다.
        case "밤": return hour == 12 || hour == 24 ? [1440 + minute] : pick(nil, 6...11)
        default: return []
        }
    }

    var single: Int? { readings.count == 1 ? readings[0] : nil }
}

struct SchedulePhrase {
    enum Day: Equatable {
        case daily, weekdays
        /// 비어 있으면 요일을 말하지 않았다.
        case weekly(Set<Int>)
        case monthly(Int)
        case today
        /// 1970-01-01부터 센 날.
        case date(Int)
        /// 날은 말했지만 어느 날인지 정해지지 않는다: `25일`, `주말`, `월수금`.
        case vague
        /// `어제`, `지난주 금요일`. 일정일 수 없다.
        case past
    }

    enum Ending {
        /// `에`로 끝나거나 문장이 끝났다.
        case closed
        /// 다른 말이 이어진다.
        case open
        /// 띄어 쓰지 않고 다른 글자가 붙었다.
        case attached
        /// `까지`, `부터`, `전에`.
        case limit
    }

    enum Reading { case task, unclear, schedule }

    var range: Range<Int>
    var day: Day?
    var every: (count: Int, unit: ScheduleRuleDraft.Unit)?
    var window: ScheduleSpokenWindow?
    var clock: ScheduleSpokenClock?
    /// `30분 뒤`의 분.
    var delay: Int?
    /// `일주일 뒤`처럼 날로 센 뒤.
    var countsDays = false
    /// `9시마다`, `평일마다`.
    var marked = false
    /// 읽었지만 이 창의 일정으로 나타낼 수 없다: `격주`, `매년`.
    var isUnclear = false
    var ending = Ending.open
    /// 다음 말이 이 때를 꾸밈말로 만든다: `3시에 있는 회의`.
    var describesNoun = false
    /// 앞에 기준이 되는 말이 있다: `회의 끝나고 30분 뒤`.
    var hangsOnContext = false
    var startsLine = false
    /// `알려 줘`처럼 바로 시키는 말이 이어진다.
    var leadsToRequest = false

    var hasTime: Bool { clock != nil || every != nil || window != nil || delay != nil }
    var isWindowOnly: Bool { window != nil && day == nil && every == nil && clock == nil && !isUnclear }

    var isRepeat: Bool {
        if every != nil || marked { return true }
        switch day {
        case .daily, .weekly, .monthly: return true
        // `평일 저녁 메뉴`는 일정이 아니다.
        case .weekdays: return clock != nil || ending == .closed
        default: return false
        }
    }

    /// 일정인가, 할 일 안의 말인가, 고르게 해야 하는가.
    var reading: Reading {
        if day == .past { return .task }
        if ending == .attached { return hasTime && (isRepeat || day != nil) ? .unclear : .task }
        if isUnclear { return .unclear }
        if ending == .limit { return (clock != nil && (isRepeat || day != nil)) || every != nil ? .unclear : .task }
        if isRepeat { return describesNoun ? .unclear : .schedule }
        if delay != nil || countsDays {
            if ending == .closed || (delay != nil && leadsToRequest) { return hangsOnContext || describesNoun ? .unclear : .schedule }
            return startsLine || clock != nil ? .unclear : .task
        }
        guard clock != nil else { return .task }
        if ending == .closed { return describesNoun ? .unclear : .schedule }
        return day == nil ? .task : .unclear
    }

    /// `내일부터`처럼 바로 뒤의 되풀이에 시작이나 끝을 정하는가. 사이에는 조사와 띄어쓰기만 있다.
    func bounds(_ next: SchedulePhrase) -> Bool {
        day != nil && day != .past && !hasTime && ending == .limit && next.isRepeat && next.range.lowerBound - range.upperBound <= 4
    }

    /// 떨어져 적은 두 묶음을 합친다. 같은 것을 두 번 말했으면 `nil`.
    func merging(_ other: SchedulePhrase) -> SchedulePhrase? {
        guard day == nil || other.day == nil, every == nil || other.every == nil, window == nil || other.window == nil,
              clock == nil || other.clock == nil, delay == nil || other.delay == nil
        else { return nil }
        var merged = self
        merged.day = day ?? other.day
        merged.every = every ?? other.every
        merged.window = window ?? other.window
        merged.clock = clock ?? other.clock
        merged.delay = delay ?? other.delay
        merged.marked = marked || other.marked
        return merged
    }
}

struct ScheduleSpokenWindow {
    let from: ScheduleSpokenClock
    let to: ScheduleSpokenClock

    /// 하나로 읽히는 시간대. 분까지 말했거나 두 가지로 읽히면 `nil`.
    var hours: ScheduleRuleDraft.Window? {
        guard from.minute == 0, to.minute == 0 else { return nil }
        // `9~18시`처럼 끝이 24시간으로 적혔으면 시작도 그렇게 읽는다.
        let starts = to.period == nil && to.hour > 12 && from.hour < to.hour ? [from.hour * 60] : from.readings
        // `오전 9시부터 11시까지`의 11시는 오전이다.
        var spoken = to
        if to.period == nil, to.hour <= 12 { spoken.period = from.period }
        for end in [spoken, to] {
            let pairs = starts.flatMap { start in end.readings.filter { $0 > start && $0 < 1440 }.map { (start, $0) } }
            if pairs.count == 1 { return .init(from: pairs[0].0 / 60, to: pairs[0].1 / 60) }
            if pairs.count > 1 { return nil }
        }
        return nil
    }
}

struct SchedulePhraseReader {
    private let text: [Character]
    private let today: Int
    private var index = 0

    static func phrases(in line: [Character], today: Int) -> [SchedulePhrase] {
        var reader = SchedulePhraseReader(text: line, today: today)
        var phrases: [SchedulePhrase] = []
        while reader.index < line.count {
            // 낱말의 처음에서만 읽는다. `판매일`의 `매일`은 때가 아니다.
            if reader.index == 0 || !Self.isWord(line[reader.index - 1]), let phrase = reader.phrase() {
                phrases.append(phrase)
                reader.index = max(reader.index, phrase.range.upperBound)
            } else {
                reader.index += 1
            }
        }
        return phrases
    }

    private init(text: [Character], today: Int) {
        self.text = text
        self.today = today
    }

    // MARK: 묶음

    private enum Piece {
        case day(SchedulePhrase.Day, marked: Bool = false)
        case every(Int, ScheduleRuleDraft.Unit)
        case window(ScheduleSpokenWindow)
        case clock(ScheduleSpokenClock, marked: Bool)
        case delay(Int)
        case daysLater(Int)
        case unclear
    }

    private mutating func phrase() -> SchedulePhrase? {
        let start = index
        var phrase = SchedulePhrase(range: start..<start), closed = false
        while true {
            let before = index
            if !phrase.range.isEmpty { skipSeparators() }
            guard let piece = piece(), add(piece, to: &phrase) else {
                index = before
                break
            }
            closed = takeParticle()
            phrase.range = start..<index
            // `오전 9시에` 뒤의 말은 새로 읽는다.
            if closed, phrase.clock != nil { break }
        }
        guard !phrase.range.isEmpty else { return nil }
        // `오전 9시와 오후 6시에`는 시각이 둘이다.
        let isPair = phrase.clock != nil && !closed && anotherClockFollows()
        if isPair { phrase.isUnclear = true }
        phrase.ending = closed ? .closed : isPair ? .open : ending()
        phrase.startsLine = text[..<start].allSatisfy(\.isWhitespace)
        phrase.hangsOnContext = hangsOnContext(start)
        let next = words(after: phrase.range.upperBound)
        phrase.describesNoun = Self.describesNoun(next)
        phrase.leadsToRequest = ["알려", "다시", "깨워", "말해"].contains { next.first?.hasPrefix($0) == true }
        return phrase
    }

    /// 묶음에 넣지 못하는 말이면 거짓이다. 그 말은 새 묶음으로 읽는다.
    private func add(_ piece: Piece, to phrase: inout SchedulePhrase) -> Bool {
        switch piece {
        case .day(let day, let marked):
            if let first = phrase.day {
                // `매일 오늘 일정을`의 `오늘`은 할 일의 말이다.
                if phrase.isRepeat || first == .weekdays { return false }
                if first != .past { phrase.isUnclear = true }
                return true
            }
            if phrase.every != nil || phrase.clock != nil { return false }
            phrase.day = day
            phrase.marked = marked
        case .every(let count, let unit):
            if phrase.every != nil { phrase.isUnclear = true }
            phrase.every = (count, unit)
        case .window(let window):
            if phrase.window != nil || phrase.clock != nil { phrase.isUnclear = true }
            phrase.window = window
        case .clock(let clock, let marked):
            if phrase.clock != nil || phrase.window != nil { phrase.isUnclear = true }
            phrase.clock = clock
            phrase.marked = phrase.marked || marked
            // `월요일 오전 9시마다`는 매주 그 요일이다.
            if marked, case .date = phrase.day { phrase.isUnclear = true }
        case .delay(let minutes):
            if !phrase.range.isEmpty { return false }
            phrase.delay = minutes
        case .daysLater(let days):
            if !phrase.range.isEmpty { return false }
            phrase.day = .date(today + days)
            phrase.countsDays = true
        case .unclear:
            phrase.isUnclear = true
        }
        return true
    }

    private mutating func piece() -> Piece? {
        unclear() ?? every() ?? later() ?? day() ?? window() ?? clock().map { .clock($0.clock, marked: $0.marked) }
    }

    private mutating func takeParticle() -> Bool {
        attempt { reader in
            guard reader.take(["에는", "에도", "에만", "에", "으로", "로"]) != nil, !reader.isInWord else { return nil }
            return true
        } ?? false
    }

    private mutating func anotherClockFollows() -> Bool {
        attempt { reader in
            reader.skipSpaces()
            guard reader.take(["와", "과", "이랑", "랑", "하고", "및", "·", "/"]) != nil else { return nil }
            reader.skipSpaces()
            return reader.clock() == nil ? nil : true
        } ?? false
    }

    private mutating func ending() -> SchedulePhrase.Ending {
        let isLimit: Bool? = attempt { reader in
            reader.skipSpaces()
            guard reader.take(["까지", "부터", "이후", "이전", "전에", "후에", "안에", "넘어서"]) != nil else { return nil }
            _ = reader.take(["에는", "에", "는"])
            return reader.isInWord ? nil : true
        }
        if isLimit == true { return .limit }
        guard index < text.count, !".,!?…:;)".contains(text[index]) else { return .closed }
        if text[index].isWhitespace { return text[index...].allSatisfy(\.isWhitespace) ? .closed : .open }
        return .attached
    }

    // MARK: 앞뒤의 말

    private func words(after end: Int) -> [String] {
        text[end...].prefix(40).split { !Self.isWord($0) }.prefix(2).map { String($0) }
    }

    /// 바로 다음 말이 이름을 꾸미는 꼴인가: `3시에 있는 회의`, `매일 하는 운동`.
    private static func describesNoun(_ next: [String]) -> Bool {
        guard let word = next.first else { return false }
        let following = next.count > 1 ? next[1] : ""
        // `한 일`, `할 일`, `한 번`은 할 일의 말이다.
        if word == "한" || word == "할" {
            return !["일", "번", "시간", "개", "줄", "장", "가지", "문장", "달", "주", "명", "편", "마디", "수"].contains { following.hasPrefix($0) }
        }
        return ["온", "올", "볼", "갈", "쓸", "쓴", "먹을", "받은", "받을", "보낸", "만든", "잡힌", "잡은", "예정된", "시작된"].contains(word)
            || ["하는", "있는", "열리는", "되는", "오는", "가는", "보는", "쓰는", "먹는", "받는", "하던", "했던", "있던", "있을", "열릴", "예정인"]
                .contains { word.hasSuffix($0) }
    }

    /// `회의 끝나고 30분 뒤`는 지금부터 센 것이 아니다. `날씨를 30분 뒤`는 지금부터다.
    private func hangsOnContext(_ start: Int) -> Bool {
        guard let last = text[..<start].last(where: { !$0.isWhitespace }) else { return false }
        return !".!?,을를은는도".contains(last)
    }

    // MARK: 말 한 조각

    private mutating func unclear() -> Piece? {
        attempt { reader in
            if reader.takeWord(["격주로", "격주", "격일로", "격일", "격월", "매년", "매해", "해마다", "분기마다", "매 분기", "매분기"]) { return .unclear }
            // `하루에 두 번`
            guard reader.take(["하루에", "하루", "일주일에", "한 주에", "한 달에"]) != nil else { return nil }
            reader.skipSpaces()
            guard let count = reader.count(), count > 1 else { return nil }
            reader.skipSpaces()
            guard reader.take(["번씩", "번"]) != nil else { return nil }
            return .unclear
        }
    }

    /// `3시간마다`, `매시간`, `6시간에 한 번씩`, `이틀에 한 번`, `하루 한 번`.
    private mutating func every() -> Piece? {
        attempt { reader in
            if reader.take(["매시간마다", "매시간", "매 시간마다", "매 시간"]) != nil { return .every(1, .hours) }
            if reader.take(["매분마다", "매분"]) != nil { return .every(1, .minutes) }
            var prefixed = false
            var found = reader.dayCount().map { (count: $0, unit: "일") }
            if found == nil, reader.take(["일주일"]) != nil { found = (1, "주일") }
            if found == nil {
                prefixed = reader.take(["매"]) != nil
                reader.skipSpaces()
                guard let count = reader.count() else { return nil }
                reader.skipSpaces()
                guard let unit = reader.take(["시간", "분", "일", "주일", "주", "개월", "달"]) else { return nil }
                found = (count, unit)
            }
            guard let found else { return nil }
            reader.skipSpaces()
            var times = 1
            if reader.take(["마다", "간격으로"]) == nil {
                let said: Int? = reader.attempt { reader in
                    if reader.take(["에"]) == nil, found.unit != "일" { return nil }
                    reader.skipSpaces()
                    guard let count = reader.count() else { return nil }
                    reader.skipSpaces()
                    return reader.take(["번씩", "번"]) == nil ? nil : count
                }
                guard said != nil || prefixed else { return nil }
                times = said ?? 1
            }
            guard times == 1 else { return .unclear }
            switch found.unit {
            case "시간": return .every(found.count, .hours)
            case "분": return .every(found.count, .minutes)
            case "일": return found.count == 1 ? .day(.daily, marked: true) : .every(found.count, .days)
            default: return .unclear
            }
        }
    }

    /// `30분 뒤`, `한 시간 반 뒤`, `3일 뒤`, `일주일 뒤`.
    private mutating func later() -> Piece? {
        attempt { reader in
            var minutes = 0, days = 0, months = false
            if let count = reader.dayCount() {
                days = count
            } else if reader.take(["일주일"]) != nil {
                days = 7
            } else {
                guard let count = reader.count() else { return nil }
                reader.skipSpaces()
                switch reader.take(["시간", "분", "일", "주일", "주", "개월", "달"]) {
                case "시간": minutes = count * 60 + reader.minutesAfterHours()
                case "분": minutes = count
                case "일": days = count
                case "주", "주일": days = count * 7
                case nil: return nil
                default: months = true
                }
            }
            reader.skipSpaces()
            guard reader.take(["뒤", "후", "있다가", "이따가"]) != nil else { return nil }
            guard !reader.isInWord || reader.next("에") else { return nil }
            if months { return .unclear }
            return minutes > 0 ? .delay(minutes) : days > 0 ? .daysLater(days) : nil
        }
    }

    private mutating func minutesAfterHours() -> Int {
        attempt { reader in
            reader.skipSpaces()
            if reader.take(["반"]) != nil { return reader.isInWord ? nil : 30 }
            guard let count = reader.count() ?? reader.tens() else { return nil }
            reader.skipSpaces()
            return reader.take(["분"]) == nil ? nil : count
        } ?? 0
    }

    private mutating func day() -> Piece? {
        repeatedDay() ?? date()
    }

    private mutating func repeatedDay() -> Piece? {
        attempt { reader in
            if reader.take(["매일마다", "매일", "날마다", "하루마다"]) != nil { return .day(.daily) }
            if reader.take(["매월", "매달", "매 월", "매 달", "다달이"]) != nil { return reader.monthDay() }
            if reader.takeWord(["매주말"]) { return .day(.weekly([0, 6])) }
            if reader.take(["매주", "매 주"]) != nil {
                return reader.attempt { reader in
                    reader.skipSpaces()
                    if reader.takeWord(["주말마다", "주말"]) { return .day(.weekly([0, 6])) }
                    if reader.takeWord(["평일마다", "평일"]) { return .day(.weekdays, marked: true) }
                    return reader.weekdayList(afterEvery: true).map { .day(.weekly($0)) }
                } ?? .day(.weekly([]))
            }
            if reader.take(["평일마다", "평일 마다", "주중마다"]) != nil { return .day(.weekdays, marked: true) }
            if reader.take(["평일", "주중"]) != nil { return .day(.weekdays) }
            if reader.take(["주말마다", "주말 마다"]) != nil { return .day(.weekly([0, 6])) }
            if reader.take(["주말"]) != nil { return .day(.vague) }
            guard let days = reader.weekdayList(afterEvery: false) else { return nil }
            let end = reader.index
            reader.skipSpaces()
            if reader.take(["마다"]) != nil { return .day(.weekly(days)) }
            reader.index = end
            // 오늘과 같은 요일은 오늘인지 다음 주인지 알 수 없다.
            guard days.count == 1, let day = days.first, day != ScheduleWallClock.weekday(reader.today) else { return .day(.vague) }
            return .day(.date(reader.upcoming(day)))
        }
    }

    /// `매월` 뒤의 날. 하나가 아니면 나타낼 수 없다.
    private mutating func monthDay() -> Piece {
        let day: Int? = attempt { reader in
            reader.skipSpaces()
            guard let day = reader.digits(2), reader.take(["일"]) != nil, !reader.next("간"), (1...31).contains(day) else { return nil }
            return day
        }
        guard let day else { return .unclear }
        let more: Bool? = attempt { reader in
            reader.skipSpaces()
            guard reader.take(["과", "하고", "이랑", "부터", "·", ",", "~", "-"]) != nil else { return nil }
            reader.skipSpaces()
            return reader.digits(2) != nil && reader.take(["일"]) != nil ? true : nil
        }
        return more == true ? .unclear : .day(.monthly(day))
    }

    private mutating func date() -> Piece? {
        attempt { reader in
            if reader.take(["어제", "그저께", "그제", "엊그제", "지난주", "지난 주", "지난달", "지난 달", "지난번", "지난", "작년", "아까"]) != nil {
                return .day(.past)
            }
            if reader.take(["오늘"]) != nil { return .day(.today) }
            if reader.take(["내일모레", "모레"]) != nil { return .day(.date(reader.today + 2)) }
            if reader.take(["내일"]) != nil { return .day(.date(reader.today + 1)) }
            if reader.take(["글피"]) != nil { return .day(.date(reader.today + 3)) }
            return reader.weekdayOfWeek() ?? reader.calendarDate()
        }
    }

    /// `이번 주 토요일`, `다음 주 월요일`, `오는 금요일`.
    private mutating func weekdayOfWeek() -> Piece? {
        attempt { reader in
            guard let lead = reader.take(["다다음 주", "다다음주", "다음 주", "다음주", "이번 주", "이번주", "오는", "이번", "다음"]) else { return nil }
            reader.skipSpaces()
            if ["이번 주", "이번주", "다음 주", "다음주", "이번", "다음"].contains(lead), reader.take(["주말", "말"]) != nil { return .day(.vague) }
            guard let day = reader.longWeekday() else { return nil }
            let monday = reader.today - (ScheduleWallClock.weekday(reader.today) + 6) % 7
            let inWeek = monday + (day + 6) % 7
            switch lead {
            case "이번 주", "이번주", "이번": return .day(.date(inWeek))
            case "다음 주", "다음주": return .day(.date(inWeek + 7))
            case "다다음 주", "다다음주": return .day(.date(inWeek + 14))
            case "오는": return .day(.date(reader.upcoming(day)))
            // `다음 금요일`은 이번 주인지 다음 주인지 갈린다.
            default: return .day(.vague)
            }
        }
    }

    /// `12월 31일`, `2027년 3월 2일`, `다음 달 5일`, `12/31`, `2027-03-02`, `25일`.
    private mutating func calendarDate() -> Piece? {
        attempt { reader in
            let now = ScheduleWallClock.civil(reader.today)
            var year: Int?, month: Int?, isNumeric = false
            if let lead = reader.take(["내년", "올해", "이번 달", "이번달", "다음 달", "다음달"]) {
                reader.skipSpaces()
                switch lead {
                case "내년": year = now.year + 1
                case "올해": year = now.year
                case "이번 달", "이번달": (year, month) = (now.year, now.month)
                default: (year, month) = now.month == 12 ? (now.year + 1, 1) : (now.year, now.month + 1)
                }
            } else {
                year = reader.attempt { reader in
                    guard let year = reader.digits(4), year > 1999, reader.take(["년", "-", "/"]) != nil else { return nil }
                    reader.skipSpaces()
                    return year
                }
            }
            if month == nil {
                month = reader.attempt { reader in
                    guard let month = reader.digits(2), let mark = reader.take(year == nil ? ["월", "/"] : ["월", "/", "-"]) else { return nil }
                    isNumeric = mark != "월"
                    reader.skipSpaces()
                    return month
                }
                if month == nil, year != nil { return nil }
            }
            guard let day = reader.digits(2), isNumeric || reader.take(["일"]) != nil else { return nil }
            guard !["간", "차", "짜", "치", "째", "/"].contains(where: reader.next) else { return nil }
            let weekday = reader.weekdayBesideDate()
            guard let month else { return (1...31).contains(day) ? .day(.vague) : nil }
            guard let date = year.map({ ScheduleWallClock.day($0, month, day) }) ?? reader.coming(month, day),
                  weekday == nil || weekday == ScheduleWallClock.weekday(date)
            else { return .day(.vague) }
            return .day(.date(date))
        }
    }

    /// 해를 말하지 않은 날. 지났으면 다가오는 해로 읽되, 너무 멀면 묻는다.
    private func coming(_ month: Int, _ day: Int) -> Int? {
        let year = ScheduleWallClock.civil(today).year
        guard let date = ScheduleWallClock.day(year, month, day) else { return nil }
        if date >= today { return date }
        return ScheduleWallClock.day(year + 1, month, day).flatMap { $0 - today <= 183 ? $0 : nil }
    }

    private func upcoming(_ weekday: Int) -> Int {
        today + ((weekday - ScheduleWallClock.weekday(today)) % 7 + 7) % 7
    }

    /// `12월 31일(목)`, `12월 31일 목요일`의 요일.
    private mutating func weekdayBesideDate() -> Int? {
        attempt { reader in
            guard reader.take(["("]) != nil, let name = reader.weekdayName(), reader.take([")"]) != nil else { return nil }
            return name.day
        } ?? attempt { reader in
            reader.skipSpaces()
            return reader.longWeekday()
        }
    }

    // MARK: 요일

    private static let dayLetters = ["일", "월", "화", "수", "목", "금", "토"]

    private mutating func weekdayName() -> (day: Int, long: Bool)? {
        attempt { reader in
            guard let letter = reader.take(Self.dayLetters), let day = Self.dayLetters.firstIndex(of: letter) else { return nil }
            return (day, reader.take(["요일"]) != nil)
        }
    }

    private mutating func longWeekday() -> Int? {
        attempt { reader in reader.weekdayName().flatMap { $0.long ? $0.day : nil } }
    }

    /// `월요일`, `월·수·금`, `화요일과 목요일`, `월수금`, `월요일부터 목요일까지`.
    private mutating func weekdayList(afterEvery: Bool) -> Set<Int>? {
        attempt { reader in
            guard let first = reader.weekdayName() else { return nil }
            var days: Set<Int> = [first.day], last = first, end = reader.index
            while true {
                let mark = reader.weekdayMark()
                guard let next = reader.weekdayName(), last.long ? next.long || mark == nil : true else { break }
                // 요일을 붙여 쓴 것은 `월수금`처럼 짧은 이름뿐이다.
                if mark == nil, last.long { break }
                if ["부터", "~", "-"].contains(mark ?? "") {
                    var day = last.day
                    while day != next.day {
                        day = (day + 1) % 7
                        days.insert(day)
                    }
                    _ = reader.take(["까지"])
                } else if !days.insert(next.day).inserted {
                    return nil
                }
                last = next
                end = reader.index
            }
            reader.index = end
            // `월`, `일` 한 글자는 다른 말의 처음일 수 있다.
            if last.long { return days }
            if reader.isInWord, !reader.next("마다") { return nil }
            if days.count > 1 { return days }
            guard afterEvery else { return nil }
            let followedByClock: Bool? = reader.attempt { reader in
                reader.skipSpaces()
                return reader.window() != nil || reader.clock() != nil ? true : nil
            }
            reader.index = end
            return followedByClock == true ? days : nil
        }
    }

    /// 요일과 요일 사이의 말. 붙여 썼으면 `nil`.
    private mutating func weekdayMark() -> String? {
        let start = index
        skipSpaces()
        if let mark = take(["부터", "까지", "이랑", "하고", "과", "와", "랑", "및", "·", ",", "/", "~", "-"]) {
            skipSpaces()
            return mark
        }
        return index > start ? " " : nil
    }

    // MARK: 시각

    private static let periods = ["오전", "오후", "새벽", "아침", "점심", "저녁", "낮", "밤"]

    /// `오전 9시부터 오후 9시까지`, `9~18시`.
    private mutating func window() -> Piece? {
        attempt { reader in
            var from = reader.clock()?.clock
            if from == nil {
                // `9~18시`의 앞 숫자.
                guard let hour = reader.digits(2) else { return nil }
                from = ScheduleSpokenClock(hour: hour)
            }
            reader.skipSpaces()
            guard let from, reader.take(["부터", "에서", "~", "-", "–"]) != nil else { return nil }
            reader.skipSpaces()
            guard let to = reader.clock()?.clock else { return nil }
            _ = reader.take(["까지", " 사이"])
            return .window(ScheduleSpokenWindow(from: from, to: to))
        }
    }

    private mutating func clock() -> (clock: ScheduleSpokenClock, marked: Bool)? {
        attempt { reader in
            let period = reader.take(Self.periods)
            if period != nil { reader.skipSeparators() }
            guard var clock = reader.bareClock() else { return nil }
            clock.period = clock.exact || clock.isMidnight ? nil : period
            // `오후 07:30`처럼 함께 적으면 말한 쪽을 따른다.
            if let period, clock.exact { (clock.period, clock.exact) = (period, false) }
            let end = reader.index
            reader.skipSpaces()
            if reader.take(["쯤", "경", "즈음", "정도"]) == nil { reader.index = end }
            let marked: Bool? = reader.attempt { reader in
                reader.skipSpaces()
                return reader.take(["마다"]) != nil && !reader.isInWord ? true : nil
            }
            return (clock, marked == true)
        }
    }

    private mutating func bareClock() -> ScheduleSpokenClock? {
        if take(["정오"]) != nil { return ScheduleSpokenClock(period: nil, hour: 12, exact: true) }
        if take(["자정"]) != nil { return ScheduleSpokenClock(hour: 0, isMidnight: true) }
        return colonClock() ?? attempt { reader in
            guard let hour = reader.count(), hour < 100 else { return nil }
            reader.skipSpaces()
            guard reader.take(["시"]) != nil, !reader.next("간") else { return nil }
            var clock = ScheduleSpokenClock(hour: hour)
            clock.minute = reader.minutesAfterHour()
            return clock
        }
    }

    /// `07:30`은 24시간으로 적은 것이고 `9:30`은 두 가지로 읽힌다.
    private mutating func colonClock() -> ScheduleSpokenClock? {
        attempt { reader in
            let start = reader.index
            guard let hour = reader.digits(2), hour <= 24, reader.take([":"]) != nil else { return nil }
            let middle = reader.index
            guard let minute = reader.digits(2), reader.index - middle == 2, minute < 60, !reader.next(":") else { return nil }
            return ScheduleSpokenClock(hour: hour, minute: minute, exact: reader.text[start] == "0")
        }
    }

    private mutating func minutesAfterHour() -> Int {
        attempt { reader in
            reader.skipSpaces()
            if reader.take(["정각"]) != nil { return 0 }
            if reader.take(["반"]) != nil {
                return !reader.isInWord || ["에", "부터", "까지", "쯤", "마다", "경", "으로"].contains(where: reader.next) ? 30 : nil
            }
            guard let minute = reader.digits(2) ?? reader.tens() else { return nil }
            reader.skipSpaces()
            guard reader.take(["분"]) != nil else { return nil }
            // `9시 30분마다`, `9시 30분 뒤`의 30분은 다른 말이다.
            let other: Bool? = reader.attempt { reader in
                reader.skipSpaces()
                return reader.take(["마다", "간", "뒤", "후", "동안", "짜리"]) == nil ? nil : true
            }
            return other == true ? nil : minute
        } ?? 0
    }

    // MARK: 수

    private static let nativeNumbers = [
        ("열한", 11), ("열두", 12), ("다섯", 5), ("여섯", 6), ("일곱", 7), ("여덟", 8), ("아홉", 9), ("한", 1), ("두", 2), ("세", 3), ("네", 4), ("열", 10),
    ]

    private mutating func count() -> Int? {
        if let number = digits(6) { return number }
        for (word, number) in Self.nativeNumbers where take([word]) != nil { return number }
        return nil
    }

    private mutating func dayCount() -> Int? {
        switch take(["하루", "이틀", "사흘", "나흘", "열흘"]) {
        case "하루": 1
        case "이틀": 2
        case "사흘": 3
        case "나흘": 4
        case "열흘": 10
        default: nil
        }
    }

    /// `삼십`, `십오`.
    private mutating func tens() -> Int? {
        attempt { reader in
            let digits = ["일", "이", "삼", "사", "오", "육", "칠", "팔", "구"]
            func value(_ word: String?) -> Int? { word.flatMap(digits.firstIndex).map { $0 + 1 } }
            let head = value(reader.take(Array(digits[1...4])))
            guard reader.take(["십"]) != nil else { return nil }
            return (head ?? 1) * 10 + (value(reader.take(digits)) ?? 0)
        }
    }

    private mutating func digits(_ limit: Int) -> Int? {
        attempt { reader in
            let start = reader.index
            while reader.index < reader.text.count, reader.text[reader.index].isASCII, reader.text[reader.index].isNumber { reader.index += 1 }
            guard (1...limit).contains(reader.index - start) else { return nil }
            return Int(String(reader.text[start..<reader.index]))
        }
    }

    // MARK: 글자

    private static func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    /// 지금 자리가 낱말 안이다(다음 글자가 붙어 있다).
    private var isInWord: Bool { index < text.count && Self.isWord(text[index]) }

    private func next(_ word: String) -> Bool { text[index...].starts(with: word) }

    private mutating func take(_ words: [String]) -> String? {
        guard let word = words.first(where: next) else { return nil }
        index += word.count
        return word
    }

    private mutating func takeWord(_ words: [String]) -> Bool {
        attempt { reader in reader.take(words) != nil && (!reader.isInWord || reader.next("에")) ? true : nil } ?? false
    }

    private mutating func skipSpaces() {
        while index < text.count, text[index].isWhitespace { index += 1 }
    }

    private mutating func skipSeparators() {
        while index < text.count, text[index].isWhitespace || text[index] == "," { index += 1 }
    }

    /// 읽지 못하면 자리를 되돌린다.
    private mutating func attempt<Value>(_ read: (inout SchedulePhraseReader) -> Value?) -> Value? {
        let start = index
        if let value = read(&self) { return value }
        index = start
        return nil
    }
}
