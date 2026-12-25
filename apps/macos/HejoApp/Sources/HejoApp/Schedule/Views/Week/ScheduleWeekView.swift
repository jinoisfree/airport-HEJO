import SwiftUI

/// 주간 탭. 월요일부터 일곱 칸에 그날의 실행을 시각 순서로 놓는다.
struct ScheduleWeekView: View {
    let state: ScheduleWeekState
    let selected: ScheduleID?
    var text = ScheduleText()
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    private static let headerHeight: CGFloat = 32

    var body: some View {
        VStack(spacing: 0) {
            bar
            Rectangle().fill(palette.line2).frame(height: 1)
            GeometryReader { box in
                ScrollView {
                    // 날짜 줄을 같은 스크롤 안에 붙여 두어야 스크롤 막대가 보여도 칸이 어긋나지 않는다.
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(state.days) { column($0) }
                            }
                            .frame(minHeight: max(0, box.size.height - Self.headerHeight), alignment: .top)
                            .background { HStack(spacing: 0) { ForEach(state.days) { ground($0) } } }
                        } header: {
                            HStack(spacing: 0) { ForEach(state.days) { head($0) } }
                                .frame(height: Self.headerHeight)
                                .background(SkillBrowseColors.groupHeader(palette))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(palette.ink)
        .roomBox(radius: 14)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: 주 옮기기

    private var bar: some View {
        HStack(spacing: 6) {
            Text(range).font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("schedule.week.range")
            Spacer(minLength: 8)
            if state.offset != 0 {
                SchedulePill(title: "이번 주로", id: "schedule.week.today") { send(.showWeek(0)) }
            }
            arrow("chevron.left", "지난주", "schedule.week.previous", -1)
            arrow("chevron.right", "다음 주", "schedule.week.next", 1)
        }
        .padding(.leading, 14).padding(.trailing, 10).frame(height: 44)
    }

    private var range: String {
        guard let first = state.days.first, let last = state.days.last else { return "" }
        let day = { (date: Date) in
            let part = text.calendar.dateComponents([.month, .day], from: date)
            return "\(part.month ?? 0)월 \(part.day ?? 0)일"
        }
        return "\(day(first.date)) ~ \(day(last.date))"
    }

    private func arrow(_ symbol: String, _ title: String, _ id: String, _ step: Int) -> some View {
        Button { send(.showWeek(state.offset + step)) } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
        }
        .buttonStyle(.hejo)
        .help(title).accessibilityLabel(title).accessibilityIdentifier(id)
    }

    // MARK: 하루

    private func head(_ day: ScheduleWeekState.Day) -> some View {
        let part = text.calendar.dateComponents([.day, .weekday], from: day.date)
        let ink = day.isToday ? SkillBrowseColors.accentInk(palette) : palette.ink
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(ScheduleText.dayNames[(part.weekday ?? 1) - 1]).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.dim)
            Text("\(part.day ?? 0)").font(.mono(15, .semibold)).foregroundStyle(ink)
            Spacer(minLength: 0)
            if day.isToday { Text("오늘").font(.system(size: 12, weight: .semibold)).foregroundStyle(ink) }
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(text.day(day.date))\(day.isToday ? ", 오늘" : ""), 실행 \(day.items.count)개")
        .accessibilityAddTraits(.isHeader)
    }

    /// 하루 칸의 왼쪽 선과 오늘 바탕. 실행이 적은 날도 맨 아래까지 이어진다.
    private func ground(_ day: ScheduleWeekState.Day) -> some View {
        Rectangle().fill(day.isToday ? palette.accent.opacity(0.07) : .clear)
            .overlay(alignment: .leading) {
                if day.id != state.days.first?.id { Rectangle().fill(palette.line2).frame(width: 1) }
            }
    }

    private func column(_ day: ScheduleWeekState.Day) -> some View {
        VStack(spacing: 3) {
            ForEach(day.items) { item in chip(item, on: day.date) }
        }
        .padding(.horizontal, 4).padding(.top, 4).padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }

    private func chip(_ item: ScheduleWeekState.Item, on day: Date) -> some View {
        let isSelected = item.job == selected
        let words = Self.words(item, text: text)
        return Button { send(.select(item.job)) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(words).font(.system(size: 11, weight: .medium).monospacedDigit()).lineLimit(2)
                    .foregroundStyle(isSelected && !item.mark.isProblem ? palette.ink : item.mark.ink(palette))
                Text(item.name).font(.system(size: 12, weight: item.mark == .next ? .semibold : .regular)).lineLimit(3)
                    .foregroundStyle(isSelected || item.mark != .ok ? palette.ink : palette.dim)
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 7).padding(.top, 5).padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? palette.accent.opacity(0.18) : .clear)
        }
        .buttonStyle(.hejo(.row))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .help(item.name)
        .accessibilityLabel("\(text.day(day)) \(item.count == nil ? text.clock(item.at) : words), \(item.name), \(item.mark.label)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("schedule.week.item.\(item.id)")
    }

    /// `14:00`, `14:00 실패`, 하루 여러 번이면 `09:00부터 5번`.
    static func words(_ item: ScheduleWeekState.Item, text: ScheduleText) -> String {
        let clock = text.clock(item.at)
        if let count = item.count, count > 1 { return "\(clock)부터 \(count)번" }
        return item.mark == .ok || item.mark == .next ? clock : "\(clock) \(item.mark.shortLabel)"
    }
}
