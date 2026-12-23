// 둘러보기: 분류 칸과 가운데 칸(검색·목록). 값(State)을 그리고 누른 일만 `send`로 넘긴다.
import SwiftUI

struct SkillBrowseView: View {
    let state: SkillBrowseState
    let send: SkillSend

    @Environment(\.palette) private var palette
    @FocusState private var listFocused: Bool
    /// 검색칸이 쓰는 글. 다른 줄이 갱신돼 화면을 다시 그려도 칸의 글과 커서가 그대로다.
    @Local private var draft: String
    /// 화살표 키로 옮긴 줄. 그 줄이 보이게 스크롤한다.
    @Local private var scrollTarget: String?

    init(state: SkillBrowseState, send: @escaping SkillSend) {
        self.state = state
        self.send = send
        _draft = Local(wrappedValue: state.query)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            categories
            VStack(spacing: 10) {
                findRow
                if let notice = state.notice, !notice.isEmpty { noticeLine(notice) }
                listBox
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(.system(size: 13))
        .foregroundStyle(palette.ink)
        .onChange(of: state.query) { _, query in
            if query != draft { draft = query }
        }
    }

    // MARK: 분류

    private var categories: some View {
        ScrollView {
            VStack(spacing: 0) {
                sectionButton(.all, label: "전체", count: state.totalCount, id: "skill.category.all")
                ForEach(state.categories) { facet in
                    sectionButton(.category(facet.id), label: facet.label, count: facet.count, id: "skill.category.\(facet.id)")
                }
                ForEach(state.sources) { facet in
                    sectionButton(.source(facet.id), label: facet.label, count: facet.count, id: "skill.source.\(facet.id)")
                }
            }
            .padding(8)
        }
        .scrollIndicators(.hidden)
        .frame(width: SkillBrowseRules.navWidth)
        .frame(maxHeight: .infinity)
        .roomBox(radius: 14)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("분류")
    }

    private func sectionButton(_ section: SkillSection, label: String, count: Int, id: String) -> some View {
        let current = section == state.section
        let ink = current ? SkillBrowseColors.accentInk(palette) : palette.ink
        return Button {
            if !current { send(.selectSection(section)) }
        } label: {
            HStack(spacing: 6) {
                Text(label).font(.system(size: 13, weight: current ? .semibold : .regular)).foregroundStyle(ink).lineLimit(1)
                Spacer(minLength: 0)
                Text(count.formatted()).font(.mono(11, .medium)).foregroundStyle(palette.dim)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 27)
            .background(current ? palette.accent.opacity(0.14) : .clear)
        }
        .buttonStyle(.hejo(.row))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityLabel("\(label), \(count)개")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    // MARK: 검색과 출처

    private var findRow: some View {
        HStack(spacing: 8) {
            SkillInputField(
                kind: .singleLine, label: "스킬 검색",
                text: Binding(get: { draft }, set: { text in
                    guard text != draft else { return }
                    draft = text
                    send(.setBrowseQuery(text))
                }),
                showsLabel: false, placeholder: "스킬 검색", accessibilityID: "skill.browse.search", symbol: "magnifyingglass",
                onSubmit: { send(.submitQuery) },
                onCancel: {
                    guard !draft.isEmpty else { return }
                    draft = ""
                    send(.setBrowseQuery(""))
                })
                .frame(maxWidth: .infinity)
        }
    }

    private func noticeLine(_ notice: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(SkillBrowseColors.accentInk(palette))
            Text(notice).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(palette.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("skill.browse.notice")
    }

    // MARK: 목록

    private var listBox: some View {
        Group {
            switch SkillBrowseRules.content(state) {
            case .loading:
                message(title: "스킬을 불러오는 중이에요", busy: true, id: "skill.browse.loading")
            case let .failed(reason):
                message(title: "스킬 목록을 불러오지 못했어요", detail: reason, id: "skill.browse.failed") {
                    pill("다시 시도", id: "skill.browse.reload") { send(.reload) }
                }
            case .searching:
                message(title: "찾는 중이에요", busy: true, id: "skill.browse.searching")
            case let .empty(query):
                message(title: SkillBrowseRules.emptyTitle(query: query), detail: "다른 낱말로 찾아보세요.", id: "skill.browse.empty") {
                    if state.offersEverywhere {
                        pill("전체에서 찾기", id: "skill.browse.everywhere") { send(.selectSection(.all)) }
                    } else if state.offersHermes {
                        pill("Hermes에서 직접 찾기", id: "skill.browse.hermes") { send(.searchHermes) }
                    }
                }
            case .list:
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .roomBox(radius: 14, highlighted: listFocused)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .focusable().focusEffectDisabled().focused($listFocused)
        .onKeyPress(keys: [.upArrow, .downArrow, .return]) { press in
            guard listFocused else { return .ignored }
            switch press.key {
            case .upArrow: move(-1)
            case .downArrow: move(1)
            default:
                guard let id = SkillBrowseRules.installTarget(state) else { return .ignored }
                send(.install(itemID: id))
            }
            return .handled
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(SkillBrowseRules.groups(state)) { group in
                        Section {
                            ForEach(group.items) { item in
                                SkillBrowseRow(
                                    item: item, selected: item.id == state.selectedID, language: state.language,
                                    select: {
                                        listFocused = true
                                        send(.select(itemID: item.id))
                                    },
                                    install: { send(.install(itemID: item.id)) })
                                    .padding(.horizontal, 6)
                            }
                        } header: {
                            groupHeader(group)
                        }
                    }
                }
                .padding(.bottom, 6)
            }
            .onChange(of: scrollTarget) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if state.searching {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).scaleEffect(0.75).frame(width: 14, height: 14)
                    Text("찾는 중이에요").font(.system(size: 12)).foregroundStyle(palette.dim)
                }
                .padding(.horizontal, 16).frame(height: 32)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("skill.browse.searching")
            }
        }
    }

    private func groupHeader(_ group: SkillGroup) -> some View {
        HStack(spacing: 6) {
            Text(group.title).font(.system(size: 12, weight: .semibold))
            Text((group.count ?? group.items.count).formatted()).font(.mono(11, .medium))
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.dim)
        .padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 5)
        .background(SkillBrowseColors.groupHeader(palette))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.title), \(group.count ?? group.items.count)개")
        .accessibilityAddTraits(.isHeader)
    }

    private func message(title: String, detail: String? = nil, busy: Bool = false, id: String,
                         @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 4) {
            if busy { ProgressView().controlSize(.small).padding(.bottom, 6) }
            Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(palette.ink)
                .accessibilityIdentifier(id)
            if let detail, !detail.isEmpty {
                Text(detail).foregroundStyle(palette.dim).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            action().padding(.top, 10)
        }
        .padding(.horizontal, 32).padding(.vertical, 56)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func pill(_ title: String, id: String, blocked: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.ink)
                .padding(.horizontal, 13).frame(height: 28)
                .overlay(Capsule().strokeBorder(palette.line, lineWidth: 1))
                .contentShape(Capsule())
                .opacity(blocked == nil ? 1 : 0.5)
        }
        .buttonStyle(.hejo)
        .disabled(blocked != nil)
        .help(blocked ?? "")
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    // MARK: 키보드

    private func move(_ step: Int) {
        guard let id = SkillBrowseRules.neighbor(of: state.selectedID, step: step, in: state), id != state.selectedID else { return }
        scrollTarget = id
        send(.select(itemID: id))
    }
}
