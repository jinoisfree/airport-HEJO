import AppKit
import HejoCore
import SwiftUI

/// 비교 화면. 문서와 표는 종이에, 웹페이지와 그림은 코드로 보인다. 스크롤은 이 뷰가 한다.
struct ArtifactDiffView: View {
    let kind: ArtifactKind
    let old: String
    let new: String
    var zoom: Int

    @Environment(\.palette) private var palette
    @Local private var shown: (input: ArtifactDiffInput, page: ArtifactDiffPage)? = nil

    init(kind: ArtifactKind, old: String, new: String, zoom: Int = 100) {
        self.kind = kind
        self.old = old
        self.new = new
        self.zoom = zoom
    }

    var body: some View {
        let input = ArtifactDiffInput(kind: kind, old: old, new: new)
        Group {
            // 판을 바꾼 직후 앞 판의 비교를 보이지 않는다.
            if let shown, shown.input == input {
                page(shown.page)
            } else {
                ProgressView().controlSize(.small).accessibilityLabel("두 판을 비교하는 중")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: input) {
            let page = await Task.detached(priority: .userInitiated) { ArtifactDiffPage(input) }.value
            // 그 사이 판을 바꿨으면 늦은 결과를 버린다.
            guard !Task.isCancelled else { return }
            shown = (input, page)
        }
    }

    @ViewBuilder private func page(_ page: ArtifactDiffPage) -> some View {
        switch page {
        case .same:
            Text("두 판의 내용이 같아요")
                .font(.system(size: 14))
                .foregroundStyle(palette.dim)
                .accessibilityIdentifier("artifact.diff.same")
        case .document(let text):
            ArtifactAttributedView(text: text.value, zoom: zoom)
        case .table(let table, let widths):
            ArtifactTableDiffPage(table: table, widths: widths, scale: CGFloat(zoom) / 100)
        case .code(let lines):
            ArtifactCodeDiffPage(lines: lines, scale: CGFloat(zoom) / 100)
        }
    }
}

struct ArtifactDiffInput: Equatable, Sendable {
    var kind: ArtifactKind
    var old: String
    var new: String
}

/// 화면에 올릴 준비가 끝난 비교. 바깥 작업에서 만든다.
enum ArtifactDiffPage: Sendable {
    /// 만든 뒤 바꾸지 않는 서식 글.
    struct RichText: @unchecked Sendable { let value: NSAttributedString }

    case same
    case document(RichText)
    case table(ArtifactTableDiff, widths: [CGFloat])
    case code([ArtifactCodeDiff.Line])

    init(_ input: ArtifactDiffInput) {
        let result = ArtifactDiff.result(kind: input.kind, old: input.old, new: input.new)
        guard result.count != ArtifactDiffCount() else {
            self = .same
            return
        }
        switch result {
        case .document(let pieces): self = .document(RichText(value: NSAttributedString(attributedString: ArtifactDiffText.make(pieces))))
        case .table(let table): self = .table(table, widths: DiffColumns.widths(table))
        case .code(let lines): self = .code(lines)
        }
    }
}

// MARK: 종이

private enum DiffInk {
    static let ink = Color(hex: ArtifactPaper.ink)
    static let dim = Color(hex: ArtifactPaper.dim)
    static let rule = Color(hex: ArtifactPaper.rule)
    static let added = Color(hex: ArtifactPaper.addedFill)
    static let removed = Color(hex: ArtifactPaper.removedFill)
    /// 붉은 바탕 위의 지운 글자(시안 `.sheet del`).
    static let removedText = Color(hex: 0x7C3A34)

    static func ground(_ change: ArtifactDiffChange) -> Color {
        switch change {
        case .same: .clear
        case .added: added
        case .removed: removed
        }
    }
}

/// 가운데 놓인 종이 한 장과 스크롤. 문서·표 보기처럼 종이 폭은 창에 맞춘 뒤 배율을 곱하고, 창보다 넓어지면 옆으로도 스크롤한다.
private struct DiffPaper<Content: View>: View {
    let scale: CGFloat
    var minWidth: CGFloat = 0
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { proxy in
            let room = proxy.size.width - 48
            let width = max(min(ArtifactPaper.width, max(240, room)) * scale, minWidth)
            ScrollView(width > room ? [.vertical, .horizontal] : .vertical) {
                content(width)
                    .padding(.vertical, ArtifactPaper.padding * scale)
                    .frame(width: width)
                    .background {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(hex: ArtifactPaper.background))
                            .shadow(color: .black.opacity(0.28), radius: 12, y: 6)
                    }
                    .padding(24)
                    .frame(minWidth: proxy.size.width)
            }
        }
        // 종이는 어두운 화면에서도 밝다.
        .environment(\.colorScheme, .light)
    }
}

// MARK: 표

/// 표의 열 폭(100% 기준). 바깥 작업에서 부르므로 뷰 밖에 둔다.
private enum DiffColumns {
    private static let room = ArtifactPaper.width - ArtifactPaper.padding * 2

