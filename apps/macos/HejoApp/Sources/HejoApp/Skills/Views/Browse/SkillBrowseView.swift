// 둘러보기: 왼쪽 칸(분류·출처)과 가운데 칸(검색·풀이 줄·목록). 값(State)을 그리고 누른 일만 `send`로 넘긴다.
import SwiftUI

struct SkillBrowseView: View {
    let state: SkillBrowseState
    let send: SkillSend

    @Environment(\.palette) private var palette
    @FocusState private var listFocused: Bool
    /// 검색칸이 쓰는 글(조합이 끝난 글). 다른 줄이 갱신돼 화면을 다시 그려도 칸의 글과 커서가 그대로다.
    @Local private var draft: String
    /// 마지막으로 보낸 검색어(조합 중인 글자 포함). 이 값이 되돌아온 것은 칸에 되쓰지 않는다.
    @Local private var sentQuery: String
    @Local private var tracker = SkillBrowseTracker()
    @Local private var move = ListMove()

    /// 프로그램이 목록을 옮길 자리. 같은 줄로 다시 옮길 수 있게 번호를 붙인다.
    private struct ListMove: Equatable {
        var serial = 0
        /// 차례로 보이게 할 줄. 비면 맨 위.
        var rows: [String] = []
    }

    init(state: SkillBrowseState, send: @escaping SkillSend) {
        self.state = state
        self.send = send
        _draft = Local(wrappedValue: state.query)
        _sentQuery = Local(wrappedValue: state.query)
    }

