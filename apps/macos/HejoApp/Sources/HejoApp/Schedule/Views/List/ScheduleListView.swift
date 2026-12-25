import SwiftUI

/// 목록 탭.
struct ScheduleListView: View {
    let state: ScheduleListState
    let now: Date
    let selected: ScheduleID?
    /// 거짓이면 바꾸는 단추를 잠근다.
    let canChange: Bool
    var text = ScheduleText()
    let send: ScheduleSend

    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion
    @FocusState private var focused: Bool
    /// 여기서 누른 줄. 이미 보이는 줄이라 목록을 옮기지 않는다.
    @Local private var clicked: ScheduleID?
    /// 아래에 가려진 줄 수.
    @Local private var below = 0
    @Local private var scrolled = Scrolled()

    /// 스크롤한 만큼. 스크롤할 때마다 목록을 다시 그리지 않게 화면 값으로 두지 않는다.
    private final class Scrolled { var top: CGFloat = 0 }

    private static let space = "schedule.list"

    var body: some View {
        Group {
            if state.sections.isEmpty { empty } else { list }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(palette.ink)
        .roomBox(radius: 14, highlighted: focused)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .focusable(!state.sections.isEmpty).focusEffectDisabled().focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            guard focused else { return .ignored }
            if let id = ScheduleListPlan.neighbor(of: selected, step: press.key == .upArrow ? -1 : 1, in: state.sections) {
                clicked = nil
                send(.select(id))
            }
            return .handled
        }
    }

    @ViewBuilder private var empty: some View {
        if state.filtered {
            ScheduleNoticePane(title: "맞는 예약이 없어요", message: "다른 낱말이나 다른 직원으로 찾아보세요.") {
                SchedulePill(title: "조건 지우기", id: "schedule.list.clear") { send(.clearFilters) }
            }
        } else {
            ScheduleNoticePane(title: "아직 예약이 없어요", message: "예약을 만들면 여기에 나와요.") { EmptyView() }
        }
    }

    private var list: some View {
        GeometryReader { box in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(state.sections) { section in
                            Section {
                                ForEach(ScheduleListPlan.places(section)) { place in
                                    let row = place.row
                                    ScheduleListRow(row: row, selected: row.id == selected, now: now, canChange: canChange, text: text, select: {
                                        focused = true
                                        clicked = row.id
                                        send(.select(row.id))
                                    }, send: send)
                                }
                            } header: {
                                header(section)
                            }
                        }
                    }
                    .padding(.bottom, 6)
                    .background(GeometryReader { content in
                        let top = -content.frame(in: .named(Self.space)).minY
                        Color.clear.preference(key: ScheduleListScroll.self, value: ScheduleListScroll.Value(
                            top: top, below: ScheduleListPlan.below(state.sections, bottom: top + box.size.height)))
                    })
                }
                .coordinateSpace(name: Self.space)
                .onPreferenceChange(ScheduleListScroll.self) { value in
                    scrolled.top = value.top
                    if below != value.below { below = value.below }
                }
                .overlay(alignment: .bottom) { if below > 0 { more(proxy, height: box.size.height) } }
                .onAppear { reveal(selected, proxy, height: box.size.height) }
                .onChange(of: selected) { _, id in
                    if id != clicked { reveal(id, proxy, height: box.size.height) }
                    clicked = nil
                }
            }
        }
    }

    private func header(_ section: ScheduleSection) -> some View {
        HStack(spacing: 6) {
            Text(section.kind.title).font(.system(size: 12, weight: .semibold))
            Text("\(section.rows.count)").font(.mono(11, .medium))
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.dim)
        .padding(.horizontal, 16).padding(.top, 4)
        .frame(height: ScheduleListPlan.headerHeight)
        .background(SkillBrowseColors.groupHeader(palette))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(section.kind.title), \(section.rows.count)개")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("schedule.section.\(section.kind.rawValue)")
    }

    private func more(_ proxy: ScrollViewProxy, height: CGFloat) -> some View {
        let ground = SkillBrowseColors.groupHeader(palette)
        return Button {
            let places = state.sections.flatMap(ScheduleListPlan.places)
            guard places.indices.contains(places.count - below) else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                proxy.scrollTo(places[places.count - below].id, anchor: ScheduleListPlan.underHeader(height: height))
            }
        } label: {
            Text("아래에 \(below)개 더").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SkillBrowseColors.accentInk(palette))
                .padding(.horizontal, 12).frame(height: 24)
        }
        .buttonStyle(.hejo)
        .accessibilityIdentifier("schedule.list.more")
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, minHeight: ScheduleListPlan.moreHeight, alignment: .bottom)
        .background(LinearGradient(stops: [.init(color: ground.opacity(0), location: 0), .init(color: ground, location: 0.62)],
                                   startPoint: .top, endPoint: .bottom).allowsHitTesting(false))
    }

    /// 고른 줄이 가려져 있으면 보이게 옮긴다.
    private func reveal(_ id: ScheduleID?, _ proxy: ScrollViewProxy, height: CGFloat) {
        guard let place = state.sections.flatMap(ScheduleListPlan.places).first(where: { $0.row.id == id }),
              let anchor = ScheduleListPlan.anchor(for: place.row.id, in: state.sections, top: scrolled.top, height: height) else { return }
        proxy.scrollTo(place.id, anchor: anchor)
    }
}

private struct ScheduleListScroll: PreferenceKey {
    struct Value: Equatable {
        var top: CGFloat = 0
        var below = 0
    }
    static let defaultValue = Value()
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        if next != defaultValue { value = next }
    }
}
