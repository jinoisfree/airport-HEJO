import HejoCore
import SwiftUI

/// 목록 위: 제목, 검색칸, 새로 만들기, 종류 탭, 정렬, 선택, 보기 전환.
struct ArtifactToolbar: View {
    @Environment(\.palette) private var palette
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    /// 칸에 보이는 글. 한도를 넘은 글은 여기에만 있고 검색하지 않는다.
    @Local private var search = ""
    @Local private var searching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            head
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { kinds(11); Spacer(minLength: 8); tools }
                HStack(spacing: 4) { kinds(8); Spacer(minLength: 8); tools }
                VStack(alignment: .leading, spacing: 6) {
                    ArtifactPickFlow(spacing: 2) { kindTabs(8) }.padding(.leading, -4)
                    HStack(spacing: 4) { Spacer(minLength: 0); tools }
                }
            }
        }
        .foregroundStyle(palette.ink)
        .font(.system(size: 13))
    }

    // MARK: 첫 줄

    private var head: some View {
        HStack(spacing: 12) {
            Text("아티팩트").font(.system(size: 20, weight: .bold)).fixedSize().accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            searchField.frame(minWidth: 120, maxWidth: 300).layoutPriority(1)
            Button { state.dialog = .create } label: {
                Text("+ 새로 만들기").font(.system(size: 13, weight: .bold)).foregroundStyle(TerminalPalette.amberInk)
                    .padding(.horizontal, 14).frame(height: 34)
                    .background(ArtifactPickColor.action, in: RoundedRectangle(cornerRadius: 9))
                    .fixedSize()
            }
            .buttonStyle(.hejo)
            .disabled(cannotCreate).opacity(cannotCreate ? 0.4 : 1)
            .accessibilityLabel("새로 만들기")
            .accessibilityIdentifier("artifact.toolbar.create")
        }
    }

    private var cannotCreate: Bool { model.phase == .offline || model.phase == .unsupported }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(palette.dim).accessibilityHidden(true)
            ArtifactPickInput(
                text: search, placeholder: "제목, 내용, 편명, 직원", label: "아티팩트 검색", identifier: "artifact.toolbar.search",
                focusRequest: state.searchFocusRequest,
                onChange: change, onFocus: { searching = $0 }, onCancel: { change("") })
            let over = max(0, ArtifactLimits.count(search) - ArtifactLimits.search)
            if over > 0 {
                Text("\(over.formatted())자 넘음").font(.system(size: 11)).foregroundStyle(TerminalPalette.error).fixedSize()
                    .help("검색어는 \(ArtifactLimits.search)자까지 쓸 수 있어요.")
                    .accessibilityIdentifier("artifact.toolbar.search.over")
            }
            if !search.isEmpty {
                Button { change("") } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(palette.dim).frame(width: 18, height: 18)
                }
                .buttonStyle(.hejo)
                .help("검색어 지우기").accessibilityLabel("검색어 지우기")
                .accessibilityIdentifier("artifact.toolbar.search.clear")
            }
        }
        .padding(.horizontal, 11).frame(height: 34)
        .background(palette.room, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(searching ? palette.accent : palette.line, lineWidth: 1))
        .onAppear { search = model.query.search }
        // 다른 곳에서 거르기를 비웠을 때 따라간다.
        .onChange(of: model.query.search) { _, new in if new != search { search = new } }
    }

    private func change(_ text: String) {
        search = text
        if ArtifactLimits.count(text) <= ArtifactLimits.search, model.query.search != text { model.query.search = text }
    }

    // MARK: 둘째 줄

    private func kinds(_ inset: CGFloat) -> some View {
        HStack(spacing: 2) { kindTabs(inset) }.padding(.leading, -4)
    }

    @ViewBuilder private func kindTabs(_ inset: CGFloat) -> some View {
        kind(nil, "전체", model.counts.all, inset)
        ForEach(ArtifactKind.listed, id: \.self) { kind($0, $0.name, model.counts.kinds[$0.rawValue] ?? 0, inset) }
    }

    private func kind(_ kind: ArtifactKind?, _ name: String, _ count: Int, _ inset: CGFloat) -> some View {
        let on = model.query.kind == kind
        return Button { model.query.kind = kind } label: {
            HStack(spacing: 3) {
                Text(name).font(.system(size: 13, weight: on ? .semibold : .regular))
                Text("\(count)").font(.mono(12, .medium))
            }
            .foregroundStyle(on ? palette.ink : palette.dim)
            .padding(.horizontal, inset).frame(height: 30)
            .background(palette.ink.opacity(on ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 7))
            .fixedSize()
        }
        .buttonStyle(.hejo)
        .accessibilityLabel("\(name), \(count)개")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("artifact.toolbar.kind.\(kind?.rawValue ?? "all")")
    }

    private var tools: some View {
        HStack(spacing: 4) {
            Menu { ArtifactSortMenu(model: model) } label: {
                HStack(spacing: 6) {
                    Text(model.query.sort.name)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .padding(.horizontal, 8).frame(height: 32)
            }
            .menuStyle(.button).buttonStyle(.hejo).menuIndicator(.hidden).fixedSize()
            .help("정렬").accessibilityLabel("정렬, \(model.query.sort.name)")
            .accessibilityIdentifier("artifact.toolbar.sort")

            Button { model.selection = model.selection == nil ? [] : nil } label: {
                Text(model.selection == nil ? "선택" : "선택 끝내기").padding(.horizontal, 8).frame(height: 32).fixedSize()
            }
            .buttonStyle(.hejo)
            .accessibilityIdentifier("artifact.toolbar.select")

            HStack(spacing: 0) {
                view("카드로 보기", "square.grid.2x2", board: false)
                view("목록으로 보기", "list.bullet", board: true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.line, lineWidth: 1).allowsHitTesting(false))
        }
    }

    private func view(_ name: String, _ symbol: String, board: Bool) -> some View {
        let on = state.board == board
        return Button { state.board = board } label: {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 32, height: 30)
                .background(palette.ink.opacity(on ? 0.13 : 0))
        }
        .buttonStyle(.hejo)
        .help(name).accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("artifact.toolbar.view.\(board ? "board" : "cards")")
    }
}

/// 정렬 메뉴의 내용.
struct ArtifactSortMenu: View {
    let model: any ArtifactScreenModel

    var body: some View {
        ForEach(ArtifactQuery.Sort.allCases, id: \.self) { sort in
            Toggle(sort.name, isOn: Binding(get: { model.query.sort == sort }, set: { _ in model.query.sort = sort }))
                .accessibilityIdentifier("artifact.sort.\(sort.rawValue)")
        }
    }
}

private extension ArtifactQuery.Sort {
    var name: String {
        switch self {
        case .recent: "최신순"
        case .oldest: "오래된순"
        case .title: "이름순"
        }
    }
}
