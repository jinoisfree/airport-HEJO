// 안내판 시간줄의 자리 계산: 실행마다 가로 자리, 겹치지 않는 이름표, 시각 눈금. 창 없이 시험한다.
import AppKit

struct ScheduleBoardPlan {
    struct Mark: Identifiable, Equatable {
        let event: ScheduleBoardState.Event
        let x: CGFloat
        var id: String { event.id }
    }
    struct Label: Identifiable, Equatable {
        enum Lane: CaseIterable { case up, down }
        let id: String
        let text: String
        let mark: ScheduleMark
        let selected: Bool
        /// 가운데 자리와, 옆 이름표와의 간격까지 든 너비.
        let x: CGFloat
        let width: CGFloat
        let lane: Lane
        var span: ClosedRange<CGFloat> { (x - width / 2)...(x + width / 2) }
    }
    struct Hour: Identifiable, Equatable {
        let hour: Int
        let x: CGFloat
        var id: Int { hour }
    }

    let marks: [Mark]
    let labels: [Label]
    let hours: [Hour]
    let nowX: CGFloat
    /// 지금 시각의 글자가 차지하는 자리.
    let nowSpan: ClosedRange<CGFloat>

    /// 양 끝의 여백.
    private static let inset: CGFloat = 22
    private static let nowWidth: CGFloat = 46
    /// 이보다 긴 이름은 줄인다.
    private static let labelLimit: CGFloat = 190
    /// 여러 번 도는 예약의 점이 이보다 붙으면 누를 수 없어 건너뛴다.
    private static let dotSpacing: CGFloat = 14

    init(events: [ScheduleBoardState.Event], now: Date, selected: ScheduleID?, width: CGFloat, calendar: Calendar) {
        func minutes(_ date: Date) -> CGFloat {
            let part = calendar.dateComponents([.hour, .minute], from: date)
            return CGFloat((part.hour ?? 0) * 60 + (part.minute ?? 0))
        }
        // 새벽에 도는 예약이 없으면 6시부터 그린다.
        let first = Int(min(360, (events.map(\.at) + [now]).map(minutes).min() ?? 360)) / 60
        func x(_ minute: CGFloat) -> CGFloat {
            Self.inset + (minute / 60 - CGFloat(first)) / CGFloat(24 - first) * (width - 2 * Self.inset)
        }
        let nowX = x(minutes(now))
        let nowSpan = nowX + Self.nowWidth > width ? (nowX - Self.nowWidth)...nowX : nowX...(nowX + Self.nowWidth)

        var marks: [Mark] = []
        var lastDot: [ScheduleID: CGFloat] = [:]
        for event in events.sorted(by: { $0.at < $1.at }) {
            let place = x(minutes(event.at))
            if event.repeats, event.count == nil, event.mark != .running, !event.mark.isProblem,
               let last = lastDot[event.job], place - last < Self.dotSpacing { continue }
            if event.repeats { lastDot[event.job] = place }
            marks.append(Mark(event: event, x: place))
        }

        func rank(_ mark: Mark) -> Int {
            if mark.event.job == selected { return 0 }
            if mark.event.mark.isProblem || mark.event.mark == .running { return 1 }
            return mark.event.mark == .next ? 2 : 3
        }
        var labels: [Label] = []
        for mark in marks.filter({ !$0.event.repeats || $0.event.count != nil })
            .sorted(by: { (rank($0), $0.x) < (rank($1), $1.x) }) {
            let text = Self.text(mark.event), isSelected = mark.event.job == selected
            let size = Self.width(text, bold: isSelected)
            // 여러 번 도는 예약은 첫 점에서 시작한다. 어느 쪽이든 판 밖으로 나가지 않는다.
            let wanted = (mark.event.count ?? 1) > 1 ? mark.x + size / 2 - 6 : mark.x
            let center = max(size / 2 + 4, min(width - size / 2 - 4, wanted))
            let label = { (lane: Label.Lane) in
                Label(id: mark.id, text: text, mark: mark.event.mark, selected: isSelected, x: center, width: size, lane: lane)
            }
            if let free = Label.Lane.allCases.map(label).first(where: { new in
                !(new.lane == .up && new.span.overlaps(nowSpan)) && !labels.contains { $0.lane == new.lane && $0.span.overlaps(new.span) }
            }) { labels.append(free) }
        }

        self.marks = marks
        self.labels = labels
        hours = stride(from: (first + 1) / 2 * 2, through: 24, by: 2).map { Hour(hour: $0, x: x(CGFloat($0) * 60)) }
        self.nowX = nowX
        self.nowSpan = nowSpan
    }

    /// `실패 반년 지출 흐름`, `제주 항공권 가격 보기 5번`
    static func text(_ event: ScheduleBoardState.Event) -> String {
        let problem = event.mark.isProblem ? "\(event.mark == .needsAnswer ? "답 필요" : event.mark.label) " : ""
        let count = event.count.map { $0 > 1 ? " \($0)번" : "" } ?? ""
        return problem + event.name + count
    }

    private static func width(_ text: String, bold: Bool) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 11.5, weight: bold ? .bold : .regular)
        return min(labelLimit, ceil((text as NSString).size(withAttributes: [.font: font]).width) + 10)
    }
}
