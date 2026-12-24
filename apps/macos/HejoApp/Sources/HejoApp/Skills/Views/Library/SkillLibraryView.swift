// 설치됨: 거르기 칸과 가운데 칸(찾기·업데이트·새로 만들기·가르치기·목록).
import SwiftUI

struct SkillLibraryView: View {
    let state: SkillLibraryState
    let send: SkillSend
    @Environment(\.palette) private var palette
    /// 찾기 칸의 글. 한글 조합 중에 바깥 값으로 덮어쓰지 않도록 화면이 들고, 바뀔 때만 모델에 알린다.
    @Local private var query: String
    /// 모델에 보낸 글. 조합 중인 글자까지 들어 있어 `query`와 다를 수 있다.
    @Local private var sentQuery: String

    init(state: SkillLibraryState, send: @escaping SkillSend) {
        self.state = state
        self.send = send
        _query = Local(wrappedValue: state.query)
        _sentQuery = Local(wrappedValue: state.query)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            filters.frame(width: 192)
            VStack(spacing: 10) {
                toolbar
                updateBar
                if let error = state.error, !error.isEmpty { errorLine(error) }
                list
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: state.query) { _, new in
            guard new != sentQuery else { return }
            sentQuery = new
            query = new
        }
    }

    private func sendQuery(_ text: String) {
        guard text != sentQuery else { return }
        sentQuery = text
        send(.setLibraryQuery(text))
    }

    // MARK: 왼쪽 거르기 칸

