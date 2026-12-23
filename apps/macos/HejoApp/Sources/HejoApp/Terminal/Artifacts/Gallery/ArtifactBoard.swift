import HejoCore
import SwiftUI

/// 출발 안내판 모양의 목록. 두 테마 모두 검은 판이다.
struct ArtifactBoard: View {
    let items: [Artifact]
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let now: Date
    let width: CGFloat
    /// 방향키가 와 있는 줄.
    var cursor: String?
    let press: (String) -> Void

    var body: some View {
        let columns = ArtifactBoardColumn.visible(width: width)
        LazyVStack(spacing: 0) {
            header(columns)
            ForEach(items) { item in
                ArtifactBoardRow(artifact: item, model: model, state: state, now: now, columns: columns, focused: cursor == item.id) { press(item.id) }
            }
        }
        .background(TerminalPalette.boardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func header(_ columns: [ArtifactBoardColumn]) -> some View {
        HStack(spacing: 0) {
            Text("FLIGHT").padding(.horizontal, 12).frame(width: ArtifactBoardColumn.flightWidth, alignment: .leading)
            Text("제목").padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(columns, id: \.self) { column in
                Text(column.title).padding(.horizontal, 12).frame(width: column.width, alignment: .leading)
            }
            Color.clear.frame(width: ArtifactBoardColumn.menuWidth, height: 1)
        }
        .font(.mono(11, .medium)).tracking(1.1).foregroundStyle(Color(hex: 0x8D95A3)).lineLimit(1)
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: 0x1F252E)).frame(height: 1) }
        .accessibilityHidden(true)
    }
}

private struct ArtifactBoardRow: View {
    @Environment(\.palette) private var palette
    let artifact: Artifact
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let now: Date
    let columns: [ArtifactBoardColumn]
    let focused: Bool
    let press: () -> Void
    @Local private var hovered = false

    var body: some View {
        let picked = model.selection?.contains(artifact.id)
        Button(action: press) {
            HStack(spacing: 0) {
                Text(artifact.flightCode).font(.mono(13, .medium)).foregroundStyle(TerminalPalette.boardAmber)
                    .padding(.horizontal, 12).frame(width: ArtifactBoardColumn.flightWidth, alignment: .leading)
                title.padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(columns, id: \.self) { column in
                    cell(column).padding(.horizontal, 12).frame(width: column.width, alignment: .leading)
                }
                Color.clear.frame(width: ArtifactBoardColumn.menuWidth, height: 1)
            }
            .font(.system(size: 13)).foregroundStyle(TerminalPalette.boardFlightInk).lineLimit(1)
            .frame(height: 44)
            .background(picked == true ? Color(hex: 0x2B2413) : hovered ? TerminalPalette.boardTile : .clear)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: 0x161B22)).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.hejo(.row))
        .accessibilityLabel(artifact.spokenSummary(model: model, now: now))
        .accessibilityAddTraits(picked == true ? .isSelected : [])
        .accessibilityIdentifier("artifact.row.open.\(artifact.id)")
        .overlay(alignment: .trailing) {
            Group {
                if let picked {
                    ArtifactTick(picked: picked)
                } else {
                    ArtifactMoreButton(artifact: artifact, model: model, state: state, identifier: "artifact.row.more.\(artifact.id)")
                }
            }
            .frame(width: ArtifactBoardColumn.menuWidth)
        }
        .overlay {
            if focused { RoundedRectangle(cornerRadius: 6).strokeBorder(TerminalPalette.boardAmber, lineWidth: 2).allowsHitTesting(false) }
        }
        .onHover { hovered = $0 }
        .contextMenu { ArtifactItemMenu(artifact: artifact, model: model, state: state) }
    }

    private var title: some View {
        HStack(spacing: 6) {
            if artifact.pinned { Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(TerminalPalette.boardAmber) }
            if artifact.isUnread { Circle().fill(TerminalPalette.boardBlue).frame(width: 7, height: 7) }
            Text(artifact.title).fontWeight(.semibold).foregroundStyle(Color(hex: 0xF3F0E6)).layoutPriority(1).help(artifact.title)
            if let match = artifact.match {
                ArtifactSnippetText(match: match, query: model.query.search, ink: Color(hex: 0x8D95A3),
                                    mark: TerminalPalette.boardAmber.opacity(0.4))
            }
        }
    }

    @ViewBuilder private func cell(_ column: ArtifactBoardColumn) -> some View {
        switch column {
        case .kind: Text(artifact.kind.name)
        case .gate: Text(artifact.projectName)
        case .person:
            HStack(spacing: 6) {
                AvatarView(profile: artifact.profile, name: model.personName(artifact.profile), size: 16)
                Text(model.personName(artifact.profile))
            }
        case .date: Text(ArtifactDate.text(artifact.updatedAt, now: now))
        case .tail: Text(ArtifactGalleryRules.tail(artifact))
        }
    }
}
