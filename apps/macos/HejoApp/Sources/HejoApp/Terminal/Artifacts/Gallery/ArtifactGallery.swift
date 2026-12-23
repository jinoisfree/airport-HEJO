import HejoCore
import SwiftUI

/// 도구줄 아래의 목록: 연결 띠, 벨트, 카드 또는 출발 안내판, 빈 상태.
struct ArtifactGallery: View {
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    /// 시험이 정하는 '지금'. 앱은 넣지 않고 1분마다 새로 읽는다.
    var now: Date?

    var body: some View {
        GeometryReader { proxy in
            if let now {
                ArtifactGalleryPage(model: model, state: state, now: now, width: proxy.size.width)
            } else {
                TimelineView(.everyMinute) { timeline in
                    ArtifactGalleryPage(model: model, state: state, now: timeline.date, width: proxy.size.width)
                }
            }
        }
    }
}

private struct ArtifactGalleryPage: View {
    @Environment(\.palette) private var palette
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let now: Date
    let width: CGFloat
    /// 이미 본 짐. 거르기를 바꿨다 돌아온 것은 새로 도착한 것이 아니다.
    @Local private var seenBags: Set<String> = []
    @Local private var beltRun = 0

    private static let top = "artifact.gallery.top"
    private static let inset: CGFloat = 4

    var body: some View {
        let belt = model.belt
        let content = ArtifactGalleryRules.body(
            phase: model.phase, query: model.query, hasItems: !model.items.isEmpty, hasBelt: !belt.isEmpty, trash: model.counts.trash)
        let sections = ArtifactGalleryRules.sections(model.items, sort: model.query.sort, hasMore: model.hasMore, now: now)
        ScrollViewReader { scroll in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(Self.top)
                    if content != .unsupported {
                        warnings(hasContent: content == .items || !belt.isEmpty)
                        if !belt.isEmpty {
                            ArtifactClaim(model: model, state: state, now: now, run: beltRun).padding(.bottom, 20)
                        }
                    }
                    if content == .items {
                        ArtifactShelf(model: model, state: state, sections: sections, now: now, width: width - Self.inset * 2, scroll: scroll)
                    } else {
                        placeholder(content)
                    }
                }
                .padding(.horizontal, Self.inset).padding(.top, 4)
                // 고르기 막대가 마지막 줄을 가리지 않게 한다.
                .padding(.bottom, 90)
                .modifier(ArtifactEndLoader(model: model))
            }
            .onChange(of: model.query) { scroll.scrollTo(Self.top, anchor: .top) }
        }
        .onAppear { seenBags.formUnion(ArtifactGalleryRules.bagKeys(belt)) }
        .onChange(of: ArtifactGalleryRules.bagKeys(belt)) { _, keys in
            let arrived = !keys.isSubset(of: seenBags)
            seenBags.formUnion(keys)
            // 아직 움직이지 않은 벨트는 나타나면서 스스로 움직인다.
            guard arrived, state.beltPlayed else { return }
            state.beltPlayed = false
            beltRun += 1
        }
    }

    // MARK: 띠

    @ViewBuilder private func warnings(hasContent: Bool) -> some View {
        if model.phase == .offline {
            strip("연결이 끊겨 새 결과물을 받지 못해요. 이미 불러온 것은 볼 수 있어요.", action: "다시 연결", identifier: "artifact.notice.reconnect") {
                await model.reconnect()
            }
        }
        if case .failed(let message) = model.phase, hasContent {
            strip(message.isEmpty ? "결과물을 불러오지 못했어요" : message, action: "다시 시도", identifier: "artifact.notice.retry") {
                await model.refresh()
            }
        }
        if model.query.scope == .trash { strip("지운 결과물은 30일 뒤 완전히 사라져요.") }
    }

    private func strip(_ text: String, action: String? = nil, identifier: String = "",
                       perform: @escaping @MainActor () async -> Void = {}) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.system(size: 13)).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let action {
                Button { Task { await perform() } } label: {
                    Text(action).font(.system(size: 13, weight: .semibold)).underline().foregroundStyle(palette.ink)
                }
                .buttonStyle(.hejo).fixedSize().accessibilityIdentifier(identifier)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(palette.room, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.line, lineWidth: 1))
        .padding(.bottom, 14)
    }

    // MARK: 빈 상태

    @ViewBuilder private func placeholder(_ content: ArtifactGalleryBody) -> some View {
        switch content {
        case .items, .blank: EmptyView()
        case .loading:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("결과물을 불러오는 중이에요").font(.system(size: 13)).foregroundStyle(palette.dim)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 60)
        case .unsupported:
            box("이 서버는 아직 아티팩트를 몰라요. HEJO 플러그인을 업데이트하면 보여요.")
        case .failed(let message):
            box(message, button: "다시 시도", identifier: "artifact.empty.retry") { Task { await model.refresh() } }
        case .empty:
            box("대화에서 만든 결과물이 여기로 나옵니다", "직원에게 “표로 비교해 줘”처럼 부탁하거나 여기서 바로 만들어 보세요.",
                button: "새로 만들기", identifier: "artifact.empty.create") { state.dialog = .create }
        case .noMatch:
            box("조건에 맞는 결과물이 없어요", "검색어나 고른 조건을 바꿔 보세요.", button: "조건 지우기", identifier: "artifact.empty.reset") {
                model.query = ArtifactQuery(sort: model.query.sort)
            }
        case .trashEmpty:
            box("지운 결과물이 없어요")
        }
    }

    private func box(_ title: String, _ detail: String? = nil, button: String? = nil, identifier: String = "",
                     action: @escaping () -> Void = {}) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.ink)
            if let detail { Text(detail).font(.system(size: 13)).foregroundStyle(palette.dim).frame(maxWidth: 420) }
            if let button {
                Button(action: action) { ArtifactOutlineLabel(title: button) }
                    .buttonStyle(.hejo).padding(.top, 10).accessibilityIdentifier(identifier)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 44)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
    }
}

