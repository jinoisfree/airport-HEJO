// 둘러보기: 분류 칸과 가운데 칸(검색·출처·목록). 값(State)을 그리고 누른 일만 `send`로 넘긴다.
import SwiftUI

struct SkillBrowseView: View {
    let state: SkillBrowseState
    let send: SkillSend

    @Environment(\.palette) private var palette
    @FocusState private var listFocused: Bool
    /// 검색칸이 쓰는 글. 다른 줄이 갱신돼 화면을 다시 그려도 칸의 글과 커서가 그대로다.
    @Local private var draft: String
    @Local private var sourcesOpen = false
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
            .overlay(alignment: .topTrailing) {
                if sourcesOpen { sourceMenu.offset(y: 44) }
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(palette.ink)
        .onChange(of: state.query) { _, query in
            if query != draft { draft = query }
        }
        .onExitCommand { sourcesOpen = false }
    }

    // MARK: 분류

    private var categories: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(state.categories) { facet in
                    categoryButton(facet)
                    if facet.id.isEmpty, state.categories.count > 1 {
                        Rectangle().fill(palette.line2).frame(height: 1).padding(.horizontal, 4).padding(.vertical, 7)
                    }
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

    private func categoryButton(_ facet: SkillFacet) -> some View {
        let current = facet.id == state.category
        let ink = current ? SkillBrowseColors.accentInk(palette) : palette.ink
        return Button {
            if !current { send(.selectCategory(facet.id)) }
        } label: {
            HStack(spacing: 6) {
                Text(facet.label).font(.system(size: 13, weight: current ? .semibold : .regular)).foregroundStyle(ink).lineLimit(1)
                Spacer(minLength: 0)
                Text(facet.count.formatted()).font(.mono(11, .medium)).foregroundStyle(palette.dim)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 27)
            .background(current ? palette.accent.opacity(0.14) : .clear)
        }
        .buttonStyle(.hejo(.row))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityLabel("\(facet.label), \(facet.count)개")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("skill.category.\(facet.id.isEmpty ? "all" : facet.id)")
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
                onSubmit: focusList,
                onCancel: {
                    guard !draft.isEmpty else { return }
                    draft = ""
                    send(.setBrowseQuery(""))
                })
                .frame(maxWidth: .infinity)
            sourceButton
        }
    }

    private var sourceButton: some View {
        let label = SkillBrowseRules.sourceLabel(state)
        let empty = state.sources.isEmpty
        return Button { sourcesOpen.toggle() } label: {
            HStack(spacing: 6) {
                Text(label).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.dim)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .frame(maxWidth: 150)
            .fixedSize(horizontal: true, vertical: false)
            .roomBox(radius: 11, highlighted: sourcesOpen)
            .opacity(empty ? 0.55 : 1)
        }
        .buttonStyle(.hejo)
        .disabled(empty)
        .help(empty ? "고를 수 있는 출처를 아직 받지 못했어요" : "찾을 곳을 골라요")
        .accessibilityLabel("출처: \(label)")
        .accessibilityIdentifier("skill.browse.source")
    }

    private var sourceMenu: some View {
        VStack(spacing: 0) {
            ForEach(state.sources) { option in
                let current = option.id == state.source
                Button {
                    sourcesOpen = false
                    if !current { send(.selectSource(option.id)) }
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.label).fontWeight(current ? .semibold : .regular)
                                .opacity(option.blockedReason == nil ? 1 : 0.5)
                            if let reason = option.blockedReason {
                                Text(reason).font(.system(size: 11.5)).foregroundStyle(palette.dim)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                        if current { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(palette.ok) }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                }
                .buttonStyle(.hejo(.row))
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .disabled(option.blockedReason != nil)
                .help(option.blockedReason ?? "")
                .accessibilityLabel(SkillBrowseRules.sourceOptionLabel(option))
                .accessibilityAddTraits(current ? .isSelected : [])
                .accessibilityIdentifier("skill.source.\(option.id)")
            }
        }
        .padding(6)
        .frame(width: 232)
        .background(SkillBrowseColors.popup(palette), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 17, y: 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("출처 고르기")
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
            case .needsQuery:
                message(title: "검색어를 넣어 찾아보세요", detail: "이 출처는 검색한 스킬만 보여 줘요.", id: "skill.browse.needsQuery")
            case let .empty(query, offersAll):
                if offersAll {
                    let blocked = SkillBrowseRules.allSourcesBlockedReason(state)
                    message(title: SkillBrowseRules.emptyTitle(query: query),
                            detail: blocked ?? "공식 장터 밖에서도 찾아볼 수 있어요.", id: "skill.browse.empty") {
                        pill("모든 출처에서 찾기", id: "skill.browse.allSources", blocked: blocked) {
                            send(.selectSource(SkillBrowseRules.allSources))
                        }
                    }
                } else {
                    message(title: SkillBrowseRules.emptyTitle(query: query), detail: "다른 낱말이나 다른 출처로 찾아보세요.",
                            id: "skill.browse.empty")
                }
            case .list:
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .roomBox(radius: 14, highlighted: listFocused)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay {
            // 출처 목록이 열려 있을 때 바깥을 누르면 닫는다.
            if sourcesOpen { Color.clear.contentShape(Rectangle()).onTapGesture { sourcesOpen = false } }
        }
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
            Text(group.items.count.formatted()).font(.mono(11, .medium))
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.dim)
        .padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 5)
        .background(SkillBrowseColors.groupHeader(palette))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.title), \(group.items.count)개")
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

    private func focusList() {
        guard SkillBrowseRules.content(state) == .list else { return }
        listFocused = true
        if state.selectedID == nil { move(1) }
    }

    private func move(_ step: Int) {
        guard let id = SkillBrowseRules.neighbor(of: state.selectedID, step: step, in: state), id != state.selectedID else { return }
        scrollTarget = id
        send(.select(itemID: id))
    }
}
