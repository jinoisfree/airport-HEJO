import HejoCore
import SwiftUI

/// 견본 탭: 왼쪽 목록과 오른쪽 빈칸(392pt 카드)을 함께 그린다.
struct ScheduleTemplatesView: View {
    let state: ScheduleTemplatesState
    let query: String
    let staff: [ScheduleStaff]
    let now: Date
    let canChange: Bool
    var text = ScheduleText()
    let send: ScheduleSend

    @Environment(\.palette) private var palette
    @Local private var selected: String?
    @Local private var form = ScheduleTemplateForm()

    var body: some View {
        let items = ScheduleTemplateItem.list(state.blueprints)
        if let item = items.first(where: { $0.id == selected }) ?? items.first {
            HStack(alignment: .top, spacing: 12) {
                pane { list(items, selected: item.id) }
                ScheduleTemplateDetail(state: state, item: item, staff: staff, now: now, canChange: canChange, text: text,
                                       form: $form, send: send)
                    .id(item.id)
                    .scheduleCard()
                    .frame(width: 392)
            }
        } else {
            pane { empty }
        }
    }

    private func pane(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(palette.ink)
            .roomBox(radius: 14)
            .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private var empty: some View {
        switch state.phase {
        case .idle, .loading:
            ProgressView("견본을 불러오고 있어요").controlSize(.small)
        case .failed(let reason):
            ScheduleNoticePane(title: "견본을 불러오지 못했어요", message: reason) { retry }
        case .ready:
            ScheduleNoticePane(title: "견본이 없어요", message: "이 Hermes가 준 견본이 없어요. ‘새 예약’으로 직접 만들 수 있어요.") { retry }
        }
    }

    private var retry: some View {
        SchedulePill(title: "다시 확인", id: "schedule.templates.retry") { send(.retryTemplates) }
    }

    private func list(_ items: [ScheduleTemplateItem], selected: String) -> some View {
        let shown = items.filter { $0.matches(query) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if case .failed(let reason) = state.phase {
                    HStack(spacing: 10) {
                        Text("견본을 새로 읽지 못했어요. \(reason)").foregroundStyle(palette.skillRed)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        retry
                    }
                }
                HStack(spacing: 8) {
                    Text("견본").font(.system(size: 14, weight: .semibold))
                    Text("\(shown.count)").font(.mono(12, .medium)).foregroundStyle(palette.dim)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("견본, \(shown.count)개")
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("schedule.templates.header")
                if shown.isEmpty {
                    ScheduleNoticePane(title: "맞는 견본이 없어요", message: "다른 낱말로 찾아보세요.") {
                        SchedulePill(title: "조건 지우기", id: "schedule.templates.clear") { send(.clearFilters) }
                    }
                    .padding(.vertical, 48)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 9)], spacing: 9) {
                        ForEach(shown) { card($0, selected: $0.id == selected) }
                    }
                }
            }
            .padding(16)
        }
    }

    private func card(_ item: ScheduleTemplateItem, selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return Button {
            form.settle()
            self.selected = item.id
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).fontWeight(.semibold).lineLimit(1)
                Text(item.summary).font(.system(size: 12)).foregroundStyle(palette.dim).lineLimit(1)
            }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(selected ? palette.accent.opacity(0.12) : palette.room, in: shape)
            .overlay(shape.strokeBorder(selected ? palette.accent : palette.line, lineWidth: 1.5))
            .contentShape(shape)
        }
        .buttonStyle(.hejo(.row))
        .help(item.summary)
        .accessibilityLabel("\(item.title), \(item.summary)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("schedule.template.\(item.id)")
    }
}
