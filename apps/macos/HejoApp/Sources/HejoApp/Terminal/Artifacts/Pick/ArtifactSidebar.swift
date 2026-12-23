import HejoCore
import SwiftUI

/// 왼쪽: GATES, 묶음, 모아 보기.
struct ArtifactSidebar: View {
    @Environment(\.palette) private var palette
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState

    static let width: CGFloat = 216

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                gates
                collections
                scopes
            }
            .padding(EdgeInsets(top: 2, leading: 2, bottom: 16, trailing: 2))
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: Self.width)
    }

    // MARK: GATES

    private var gates: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("GATES").padding(.top, 6)
            row("모든 게이트", count: model.counts.all, id: "gate.all", boxed: true,
                on: model.query.projectID == nil && model.query.collectionID == nil && model.query.scope == nil) { pick() }
            ForEach(model.gates) { gate in
                row(gate.name, code: gate.code, count: count(of: gate.id), id: "gate.\(gate.id)", boxed: true,
                    on: model.query.projectID == gate.id) { pick(project: gate.id) }
            }
            ForEach(Array(strays.enumerated()), id: \.offset) { index, stray in
                if let id = stray.projectID {
                    row(stray.name, count: stray.count, id: "gate.\(id)", boxed: true, on: model.query.projectID == id) { pick(project: id) }
                } else {
                    // 지워진 프로젝트는 id가 없어 거를 수 없다.
                    line(stray.name, count: stray.count, boxed: true, on: false)
                        .foregroundStyle(palette.dim)
                        .help("지워진 게이트예요")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(stray.name), 지워진 게이트, \(stray.count)개")
                        .accessibilityIdentifier("artifact.side.gate.gone.\(index)")
                }
            }
        }
    }

    private func count(of projectID: String) -> Int {
        model.counts.projects.first { $0.projectID == projectID }?.count ?? 0
    }

    /// 게이트 목록에 없는 프로젝트의 개수.
    private var strays: [ArtifactCounts.Project] {
        let known = Set(model.gates.map(\.id))
        return model.counts.projects.filter { $0.count > 0 && !($0.projectID.map(known.contains) ?? false) }
    }

    // MARK: 묶음

    private var collections: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                heading("묶음")
                Spacer(minLength: 0)
                Button { state.dialog = .newCollection(adding: []) } label: {
                    Image(systemName: "plus").font(.system(size: 13)).foregroundStyle(palette.ink).frame(width: 24, height: 24)
                }
                .buttonStyle(.hejo)
                .help("새 묶음").accessibilityLabel("새 묶음")
                .accessibilityIdentifier("artifact.side.collection.new")
            }
            .padding(.bottom, 4)
            ForEach(model.collections) { collection in
                row(collection.name, symbol: "folder", count: collection.count, id: "collection.\(collection.id)", boxed: false,
                    on: model.query.collectionID == collection.id) { pick(collection: collection.id) }
                    .contextMenu { ArtifactCollectionRowMenu(collection: collection, state: state) }
            }
        }
        .padding(.top, 16)
    }

    // MARK: 모아 보기

    private var scopes: some View {
        VStack(alignment: .leading, spacing: 2) {
            heading("모아 보기").padding(.bottom, 4)
            scope("고정한 것", "pin", .pinned, model.counts.pinned)
            scope("자동으로 갱신", "arrow.clockwise", .daily, model.counts.daily)
            scope("지운 것", "trash", .trash, model.counts.trash)
        }
        .padding(.top, 16)
    }

    private func scope(_ name: String, _ symbol: String, _ scope: ArtifactQuery.Scope, _ count: Int) -> some View {
        row(name, symbol: symbol, count: count, id: "scope.\(scope.rawValue)", boxed: false, on: model.query.scope == scope) {
            pick(scope: scope)
        }
    }

    // MARK: 고르기

    /// 셋 중 하나만 걸린다. 이미 걸린 것을 다시 누르면 풀린다. 종류·검색·정렬은 그대로 둔다.
    private func pick(project: String? = nil, collection: String? = nil, scope: ArtifactQuery.Scope? = nil) {
        var next = model.query
        next.projectID = next.projectID == project ? nil : project
        next.collectionID = next.collectionID == collection ? nil : collection
        next.scope = next.scope == scope ? nil : scope
        model.query = next
    }

    // MARK: 줄

    private func heading(_ text: String) -> some View {
        Text(text).font(.mono(12, .medium)).tracking(1.7).foregroundStyle(palette.dim)
            .padding(.horizontal, 4).frame(minHeight: 20)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(
        _ name: String, code: String? = nil, symbol: String? = nil, count: Int, id: String, boxed: Bool, on: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { line(name, code: code, symbol: symbol, count: count, boxed: boxed, on: on) }
            .buttonStyle(.hejo)
            .help(name)
            .accessibilityLabel("\(name), \(count)개")
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier("artifact.side.\(id)")
    }

    private func line(_ name: String, code: String? = nil, symbol: String? = nil, count: Int, boxed: Bool, on: Bool) -> some View {
        HStack(spacing: 8) {
            if let code {
                Text(code).font(.mono(11, .semibold))
                    .foregroundStyle(on ? TerminalPalette.amberInk : palette.ink)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(on ? ArtifactPickColor.action : palette.ink.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    .fixedSize()
            }
            if let symbol { Image(systemName: symbol).font(.system(size: 13)).frame(width: 16) }
            Text(name).font(.system(size: 13, weight: boxed ? .semibold : .medium)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Text("\(count)").font(.mono(12, .medium)).foregroundStyle(palette.dim).fixedSize()
        }
        .foregroundStyle(palette.ink)
        .padding(.horizontal, 12)
        .frame(height: boxed ? 44 : 36)
        .background(boxed || on ? palette.room : .clear, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(on ? palette.accent : boxed ? palette.line : .clear, lineWidth: 1.5))
    }
}

/// 묶음 줄의 오른쪽 클릭 메뉴.
struct ArtifactCollectionRowMenu: View {
    let collection: ArtifactCollection
    let state: ArtifactScreenState

    var body: some View {
        Button("이름 바꾸기") { state.dialog = .renameCollection(collection) }
            .accessibilityIdentifier("artifact.collection.rename")
        Button("지우기", role: .destructive) { state.dialog = .deleteCollection(collection) }
            .accessibilityIdentifier("artifact.collection.delete")
    }
}