    /// 글 길이에 맞춰 종이를 나눠 갖는다. 좁은 칸의 합도 종이보다 넓으면 종이가 넓어진다.
    static func widths(_ table: ArtifactTableDiff) -> [CGFloat] {
        let wanted = table.columns.map { column -> CGFloat in
            let longest = table.rows.lazy.map { row -> Int in
                switch table.cell(row, column) {
                case .text(let text): units(text)
                case .changed(let old, let new): units(old) + units(new) + 3
                }
            }.max() ?? 0
            return CGFloat(max(longest, 4)) * 7.5 + 24
        }
        let least = wanted.map { min($0, 120) }
        let spare = room - least.reduce(0, +)
        guard spare > 0 else { return least }
        let more = zip(wanted, least).map { $0 - $1 }
        let sum = more.reduce(0, +)
        // 긴 칸이 남는 폭을 먼저 갖고, 그래도 남으면 고르게 나눈다.
        let share = sum > 0 ? min(1, spare / sum) : 0
        let rest = (spare - sum * share) / CGFloat(max(least.count, 1))
        return zip(least, more).map { $0 + $1 * share + rest }
    }

    /// 반각 글자 수(한글은 두 칸). 아주 긴 칸은 어차피 줄을 바꾸므로 앞부분만 센다.
    private static func units(_ text: String) -> Int {
        text.unicodeScalars.prefix(120).reduce(0) { $0 + ($1.value < 0x1100 ? 1 : 2) }
    }
}

private struct ArtifactTableDiffPage: View {
    let table: ArtifactTableDiff
    let widths: [CGFloat]
    let scale: CGFloat

    /// 줄 기호가 놓이는 자리. 종이의 왼쪽 여백 안에 있다.
    private static let gutter: CGFloat = 24

    var body: some View {
        let fixed = ArtifactPaper.padding * 2
        let least = widths.reduce(0) { $0 + min($1, 120) } + fixed
        DiffPaper(scale: scale, minWidth: least * scale) { width in
            let fit = (width - fixed * scale) / max(widths.reduce(0, +), 1)
            LazyVStack(spacing: 0) {
                ForEach(table.rows.indices, id: \.self) { index in
                    row(index, fit: fit)
                }
            }
            .padding(.leading, (ArtifactPaper.padding - Self.gutter) * scale)
            .padding(.trailing, ArtifactPaper.padding * scale)
        }
    }

    private func row(_ index: Int, fit: CGFloat) -> some View {
        let row = table.rows[index]
        return HStack(spacing: 0) {
            sign(row)
            ForEach(table.columns.indices, id: \.self) { column in
                cell(row, table.columns[column], isHeader: index == 0)
                    .frame(width: widths[column] * fit)
            }
        }
        .font(.system(size: 14 * scale, weight: index == 0 ? .semibold : .regular))
        .foregroundStyle(index == 0 ? DiffInk.dim : DiffInk.ink)
        // 칸마다 높이가 달라도 바탕이 줄 전체를 채운다.
        .fixedSize(horizontal: false, vertical: true)
        .background(DiffInk.ground(row.change))
        .overlay(alignment: .bottom) {
            Rectangle().fill(index == 0 ? DiffInk.ink : DiffInk.rule).frame(height: index == 0 ? 2 : 1)
        }
        .accessibilityElement(children: .contain)
    }

    /// 숫자 칸의 부호로 읽히지 않게 줄의 기호는 표 바깥 칸에 둔다.
    private func sign(_ row: ArtifactTableDiff.Line) -> some View {
        let (mark, label) = switch row.change {
        case .same: ("", "")
        case .added: ("+", "추가된 줄")
        case .removed: ("−", "삭제된 줄")
        }
        return Text(mark)
            .font(.mono(13 * scale, .semibold))
            .foregroundStyle(row.change == .removed ? DiffInk.removedText : DiffInk.ink)
            .frame(width: Self.gutter * scale)
            .accessibilityLabel(label)
            .accessibilityHidden(row.change == .same)
    }

    private func cell(_ row: ArtifactTableDiff.Line, _ column: ArtifactTableDiff.Line, isHeader: Bool) -> some View {
        // 줄이 통째로 바뀌었으면 줄의 색이 앞선다.
        let change = row.change == .same ? column.change : row.change
        let content = table.cell(row, column)
        let text: Text
        let label: String
        switch content {
        case .changed(let old, let new):
            text = Text(Self.changed(old: old, new: new))
            label = [old.isEmpty ? nil : "삭제: \(old)", new.isEmpty ? nil : "추가: \(new)"].compactMap { $0 }.joined(separator: ", ")
        case .text(let value):
            let marked = isHeader && column.change != .same
            let sign = column.change == .added ? ArtifactDiffText.addedSign : ArtifactDiffText.removedSign
            text = Text(verbatim: marked ? sign + value : value).strikethrough(change == .removed)
            label = marked ? (column.change == .added ? "추가된 열: " : "삭제된 열: ") + value : value
        }
        return text
            .foregroundStyle(change == .removed ? AnyShapeStyle(DiffInk.removedText) : AnyShapeStyle(.foreground))
            .lineSpacing(3 * scale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10 * scale)
            .padding(.vertical, 9 * scale)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(row.change == .same ? DiffInk.ground(change) : .clear)
            .accessibilityLabel(label)
    }

