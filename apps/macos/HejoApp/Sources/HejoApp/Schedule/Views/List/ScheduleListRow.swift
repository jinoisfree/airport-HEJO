import SwiftUI

/// 목록의 한 줄. 줄 전체는 고르기이고, 오른쪽의 빠른 단추와 스위치는 따로 눌린다.
struct ScheduleListRow: View {
    let row: ScheduleRow
    let selected: Bool
    let now: Date
    let canChange: Bool
    let text: ScheduleText
    let select: () -> Void
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    var body: some View {
        let words = ScheduleRowWords(row, now: now, text: text)
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                time(words).frame(width: 72, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    title(words).frame(height: 20)
                    detail(words).frame(height: 18)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .allowsHitTesting(false).accessibilityHidden(true)
            trailing(words.trailing)
            toggle.tint(palette.ok).frame(width: 44)
        }
        .padding(.horizontal, 10)
        .frame(height: ScheduleListPlan.rowHeight)
        // 줄 전체를 누르는 단추를 뒤에 깔아 앞의 단추와 겹치지 않게 한다.
        .background {
            Button(action: select) {
                Rectangle().fill(selected ? palette.accent.opacity(0.12) : .clear)
            }
            .buttonStyle(.hejo(.row))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .help(row.problem.map { "\(row.name)\n\($0)" } ?? row.name)
            .accessibilityLabel(words.spoken)
            .accessibilityHint("누르면 자세히 보여 드려요")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("schedule.row.\(row.id.token)")
        }
        .padding(.horizontal, 6)
    }

    private func time(_ words: ScheduleRowWords) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(words.time).font(.mono(15, .semibold)).foregroundStyle(words.dimmed ? palette.dim : palette.ink)
            if let note = words.note {
                Text(note).font(.system(size: 11.5, weight: .medium)).foregroundStyle(words.alarm?.color(palette) ?? palette.dim)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.8)
    }

    private func title(_ words: ScheduleRowWords) -> some View {
        HStack(spacing: 7) {
            Text(row.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            if let tag = words.tag {
                Text(tag).font(.system(size: 11, weight: .medium)).fixedSize()
                    .padding(.horizontal, 6).frame(height: 17)
                    .background(palette.ink.opacity(0.11), in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    private func detail(_ words: ScheduleRowWords) -> some View {
        HStack(spacing: 6) {
            if let problem = row.problem {
                Text(problem).foregroundStyle(words.alarm?.color(palette) ?? SkillBrowseColors.accentInk(palette))
                if let next = words.nextLine { Text(next).fixedSize() }
            } else {
                AvatarView(profile: row.staff.profile, name: row.staff.name, size: 16)
                Text([row.staff.name, row.rhythm, row.place].filter { !$0.isEmpty }.joined(separator: ", "))
            }
        }
        .font(.system(size: 12.5)).foregroundStyle(palette.dim).lineLimit(1)
    }

    @ViewBuilder private func trailing(_ trailing: ScheduleRowWords.Trailing) -> some View {
        switch trailing {
        case .running:
            ScheduleMarkLabel(mark: .running).font(.system(size: 12)).still()
        case .busy:
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("요청 중")
            }
            .font(.system(size: 12)).foregroundStyle(palette.dim).still()
        case .quick(.answer):
            quick("답하기", .openTopic(row.id))
        case .quick(.rerun):
            quick("다시 실행", .run(row.id))
        case .last(let last):
            Text(last).font(.system(size: 12)).foregroundStyle(palette.dim).still()
        }
    }

    private func quick(_ title: String, _ action: ScheduleAction) -> some View {
        SchedulePill(title: title, id: "schedule.quick.\(row.id.token)") { send(action) }
            .accessibilityLabel("\(row.name) \(title)")
            .disabled(!canChange)
    }

    @ViewBuilder private var toggle: some View {
        if row.canToggle {
            ScheduleSwitch(name: row.name, isOn: row.isOn, id: "schedule.switch.\(row.id.token)") { send(.setOn(row.id, $0)) }
                .disabled(!canChange || row.busy)
        } else {
            Color.clear.frame(height: 1).allowsHitTesting(false)
        }
    }
}

private extension View {
    /// 눌리지 않는 말. 줄 단추의 이름에 이미 들어 있다.
    func still() -> some View { fixedSize().allowsHitTesting(false).accessibilityHidden(true) }
}