    private var filters: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(state.filters) { facet in
                    let current = facet.id == state.filter
                    Button { send(.selectFilter(facet.id)) } label: {
                        HStack(spacing: 6) {
                            Text(facet.label)
                                .font(.system(size: 13, weight: current ? .semibold : .regular))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(facet.count)").font(.mono(11, .medium)).foregroundStyle(palette.dim)
                        }
                        .foregroundStyle(current ? SkillLibraryStyle.accentInk(palette) : palette.ink)
                        .padding(.horizontal, 9)
                        .frame(minHeight: 27)
                        .background(current ? palette.accent.opacity(0.14) : .clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.hejo(.row))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .accessibilityLabel("\(facet.label) \(facet.count)개")
                    .accessibilityAddTraits(current ? .isSelected : [])
                    .accessibilityIdentifier("skill.library.filter.\(facet.id.isEmpty ? "all" : facet.id)")
                }
                Rectangle().fill(palette.line2).frame(height: 1).padding(.horizontal, 4).padding(.vertical, 7)
                Text(state.staffName.isEmpty ? "스위치를 끄면 직원이 그 스킬을 쓰지 않아요." : "스위치를 끄면 \(state.staffName) 직원이 그 스킬을 쓰지 않아요.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 9)
            }
            .padding(8)
        }
        .scrollIndicators(.hidden)
        .frame(maxHeight: .infinity)
        .background(palette.room, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.line, lineWidth: 1.5))
    }

    // MARK: 가운데 위

    private var toolbar: some View {
        HStack(spacing: 8) {
            SkillInputField(kind: .singleLine, label: "설치된 것에서 찾기", text: $query, showsLabel: false,
                            placeholder: "설치된 것에서 찾기", accessibilityID: "skill.library.search",
                            symbol: "magnifyingglass",
                            onCancel: {
                                query = ""
                                sendQuery("")
                            },
                            onLiveText: sendQuery)
                .frame(minWidth: 120, maxWidth: .infinity)
            Button { send(.openCreate) } label: { SkillLibraryPill(title: "새로 만들기", symbol: "plus") }
                .buttonStyle(.hejo)
                .help("직원이 쓸 스킬을 직접 적어 만들어요")
                .accessibilityLabel("새로 만들기")
                .accessibilityIdentifier("skill.library.create")
            Button { send(.openTeach) } label: { SkillLibraryPill(title: "직원에게 가르치기", symbol: "graduationcap") }
                .buttonStyle(.hejo)
                .help("폴더, 주소, 글을 주고 직원이 스킬로 익히게 해요")
                .accessibilityLabel("직원에게 가르치기")
                .accessibilityIdentifier("skill.library.teach")
        }
    }

    private var updateBar: some View {
        let busy = state.updates == .checking || state.updates == .updating
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.updateText(state.updates))
                    .font(.system(size: 12.5))
                    .foregroundStyle(isUpdateFailure ? SkillLibraryStyle.error(palette) : palette.ink)
                    .lineLimit(2)
                if updateCount > 0 {
                    Text("직접 고친 스킬은 건너뛰어요").font(.system(size: 11.5)).foregroundStyle(palette.dim).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("skill.library.updates.status")
            Button { send(.checkUpdates) } label: {
                SkillLibraryPill(title: isUpdateFailure ? "다시 확인" : "업데이트 확인",
                                 symbol: "arrow.clockwise", busy: state.updates == .checking)
            }
            .buttonStyle(.hejo)
            .disabled(busy)
            .help(busy ? Self.updateText(state.updates) : "장터에서 받은 스킬에 새 판이 있는지 봐요")
            .accessibilityLabel(isUpdateFailure ? "업데이트 다시 확인" : "업데이트 확인")
            .accessibilityIdentifier("skill.library.checkUpdates")
            if updateCount > 0 || state.updates == .updating {
                Button { send(.updateAll) } label: {
                    SkillLibraryPill(title: updateCount > 0 ? "모두 업데이트 \(updateCount)" : "업데이트 중",
                                     symbol: "arrow.down.circle", busy: state.updates == .updating)
                }
                .buttonStyle(.hejo)
                .disabled(busy)
                .help(busy ? Self.updateText(state.updates) : "새 판이 있는 스킬을 한꺼번에 받아요. 직접 고친 스킬은 건너뛰어요")
                .accessibilityLabel(updateCount > 0 ? "모두 업데이트 \(updateCount)개" : "업데이트 중")
                .accessibilityIdentifier("skill.library.updateAll")
            }
        }
        .frame(minHeight: 32)
    }

    private var updateCount: Int {
        if case .checked(let count) = state.updates { return max(0, count) }
        return 0
    }

    private var isUpdateFailure: Bool {
        if case .failed = state.updates { return true }
        return false
    }

    static func updateText(_ updates: SkillUpdateState) -> String {
        switch updates {
        case .unknown: "새 판이 있는지 아직 확인하지 않았어요"
        case .checking: "새 판이 있는지 확인하는 중이에요"
        case .checked(let count): count > 0 ? "새 판이 \(count)개 있어요" : "모두 최신이에요"
        case .updating: "업데이트하는 중이에요"
        // 모델이 완성된 문장을 준다. 비었을 때만 기본 문구를 쓴다.
        case .failed(let reason): reason.isEmpty ? "업데이트를 확인하지 못했어요" : reason
        }
    }

    private func errorLine(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
            Text(text).font(.system(size: 12.5)).lineLimit(2)
            Spacer(minLength: 0)
        }
        .foregroundStyle(SkillLibraryStyle.error(palette))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("skill.library.error")
    }

    // MARK: 목록

    private var list: some View {
        Group {
            if !state.groups.isEmpty {
                rows
            } else {
                switch state.phase {
                case .idle, .loading:
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("불러오는 중이에요").font(.system(size: 13)).foregroundStyle(palette.dim)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("skill.library.loading")
                case .failed(let reason):
                    notice(title: "스킬 목록을 불러오지 못했어요", detail: reason, id: "skill.library.failed") {
                        Button { send(.reload) } label: { SkillLibraryPill(title: "다시 확인", symbol: "arrow.clockwise") }
                            .buttonStyle(.hejo)
                            .accessibilityLabel("다시 확인")
                            .accessibilityIdentifier("skill.library.reload")
                    }
                case .ready:
                    if state.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        notice(title: "여기에 해당하는 스킬이 없어요",
                               detail: "둘러보기에서 설치하거나 새로 만들어 보세요.", id: "skill.library.empty") { EmptyView() }
                    } else {
                        notice(title: "찾는 스킬이 없어요", detail: "다른 낱말로 찾아보세요.", id: "skill.library.noMatch") { EmptyView() }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.room, in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.line, lineWidth: 1.5))
    }

    private var rows: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(state.groups) { group in
                    Section {
                        ForEach(group.items) { item in
                            SkillLibraryRow(item: item, selected: item.id == state.selectedID,
                                            translates: state.language == .korean, send: send)
                                .padding(.horizontal, 6)
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text(group.title).font(.system(size: 12, weight: .semibold))
                            Text("\(group.items.count)").font(.mono(11, .medium))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(palette.dim)
                        .padding(.horizontal, 16)
                        .padding(.top, 9)
                        .padding(.bottom, 5)
                        .background(SkillLibraryStyle.groupHeader(palette))
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .padding(.bottom, 6)
        }
    }

    private func notice<Extra: View>(title: String, detail: String, id: String, @ViewBuilder extra: () -> Extra) -> some View {
        VStack(spacing: 4) {
            VStack(spacing: 4) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.ink)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 13)).foregroundStyle(palette.dim).multilineTextAlignment(.center)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(id)
            extra().padding(.top, 10)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