    /// 옛 값은 취소선, 새 값은 화살표 뒤에 둔다.
    private static func changed(old: String, new: String) -> AttributedString {
        var result = AttributedString()
        if !old.isEmpty {
            var before = AttributedString(old)
            before.swiftUI.strikethroughStyle = Text.LineStyle.single
            before.swiftUI.backgroundColor = DiffInk.removed
            before.swiftUI.foregroundColor = DiffInk.removedText
            result += before
        }
        if !new.isEmpty {
            var after = AttributedString(new)
            after.swiftUI.backgroundColor = DiffInk.added
            result += AttributedString(old.isEmpty ? "→ " : " → ") + after
        }
        return result
    }
}

// MARK: 코드

private struct ArtifactCodeDiffPage: View {
    private struct RowID: Hashable {
        var line: Int
        /// 아주 긴 줄을 나눈 조각의 차례. 접은 자리는 -1.
        var part: Int
    }

    private struct Row: Identifiable {
        var id: RowID
        var text: String
        var fold = 0
    }

    /// 한 줄짜리 큰 파일도 보이는 곳만 그리도록 이 길이마다 나눈다.
    private static let partLength = 2_000

    let lines: [ArtifactCodeDiff.Line]
    let scale: CGFloat
    @Local private var opened: Set<Int> = []

    init(lines: [ArtifactCodeDiff.Line], scale: CGFloat) {
        self.lines = lines
        self.scale = scale
    }

    private var rows: [Row] {
        var rows: [Row] = []
        func add(_ range: Range<Int>) {
            for index in range {
                var rest = Substring(lines[index].text)
                var part = 0
                repeat {
                    rows.append(Row(id: RowID(line: index, part: part), text: String(rest.prefix(Self.partLength))))
                    rest = rest.dropFirst(Self.partLength)
                    part += 1
                } while !rest.isEmpty
            }
        }
        var next = 0
        for fold in ArtifactCodeDiff.folds(lines) where !opened.contains(fold.lowerBound) {
            add(next..<fold.lowerBound)
            rows.append(Row(id: RowID(line: fold.lowerBound, part: -1), text: "", fold: fold.count))
            next = fold.upperBound
        }
        add(next..<lines.count)
        return rows
    }

    var body: some View {
        let rows = rows
        let digits = String(max(lines.last { $0.oldNumber != nil }?.oldNumber ?? 0, lines.last { $0.newNumber != nil }?.newNumber ?? 0)).count
        let number = CGFloat(max(digits, 2)) * 7 + 10
        DiffPaper(scale: scale) { _ in
            LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                    if row.fold > 0 {
                        fold(row)
                    } else {
                        line(row, number: number * scale)
                    }
                }
            }
        }
    }

    private func fold(_ row: Row) -> some View {
        Button { opened.insert(row.id.line) } label: {
            Text(verbatim: "같은 줄 \(row.fold)개")
                .font(.system(size: 12 * scale))
                .foregroundStyle(DiffInk.dim)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6 * scale)
                .background(Color(hex: ArtifactPaper.headerFill))
        }
        .buttonStyle(.hejo(.row))
        .padding(.vertical, 4 * scale)
        .help("눌러서 펼치기")
        .accessibilityHint("눌러서 펼치기")
        .accessibilityIdentifier("artifact.diff.unfold")
    }

    private func line(_ row: Row, number: CGFloat) -> some View {
        let line = lines[row.id.line]
        let starts = row.id.part == 0
        let (sign, name) = switch line.change {
        case .same: ("", "")
        case .added: ("+", "추가된 ")
        case .removed: ("−", "삭제된 ")
        }
        let ink = line.change == .removed ? DiffInk.removedText : DiffInk.ink
        return HStack(alignment: .top, spacing: 0) {
            Text(verbatim: starts ? line.oldNumber.map(String.init) ?? "" : "")
                .foregroundStyle(DiffInk.dim)
                .frame(width: number, alignment: .trailing)
            Text(verbatim: starts ? line.newNumber.map(String.init) ?? "" : "")
                .foregroundStyle(DiffInk.dim)
                .frame(width: number, alignment: .trailing)
            Text(verbatim: starts ? sign : "")
                .foregroundStyle(ink)
                .frame(width: 24 * scale)
            // 빈 줄도 한 줄 높이를 갖는다.
            Text(verbatim: row.text.isEmpty ? " " : row.text)
                .foregroundStyle(ink)
                .lineSpacing(4 * scale)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.mono(12.5 * scale))
        .padding(.vertical, 2 * scale)
        .padding(.trailing, 16 * scale)
        .background(DiffInk.ground(line.change))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(name)\(line.newNumber ?? line.oldNumber ?? 0)번째 줄: \(row.text)"))
    }
}
