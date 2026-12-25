import SwiftUI

/// 위쪽 안내판: 다음 실행과 오늘의 실행들. 출발 안내판처럼 두 테마 모두 검은 판이다.
struct ScheduleBoardView: View {
    let state: ScheduleBoardState
    let now: Date
    let selected: ScheduleID?
    var text = ScheduleText()
    let send: ScheduleSend

    var body: some View {
        HStack(spacing: 0) {
            headline.frame(width: 262)
            Rectangle().fill(TerminalPalette.boardTile).frame(width: 1)
            GeometryReader { proxy in
                timeline(ScheduleBoardPlan(events: state.events, now: now, selected: selected, width: proxy.size.width, calendar: text.calendar))
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("오늘 실행")
        }
        .frame(height: 126)
        .background(TerminalPalette.boardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.06)))
    }

    // MARK: 다음 실행

    @ViewBuilder private var headline: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let head = state.headline {
                let ink = head.running ? TerminalPalette.boardGreen : TerminalPalette.boardAmber
                HStack {
                    Text(title(head)).foregroundStyle(Self.quiet)
                    Spacer(minLength: 8)
                    Text(head.running ? "BOARDING" : text.until(head.at, now: now)).fontWeight(.semibold).foregroundStyle(ink)
                }
                .font(.system(size: 12))
                HStack(spacing: 13) {
                    clock(text.clock(head.at), ink: ink)
                    Text(head.name).font(.system(size: 13, weight: .semibold)).lineLimit(2).help(head.name)
                }
                HStack(spacing: 6) {
                    AvatarView(profile: head.staff.profile, name: head.staff.name, size: 16)
                    Text("\(head.staff.name), \(head.place)").lineLimit(1)
                }
                .font(.system(size: 12)).foregroundStyle(Self.quiet)
            } else {
                Text("다음 실행").font(.system(size: 12)).foregroundStyle(Self.quiet)
                Text("켜진 예약이 없어요").font(.system(size: 13, weight: .semibold))
            }
        }
        .foregroundStyle(TerminalPalette.boardText)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(headlineLabel)
        .accessibilityIdentifier("schedule.board.next")
    }

    private func title(_ head: ScheduleBoardState.Headline) -> String { head.running ? "지금 실행 중" : "다음 실행" }

    private var headlineLabel: String {
        guard let head = state.headline else { return "다음 실행, 켜진 예약이 없어요" }
        let time = head.running ? "\(text.koreanClock(head.at)) 시작" : "\(text.full(head.at)), \(text.until(head.at, now: now))"
        return "\(title(head)), \(head.name), \(time), \(head.staff.name), \(head.place)"
    }

    private func clock(_ time: String, ink: Color) -> some View {
        let part = time.split(separator: ":").map(Array.init)
        return HStack(spacing: 2) {
            FlapTiles(cells: part[0], ink: ink, size: CGSize(width: 21, height: 34), fontSize: 21)
            Text(":").font(.mono(21, .bold)).foregroundStyle(ink).frame(width: 9)
            FlapTiles(cells: part[1], ink: ink, size: CGSize(width: 21, height: 34), fontSize: 21)
        }
        .fixedSize()
    }

    // MARK: 오늘의 시간줄

    private func timeline(_ plan: ScheduleBoardPlan) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.white.opacity(0.028)).frame(width: plan.nowX)
            Path { path in
                path.move(to: CGPoint(x: 14, y: 63))
                path.addLine(to: CGPoint(x: plan.hours.last?.x ?? 14, y: 63))
            }
            .stroke(TerminalPalette.boardDim.opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [14, 10]))
            ForEach(plan.hours) { hour in
                Text(hour.hour < 10 ? "0\(hour.hour)" : "\(hour.hour)").font(.mono(10.5, .medium))
                    .foregroundStyle(Self.quiet).fixedSize().position(x: hour.x, y: 112)
            }
            Rectangle().fill(TerminalPalette.boardAmber).frame(width: 1.5, height: 76).position(x: plan.nowX, y: 38)
            Text(text.clock(now)).font(.mono(10.5, .semibold)).foregroundStyle(TerminalPalette.boardAmber)
                .fixedSize().position(x: (plan.nowSpan.lowerBound + plan.nowSpan.upperBound) / 2, y: 13)
            ForEach(plan.labels) { label in
                Text(label.text).font(.system(size: 11.5, weight: label.selected ? .bold : .regular)).lineLimit(1)
                    .foregroundStyle(label.selected && !label.mark.isProblem ? .white : Self.color(label.mark))
                    .frame(width: label.width - 10)
                    .position(x: label.x, y: label.lane == .up ? 38 : 87)
            }
            .allowsHitTesting(false)
            ForEach(plan.marks) { mark in
                eventButton(mark.event).position(x: mark.x, y: 63).zIndex(mark.event.job == selected ? 1 : 0)
            }
        }
        // 글은 누르는 표시의 이름에 모두 들어 있다.
        .accessibilityElement(children: .contain)
    }

    private func eventButton(_ event: ScheduleBoardState.Event) -> some View {
        let on = event.job == selected
        return Button { send(.select(event.job)) } label: {
            Group {
                if event.repeats {
                    Circle().frame(width: 6, height: 6)
                        .background(Circle().fill(on ? .clear : TerminalPalette.boardBackground).padding(-3))
                        .frame(width: 14, height: 18)
                } else {
                    Image(systemName: event.mark.isProblem ? event.mark.symbol : "airplane").font(.system(size: 14, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(on ? .clear : TerminalPalette.boardBackground).padding(3))
                }
            }
            .foregroundStyle(Self.color(event.mark))
            .background(on ? Color.white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: event.repeats ? 5 : 13))
        }
        .buttonStyle(.hejo)
        .help("\(text.clock(event.at)) \(event.name)")
        .accessibilityLabel("\(text.clock(event.at)) \(event.name), \(event.mark.label)")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("schedule.board.event.\(event.id)")
    }

    private static let quiet = TerminalPalette.boardFlightInk.opacity(0.7)

    private static func color(_ mark: ScheduleMark) -> Color {
        switch mark {
        case .failed, .undelivered: TerminalPalette.error
        case .missed, .needsAnswer, .sending: TerminalPalette.boardAmber
        case .running: TerminalPalette.boardGreen
        case .next: TerminalPalette.boardText
        case .ok, .stopped, .unknown: quiet
        }
    }
}
