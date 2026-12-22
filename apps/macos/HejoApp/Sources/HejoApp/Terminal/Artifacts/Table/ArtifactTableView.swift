import AppKit
import Observation
import SwiftUI

/// 종이 위의 표. `sheet`면 엑셀처럼 줄 번호와 열 글자를 붙인다. 칸을 고르면 '이 부분 고치기'가 뜬다.
/// 문서 보기처럼 스스로 스크롤하므로 남는 자리를 채워 준다.
struct ArtifactTableView: View {
    let table: ArtifactTable
    var zoom = 100
    var sheet = false
    var onQuote: ((String) -> Void)?
    var pasteboard = NSPasteboard.general

    var body: some View {
        ArtifactTablePane(table: table, style: ArtifactGridStyle(sheet: sheet, zoom: zoom), onQuote: onQuote, pasteboard: pasteboard)
    }
}

/// 칸을 눌러 고친다. `text`는 CSV 원문이고, 고치지 않은 칸은 그대로 남는다.
struct ArtifactTableEditor: View {
    @Environment(\.palette) private var palette
    @Binding var text: String
    var zoom = 100
    var pasteboard = NSPasteboard.general
    @Local private var tools = ArtifactTableTools()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                button("줄 추가", "plus", .rowBelow, id: "addRow")
                button("줄 지우기", "minus", .deleteRows, id: "deleteRow")
                Rectangle().fill(palette.line).frame(width: 1, height: 16).padding(.horizontal, 4)
                button("열 추가", "plus", .columnRight, id: "addColumn")
                button("열 지우기", "minus", .deleteColumns, id: "deleteColumn")
            }
            .padding(.top, 12)
            ArtifactTableEditorPane(text: $text, style: ArtifactGridStyle(sheet: false, zoom: zoom), pasteboard: pasteboard, tools: tools)
        }
    }

    private func button(_ title: String, _ symbol: String, _ change: ArtifactGridChange, id: String) -> some View {
        Button { tools.grid?.perform(change) } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
                Text(title).font(.system(size: 12))
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(palette.room, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(palette.line, lineWidth: 1))
        }
        .buttonStyle(.hejo)
        .fixedSize()
        .disabled(!tools.allowed.contains(change))
        .help(change.title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("artifact.table.\(id)")
    }
}

/// 단추 줄과 표를 잇는다.
@MainActor @Observable
final class ArtifactTableTools {
    var allowed: Set<ArtifactGridChange> = [.rowBelow, .columnRight]
    @ObservationIgnored weak var grid: ArtifactGridEditorView?

    func update() {
        guard let grid else { return }
        let now = Set(ArtifactGridChange.allCases.filter(grid.canPerform))
        if now != allowed { allowed = now }
    }
}

private struct ArtifactTablePane: NSViewRepresentable {
    let table: ArtifactTable
    let style: ArtifactGridStyle
    let onQuote: ((String) -> Void)?
    let pasteboard: NSPasteboard

    func makeNSView(context: Context) -> ArtifactGridPane {
        ArtifactGridPane(grid: ArtifactGridView(frame: .zero), bar: ArtifactGridBar())
    }

    func updateNSView(_ pane: ArtifactGridPane, context: Context) {
        let hadQuote = pane.grid.onQuote != nil
        pane.grid.onQuote = onQuote
        pane.grid.pasteboard = pasteboard
        if pane.grid.table != table { pane.grid.selection = nil }
        pane.show(table, style: style)
        if hadQuote != (onQuote != nil) { pane.updateBar() }
    }
}

private struct ArtifactTableEditorPane: NSViewRepresentable {
    @Binding var text: String
    let style: ArtifactGridStyle
    let pasteboard: NSPasteboard
    let tools: ArtifactTableTools

    func makeNSView(context: Context) -> ArtifactGridPane {
        let grid = ArtifactGridEditorView(frame: .zero)
        tools.grid = grid
        grid.onSelection = { [weak tools] in tools?.update() }
        return ArtifactGridPane(grid: grid)
    }

    func updateNSView(_ pane: ArtifactGridPane, context: Context) {
        guard let grid = pane.grid as? ArtifactGridEditorView else { return }
        grid.pasteboard = pasteboard
        grid.onChange = { text = $0 }
        grid.load(text, style: style)
    }
}