    var body: some View {
        let moment = tracker.update(state)
        HStack(alignment: .top, spacing: 12) {
            sections
            VStack(spacing: 10) {
                searchField
                wordingLine
                if state.manyResults {
                    infoLine("결과가 많아요. 낱말을 더 넣으면 찾기 쉬워요", id: "skill.browse.many")
                }
                if let notice = state.notice, !notice.isEmpty { noticeLine(notice) }
                // 안내는 보일 때만 아래 간격을 스스로 둔다. 따로 두면 숨었을 때 빈틈이 남는다.
                VStack(spacing: 0) {
                    SkillTranslationHint(language: state.language)
                    listBox(version: moment.version)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .font(.system(size: 13))
        .foregroundStyle(palette.ink)
        .onChange(of: state.query) { _, query in
            guard query != sentQuery else { return }
            sentQuery = query
            draft = query
        }
        .onChange(of: moment) { old, new in
            let reaction = tracker.changed(from: old, to: new)
            if reaction.scrollsToTop { move = ListMove(serial: move.serial + 1) }
            if reaction.loadsMore { send(.loadMore) }
        }
    }

    // MARK: 왼쪽 칸

    private var sections: some View {
        ScrollView {
            VStack(spacing: 0) {
                sectionButton(.all, label: "전체", count: state.totalCount, id: "skill.category.all")
                if !state.categories.isEmpty {
                    sectionHeader("공식 장터", count: state.officialCount, id: "skill.section.official")
                    ForEach(state.categories) { facet in
                        sectionButton(.category(facet.id), label: facet.label, count: facet.count, id: "skill.category.\(facet.id)")
                    }
                }
                if !state.sources.isEmpty {
                    sectionHeader("출처", id: "skill.section.sources")
                    ForEach(state.sources) { facet in
                        sectionButton(.source(facet.id), label: facet.label, count: facet.count, id: "skill.source.\(facet.id)")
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
        .accessibilityLabel("분류와 출처")
    }

    private func sectionHeader(_ title: String, count: Int? = nil, id: String) -> some View {
        VStack(spacing: 7) {
            Rectangle().fill(palette.line).frame(height: 1)
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if let count { Text(SkillBrowseRules.count(count)).font(.mono(11, .medium)).fixedSize() }
            }
            .foregroundStyle(palette.dim)
        }
        .padding(.horizontal, 9).padding(.top, 8).padding(.bottom, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "\(title), \(SkillBrowseRules.count($0))개" } ?? title)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(id)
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
                // 여섯 자리 수도 잘리지 않게 자리가 모자라면 이름을 줄인다.
                Text(SkillBrowseRules.count(count)).font(.mono(11, .medium)).foregroundStyle(palette.dim).fixedSize()
            }
            .padding(.leading, section == .all ? 9 : 17).padding(.trailing, 9)
            .frame(maxWidth: .infinity, minHeight: 27)
            .background(current ? palette.accent.opacity(0.14) : .clear)
        }
        .buttonStyle(.hejo(.row))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityLabel("\(label), \(SkillBrowseRules.count(count))개")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    // MARK: 검색

    private var searchField: some View {
        SkillInputField(
            kind: .singleLine, label: "스킬 검색", text: $draft,
            showsLabel: false, placeholder: "스킬 검색. 한글로 찾아도 돼요", accessibilityID: "skill.browse.search", symbol: "magnifyingglass",
            onSubmit: { send(.submitQuery) },
            onCancel: {
                draft = ""
                sendQuery("")
            },
            onLiveText: sendQuery)
    }

    private func sendQuery(_ text: String) {
        guard text != sentQuery else { return }
        sentQuery = text
        send(.setBrowseQuery(text))
    }

    /// 검색어를 어떻게 풀었는지.
    @ViewBuilder private var wordingLine: some View {
        switch state.wording {
        case .none: EmptyView()
        case .looking: infoLine("더 알맞은 말을 찾는 중이에요", busy: true, id: "skill.browse.wording")
        case let .found(meanings):
            if let line = SkillBrowseRules.foundLine(meanings) { infoLine(line, id: "skill.browse.wording") }
        case .failed:
            infoLine("한글로만 찾았어요", id: "skill.browse.wording") {
                pill("다시 시도", id: "skill.browse.wording.retry") { send(.retryTerms) }
            }
        case .better:
            infoLine("더 알맞은 말을 찾았어요", id: "skill.browse.wording") {
                pill("더 알맞은 결과 보기", id: "skill.browse.better") {
                    tracker.expectResult()
                    send(.applyBetterResults)
                }
            }
        }
    }

    /// 목록 위의 한 줄. 길면 두 줄까지 보이고 전체는 도움말과 VoiceOver에 있다.
    private func infoLine(_ text: String, busy: Bool = false, id: String,
                          @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 8) {
            if busy { spinner }
            // 가운데를 줄여 끝의 "로 찾았어요"를 남긴다.
            Text(text).font(.system(size: 12.5)).foregroundStyle(palette.dim)
                .lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                .help(text)
                .accessibilityLabel(text)
                .accessibilityIdentifier(id)
            action()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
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

    private func listBox(version: Int) -> some View {
        Group {
            switch SkillBrowseRules.content(state) {
            case .loading:
                message(title: "스킬을 불러오는 중이에요", busy: true, id: "skill.browse.loading")
            case let .failed(reason):
                message(title: "스킬 목록을 불러오지 못했어요", detail: reason, id: "skill.browse.failed") {
                    pill("다시 시도", id: "skill.browse.reload") { send(.reload) }
                }
            case .searching:
                message(title: state.query.isEmpty ? "불러오는 중이에요" : "찾는 중이에요", busy: true, id: "skill.browse.searching")
            case let .empty(query):
                message(title: SkillBrowseRules.emptyTitle(query: query, tail: state.tail),
                        detail: SkillBrowseRules.emptyDetail(query: query, tail: state.tail),
                        busy: state.tail == .preparing, id: "skill.browse.empty") {
                    tailButtons
                }
            case .list:
                list(version: version)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .roomBox(radius: 14, highlighted: listFocused)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .focusable().focusEffectDisabled().focused($listFocused)
        .onKeyPress(keys: [.upArrow, .downArrow, .return]) { press in
            guard listFocused else { return .ignored }
            switch press.key {
            case .upArrow: step(-1)
            case .downArrow: step(1)
            default:
                guard let id = tracker.installTarget(state.selectedID) else { return .ignored }
                send(.install(itemID: id))
            }
            return .handled
        }
    }

    private func list(version: Int) -> some View {
        ScrollViewReader { proxy in
            SkillBrowseList(
                version: version, language: state.language, tail: state.tail,
                offersEverywhere: state.offersEverywhere, offersHermes: state.offersHermes,
                tracker: tracker, send: send, footer: AnyView(listEnd),
                select: { id in
                    listFocused = true
                    send(.select(itemID: id))
                })
                .equatable()
                .environment(\.skillSelectedRow, state.selectedID)
                .onChange(of: move) { _, move in
                    if move.rows.isEmpty { proxy.scrollTo(SkillBrowseList.top, anchor: .top) }
                    for row in move.rows { proxy.scrollTo(row) }
                }
        }
        .overlay(alignment: .topTrailing) {
            if state.searching {
                HStack(spacing: 6) {
                    spinner
                    Text("찾는 중이에요").font(.system(size: 12)).foregroundStyle(palette.dim)
                }
                .padding(.horizontal, 16).frame(height: 32)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("skill.browse.searching")
            }
        }
    }

    /// 목록 맨 아래: 더 있는지, 못 읽었는지, 다른 곳에서 찾을지.
    @ViewBuilder private var listEnd: some View {
        let line = SkillBrowseRules.tailLine(state.tail)
        if line != nil || state.offersEverywhere || state.offersHermes {
            VStack(spacing: 9) {
                if let line {
                    HStack(spacing: 7) {
                        if line.busy { spinner }
                        Text(line.text).font(.system(size: 12.5)).foregroundStyle(palette.dim).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("skill.browse.tail")
                    }
                }
                tailButtons
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var tailButtons: some View {
        let retries = SkillBrowseRules.tailLine(state.tail)?.retries == true
        if retries || state.offersEverywhere || state.offersHermes {
            HStack(spacing: 8) {
                if retries { pill("다시 시도", id: "skill.browse.tail.retry") { send(.retryCatalog) } }
                if state.offersEverywhere { pill("전체에서 찾기", id: "skill.browse.everywhere") { send(.selectSection(.all)) } }
                if state.offersHermes { pill("Hermes에서 직접 찾기", id: "skill.browse.hermes") { send(.searchHermes) } }
            }
        }
    }

    private func message(title: String, detail: String? = nil, busy: Bool = false, id: String,
                         @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 4) {
            if busy { ProgressView().controlSize(.small).padding(.bottom, 6) }
            Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(palette.ink).multilineTextAlignment(.center)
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

    private var spinner: some View { ProgressView().controlSize(.small).scaleEffect(0.75).frame(width: 14, height: 14) }

    private func pill(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.ink)
                .padding(.horizontal, 13).frame(height: 28)
                .overlay(Capsule().strokeBorder(palette.line, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.hejo)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    // MARK: 키보드

    private func step(_ step: Int) {
        guard let id = tracker.neighbor(of: state.selectedID, step: step), id != state.selectedID else { return }
        // 위에 붙은 묶음 제목이 고른 줄을 가리지 않게 바로 윗줄까지 보이게 한다. 첫 줄이면 맨 위다.
        let above = tracker.neighbor(of: id, step: -1)
        move = ListMove(serial: move.serial + 1, rows: above == id ? [] : [id, above].compactMap { $0 })
        send(.select(itemID: id))
    }
}

/// 목록의 줄들. 줄·언어·꼬리가 그대로면 다시 그리지 않는다(고른 줄은 보이는 줄이 `skillSelectedRow`에서 읽는다).
private struct SkillBrowseList: View, Equatable {
    /// `tracker.groups`가 바뀔 때마다 오르는 번호. 만 줄을 견주지 않고 이것만 본다.
    let version: Int
    let language: SkillLanguage
    let tail: SkillListTail
    let offersEverywhere: Bool
    let offersHermes: Bool
    let tracker: SkillBrowseTracker
    let send: SkillSend
    /// 위의 `tail`·`offers…`만으로 정해진다.
    let footer: AnyView
    let select: (String) -> Void

    @Environment(\.palette) private var palette

    static let top = "skill.browse.top"

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.version == b.version && a.language == b.language && a.tail == b.tail
            && a.offersEverywhere == b.offersEverywhere && a.offersHermes == b.offersHermes
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(height: 0).id(Self.top)
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(tracker.groups) { group in
                        Section {
                            ForEach(group.items) { item in
                                SkillBrowseRow(item: item, language: language, select: { select(item.id) },
                                               install: { send(.install(itemID: item.id)) })
                                    .padding(.horizontal, 6)
                                    .onAppear { if tracker.appeared(item.id) { send(.loadMore) } }
                                    .onDisappear { tracker.disappeared(item.id) }
                            }
                        } header: {
                            groupHeader(group)
                        }
                    }
                }
                footer
            }
            .padding(.bottom, 6)
            .background(SkillUserScrollProbe { if tracker.userScrolled() { send(.listScrolled) } })
        }
    }

    private func groupHeader(_ group: SkillGroup) -> some View {
        let count = SkillBrowseRules.count(group.count ?? group.items.count)
        return HStack(spacing: 6) {
            Text(group.title).font(.system(size: 12, weight: .semibold))
            Text(count).font(.mono(11, .medium))
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.dim)
        .padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 5)
        .background(SkillBrowseColors.groupHeader(palette))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.title), \(count)개")
        .accessibilityAddTraits(.isHeader)
    }
}