// MARK: 카드와 줄

/// 카드 격자나 안내판. 초점은 여기 하나이고 방향키로 그 안의 것을 옮겨 다닌다(아직 그려지지 않은 카드로도 갈 수 있다).
private struct ArtifactShelf: View {
    @Environment(\.palette) private var palette
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let sections: [ArtifactGallerySection]
    let now: Date
    let width: CGFloat
    let scroll: ScrollViewProxy
    @FocusState private var focused: Bool
    @Local private var cursor: String?

    var body: some View {
        let shown = focused ? cursor : nil
        Group {
            if state.board {
                ArtifactBoard(items: sections.flatMap(\.items), model: model, state: state, now: now, width: width, cursor: shown) { press($0) }
            } else {
                grid(shown)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onChange(of: focused) { _, focused in
            if focused, !sections.contains(where: { $0.items.contains { $0.id == cursor } }) { cursor = sections.first?.items.first?.id }
        }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { key($0) }
    }

    private func grid(_ shown: String?) -> some View {
        let columns = ArtifactGalleryRules.columnCount(width: width)
        let item = GridItem(.flexible(minimum: 0), spacing: ArtifactGalleryRules.cardSpacing, alignment: .top)
        return LazyVGrid(columns: Array(repeating: item, count: columns), alignment: .leading, spacing: 22) {
            ForEach(sections) { section in
                Section {
                    ForEach(section.items) { artifact in
                        ArtifactCard(artifact: artifact, model: model, state: state, now: now, focused: shown == artifact.id) { press(artifact.id) }
                    }
                } header: {
                    if let title = section.title {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.ink)
                            if let count = section.count { Text("\(count)").font(.mono(12, .medium)).foregroundStyle(palette.dim) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 2).padding(.bottom, -12)
                        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                    }
                }
            }
        }
    }

    private func press(_ id: String) {
        cursor = id
        ArtifactGalleryPress.press(id, model: model)
    }

    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
        let direction: ArtifactGalleryRules.Direction
        switch press.key {
        case .upArrow: direction = .up
        case .downArrow: direction = .down
        case .leftArrow where !state.board: direction = .left
        case .rightArrow where !state.board: direction = .right
        case .return:
            guard let cursor, sections.contains(where: { $0.items.contains { $0.id == cursor } }) else { return .ignored }
            self.press(cursor)
            return .handled
        default: return .ignored
        }
        let rows = ArtifactGalleryRules.rows(sections, columns: state.board ? 1 : ArtifactGalleryRules.columnCount(width: width))
        guard let next = ArtifactGalleryRules.step(from: cursor, direction, rows: rows) else { return .ignored }
        cursor = next
        scroll.scrollTo(next)
        return .handled
    }
}

// MARK: 더 읽기

/// 끝이 가까워지면 다음 쪽을 한 번 부른다. 실패했으면 끝에서 멀어졌다 돌아오거나 다시 연결됐을 때 또 부른다.
private struct ArtifactEndLoader: ViewModifier {
    let model: any ArtifactScreenModel
    @Local private var near = false
    @Local private var asking = false
    /// 마지막으로 부른 때의 끝 항목.
    @Local private var askedAt: String?

    private struct Moment: Equatable {
        var ready: Bool
        var asking: Bool
        var last: String?
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Bool.self) { proxy in
                guard let visible = proxy.bounds(of: .scrollView) else { return false }
                return visible.maxY + 600 >= proxy.size.height
            } action: { near = $0 }
            .onChange(of: Moment(ready: near && model.hasMore && model.phase == .ready, asking: asking, last: model.items.last?.id),
                      initial: true) { _, moment in
                guard moment.ready else { askedAt = nil; return }
                guard !moment.asking, let last = moment.last, last != askedAt else { return }
                askedAt = last
                asking = true
                Task {
                    await model.loadMore()
                    asking = false
                }
            }
    }
}
