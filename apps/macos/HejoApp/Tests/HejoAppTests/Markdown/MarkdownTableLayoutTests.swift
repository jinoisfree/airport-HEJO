// 채팅 표의 칸 글이 위아래 칸을 덮지 않는지(AC-1·2·5)와 표의 폭·가로 스크롤이 그대로인지(AC-3·4) 단정한다.
// FormattedMessageText를 창에 실제로 그려 밖에서만 잰다. 기대값은 칸 글(Text)을 따로 재서 만든다.
// 격리된 UserDefaults만 쓴다.
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
@Suite struct MarkdownTableLayoutTests {
    private static let one = "확인했습니다"
    private static let two = "회의에서 나온 의견을 모아 다음 주에 다시 살펴보기로 했습니다"
    private static let three = two + " 필요한 자료는 미리 정리해서 모두에게 함께 나누어 주시기 바랍니다"

    private func table(_ rows: [(String, String)], separators: String = "| --- | --- |") -> String {
        (["| 할 일 | 메모 |", separators] + rows.map { "| \($0.0) | \($0.1) |" }).joined(separator: "\n")
    }

    /// 한 줄·두 줄·세 줄 칸이 섞인 표.
    private func mixedTable(_ separators: String = "| --- | --- |") -> String {
        table([(Self.one, "짧은 글"), (Self.one, Self.two), (Self.three, Self.one), (Self.two, Self.three), ("끝", "짧은 글")], separators: separators)
    }

    private func message(_ source: String, _ sizes: BodyTextSizeSource, scheme: MarkdownScheme = .light) -> FormattedMessageText {
        FormattedMessageText(source: source, style: MessageTextStyle(scheme: scheme), sizeSource: sizes, onMention: { _ in }, onFlight: { _ in })
    }

    /// 격리된 저장소에 글자 크기를 적고 그 원본을 만든다.
    private func sizes(_ size: BodyTextSize = .standard) -> (source: BodyTextSizeSource, defaults: UserDefaults, cleanup: () -> Void) {
        let made = TestDefaults.make("markdown.tableLayout")
        BodyTextSize.write(size, to: made.defaults)
        return (BodyTextSizeSource(defaults: made.defaults, center: .default), made.defaults, made.cleanup)
    }

    /// 그린 표의 줄마다의 테두리 간격(1pt)과 전체 높이(0.5pt)가 기대와 같은지 본다.
    private func expectRows(_ stage: TableStage, _ expected: ExpectedTable, _ label: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let drawn = try stage.measure { $0.rowsMatch(expected) }
        #expect(abs(drawn.size.height - expected.height) <= 0.5, "\(label): 표 높이 \(drawn.size.height) ≠ \(expected.height)", sourceLocation: sourceLocation)
        try #require(drawn.borders.count == expected.rows.count + 1,
                     "\(label): 가로 테두리가 \(expected.rows.count + 1)개여야 하는데 \(drawn.borders.count)개다 \(drawn.borders)", sourceLocation: sourceLocation)
        for (row, height) in expected.rows.enumerated() {
            #expect(abs(drawn.gaps[row] - height) <= 1, "\(label): \(row)번째 줄(0은 머리줄) 높이 \(drawn.gaps[row]) ≠ \(height)", sourceLocation: sourceLocation)
        }
    }

    // AC-1: 한 줄·두 줄·세 줄이 섞여도 각 줄 높이 = 그 줄에서 가장 높은 칸의 글 높이 + 10.
    @Test func a_rowHeightsMatchTallestCell() throws {
        let (source, _, cleanup) = sizes(); defer { cleanup() }
        let text = mixedTable()
        let expected = try ExpectedTable(text, bodySize: source.effectiveBodySize(for: 13.5))
        // 견본이 정말 한 줄 < 두 줄 < 세 줄을 담는지 먼저 확인한다.
        try #require(expected.rows[1] + 5 < expected.rows[2] && expected.rows[2] + 5 < expected.rows[3])
        let stage = TableStage(message(text, source).fixedSize()); defer { stage.close() }
        try expectRows(stage, expected, "기본 크기")
    }

    // AC-2: 본문 글자를 키워도, 가운데·오른쪽 정렬이어도 AC-1을 지킨다.
    @Test(arguments: [BodyTextSize.large, .extraLarge], ["| :---: | ---: |", "| ---: | :---: |"])
    func b_rowHeightsWithLargerTextAndAlignment(size: BodyTextSize, separators: String) throws {
        let (source, _, cleanup) = sizes(size); defer { cleanup() }
        let text = mixedTable(separators)
        let stage = TableStage(message(text, source).fixedSize()); defer { stage.close() }
        try expectRows(stage, try ExpectedTable(text, bodySize: source.effectiveBodySize(for: 13.5)), "\(size.rawValue) \(separators)")
    }

    // AC-3: 모든 칸이 한 줄인 표의 전체 너비와 높이는 수정 전과 같다(글 크기 + 여백).
    @Test(arguments: BodyTextSize.allCases)
    func c_singleLineTableKeepsSize(size: BodyTextSize) throws {
        let (source, _, cleanup) = sizes(size); defer { cleanup() }
        let text = table([(Self.one, "짧은 글"), ("끝", "조금 더 긴 메모")], separators: "| :---: | ---: |")
        let expected = try ExpectedTable(text, bodySize: source.effectiveBodySize(for: 13.5))
        let stage = TableStage(message(text, source).fixedSize()); defer { stage.close() }
        let drawn = try stage.measure { $0.sizeMatches(expected) }
        #expect(abs(drawn.size.width - expected.width) <= 0.5, "표 너비 \(drawn.size.width) ≠ \(expected.width)")
        #expect(abs(drawn.size.height - expected.height) <= 0.5, "표 높이 \(drawn.size.height) ≠ \(expected.height)")
    }

    // AC-4a: 긴 칸의 열 너비는 276(글 260 + 여백 16)이고, 옆의 짧은 열은 제 글 너비만 갖는다.
    @Test func d_longColumnIs276Wide() throws {
        let (source, _, cleanup) = sizes(); defer { cleanup() }
        let single = TableStage(message("| 메모 |\n| --- |\n| \(Self.three) |", source).fixedSize()); defer { single.close() }
        let singleWidth = try single.measure { abs($0.size.width - 276) <= 0.5 }.size.width
        #expect(abs(singleWidth - 276) <= 0.5, "긴 열 하나의 너비 \(singleWidth) ≠ 276")

        let text = table([(Self.one, Self.three)])
        let expected = try ExpectedTable(text, bodySize: source.effectiveBodySize(for: 13.5))
        try #require(expected.columns[0] < 276)
        let pair = TableStage(message(text, source).fixedSize()); defer { pair.close() }
        let width = try pair.measure { abs($0.size.width - expected.columns[0] - 276) <= 0.5 }.size.width
        #expect(abs(width - expected.columns[0] - 276) <= 0.5, "짧은 열 + 긴 열의 너비 \(width) ≠ \(expected.columns[0]) + 276")
    }

    // AC-4b: 폭이 좁아도 표는 줄지 않고 가로로 넘쳐 스크롤된다.
    @Test func e_narrowWidthScrollsHorizontally() throws {
        let (source, _, cleanup) = sizes(); defer { cleanup() }
        let text = mixedTable()
        let expected = try ExpectedTable(text, bodySize: source.effectiveBodySize(for: 13.5))
        let stage = TableStage(message(text, source).frame(width: 150)); defer { stage.close() }
        _ = try stage.measure { _ in abs((stage.scrollView?.documentView?.frame.width ?? 0) - expected.width) <= 0.5 }
        let scroll = try #require(stage.scrollView, "표 안에 NSScrollView가 없다")
        let document = try #require(scroll.documentView)
        #expect(abs(scroll.frame.width - 150) <= 0.5, "스크롤 보기 너비 \(scroll.frame.width) ≠ 150")
        #expect(abs(document.frame.width - expected.width) <= 0.5, "표 너비 \(document.frame.width) ≠ \(expected.width)")
        #expect(document.frame.width > scroll.frame.width)
    }

    // AC-5 (1): 이미 그린 표의 저장된 글자 크기가 바뀌어도 AC-1을 지킨다.
    @Test func f_textSizeChangeRemeasuresRows() throws {
        let (source, defaults, cleanup) = sizes(); defer { cleanup() }
        let text = mixedTable()
        let before = try ExpectedTable(text, bodySize: source.effectiveBodySize(for: 13.5))
        let stage = TableStage(message(text, source).fixedSize()); defer { stage.close() }
        _ = try stage.measure { $0.rowsMatch(before) }

        BodyTextSize.write(.extraLarge, to: defaults)
        let after = try ExpectedTable(text, bodySize: source.effectiveBodySize(for: 13.5))
        try #require(after.height > before.height + 5)
        try expectRows(stage, after, "글자 크기를 바꾼 뒤")
    }

    // AC-5 (2): 같은 자리의 칸 글이 한 줄에서 세 줄로 늘어도 AC-1을 지킨다.
    @Test func f_cellTextChangeRemeasuresRows() throws {
        let (source, _, cleanup) = sizes(); defer { cleanup() }
        let bodySize = source.effectiveBodySize(for: 13.5)
        let short = table([(Self.one, "짧은 글"), ("끝", Self.one)])
        let long = table([(Self.one, Self.three), ("끝", Self.one)])
        let stage = TableStage(message(short, source).fixedSize()); defer { stage.close() }
        try expectRows(stage, try ExpectedTable(short, bodySize: bodySize), "바꾸기 전")

        stage.replace(message(long, source).fixedSize())
        try expectRows(stage, try ExpectedTable(long, bodySize: bodySize), "칸 글을 늘린 뒤")
    }

    // AC-3·4c 통합 비교용 그림: HEJO_TABLE_SHOT_DIR가 있을 때만 그 폴더에 PNG 네 장을 쓴다.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HEJO_TABLE_SHOT_DIR"] != nil)) func writeTableShots() throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HEJO_TABLE_SHOT_DIR"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let (source, _, cleanup) = sizes(); defer { cleanup() }
        let header = "| 할 일 | 상태 | 횟수 |\n| --- | :---: | ---: |\n"
        let shots = [
            ("single", header + "| 자료 정리 | 끝 | 3 |\n| 일정 다시 확인 | 진행하는 중 | 12 |"),
            ("multi", header + "| \(Self.two) | 끝 | 3 |\n| 자료 정리 | \(Self.three) | \(Self.two) |\n| 끝 | 대기 | 12 |"),
        ]
        for (name, text) in shots {
            for (schemeName, scheme) in [("dark", MarkdownScheme.dark), ("light", MarkdownScheme.light)] {
                let theme = MarkdownTheme.make(scheme)
                let stage = TableStage(message(text, source, scheme: scheme).fixedSize(), theme: theme, canvas: theme.surfaces[0])
                defer { stage.close() }
                // 수정 전 코드의 여러 줄 표는 높이가 달라 상한까지 기다린 뒤 그대로 저장한다(비교용이라 크기를 단정하지 않는다).
                let expected = try ExpectedTable(text, bodySize: source.effectiveBodySize(for: 13.5))
                _ = try stage.measure { $0.sizeMatches(expected) }
                let png = try #require(try stage.bitmap().representation(using: .png, properties: [:]))
                try png.write(to: folder.appendingPathComponent("\(name)-\(schemeName).png"))
            }
        }
    }
}

/// 칸 글을 하나씩 재서 만든 기대 크기(글 너비 상한 260, 여백 가로 16·세로 10).
@MainActor
private struct ExpectedTable {
    private(set) var columns: [CGFloat]
    private(set) var rows: [CGFloat] = []
    var width: CGFloat { columns.reduce(0, +) }
    var height: CGFloat { rows.reduce(0, +) }

    init(_ source: String, bodySize: CGFloat) throws {
        let blocks = MarkdownParser.parse(source)
        guard blocks.count == 1, case .table(let table)? = blocks.first else {
            throw TableStageError("견본은 표 하나여야 한다")
        }
        columns = Array(repeating: 0, count: table.header.count)
        for (index, row) in ([table.header] + table.rows).enumerated() {
            var tallest: CGFloat = 0
            for (column, runs) in row.enumerated() {
                let text = Text(MarkdownStyler.attributed(runs, role: index == 0 ? .tableHeader : .tableCell, bodySize: bodySize, theme: .light))
                var size = NSHostingView(rootView: text.fixedSize()).fittingSize
                if size.width > 260 {
                    size = NSHostingView(rootView: text.fixedSize(horizontal: false, vertical: true).frame(width: 260)).fittingSize
                }
                columns[column] = max(columns[column], min(size.width, 260) + 16)
                tallest = max(tallest, size.height)
            }
            rows.append(tallest + 10)
        }
    }
}

private struct TableStageError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// 그린 표에서 잰 값. `borders`는 위에서 잰 가로 테두리의 중심(pt).
@MainActor
private struct DrawnTable {
    let size: CGSize
    let borders: [CGFloat]
    var gaps: [CGFloat] { zip(borders.dropFirst(), borders).map { $0 - $1 } }

    func sizeMatches(_ expected: ExpectedTable) -> Bool {
        abs(size.width - expected.width) <= 0.5 && abs(size.height - expected.height) <= 0.5
    }

    func rowsMatch(_ expected: ExpectedTable) -> Bool {
        abs(size.height - expected.height) <= 0.5 && gaps.count == expected.rows.count
            && zip(gaps, expected.rows).allSatisfy { abs($0 - $1) <= 1 }
    }
}

/// 단색 바탕 위에 보기를 그리는 시험 창. 같은 호스팅 뷰를 계속 쓴다.
@MainActor
private final class TableStage {
    private let window: NSWindow
    private let container = NSView()
    private let hosting: NSHostingView<AnyView>
    private let theme: MarkdownTheme
    private let canvas: UInt32

    /// 기본 바탕색은 밝은 색 계열의 머리줄 배경·테두리와 뚜렷이 다른 노란색이다.
    init(_ view: some View, theme: MarkdownTheme = .light, canvas: UInt32 = 0xF0E0A0) {
        _ = NSApplication.shared
        self.theme = theme
        self.canvas = canvas
        hosting = NSHostingView(rootView: Self.wrap(view, canvas))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.addSubview(hosting)
        relayout()
    }

    private static func wrap(_ view: some View, _ canvas: UInt32) -> AnyView {
        AnyView(view.background(Color(hex: canvas))
            .environment(\.palette, TerminalPalette.make(isDark: false))
            .environment(\.hejoReduceMotion, true))
    }

    /// 창과 호스팅 뷰는 그대로 두고 내용만 바꾼다.
    func replace(_ view: some View) { hosting.rootView = Self.wrap(view, canvas) }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
    }

    private func relayout() {
        hosting.needsLayout = true
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        window.setContentSize(CGSize(width: ceil(size.width), height: ceil(size.height)))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
    }

    /// 다시 배치해 재고, `done`이면 즉시 끝낸다. 아니면 런루프를 한 바퀴씩만 돌린다(상한 1초, 고정 시간 대기 없음).
    func measure(until done: (DrawnTable) -> Bool) throws -> DrawnTable {
        let deadline = Date().addingTimeInterval(1)
        while true {
            relayout()
            let drawn = DrawnTable(size: hosting.fittingSize, borders: try borders())
            if done(drawn) || Date() >= deadline { return drawn }
            _ = RunLoop.main.run(mode: .default, before: Date())
        }
    }

    func bitmap() throws -> NSBitmapImageRep {
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw TableStageError("비트맵을 만들지 못했다") }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep
    }

    /// 첫 열의 글자 없는 여백(x = 4pt)을 위에서 아래로 훑어, 칸 바탕색이 아닌 연속 픽셀 묶음의 중심을 모은다.
    private func borders() throws -> [CGFloat] {
        let rep = try bitmap()
        guard hosting.bounds.height > 0 else { return [] }
        let scale = CGFloat(rep.pixelsHigh) / hosting.bounds.height
        let x = Int(4 * scale)
        var found: [CGFloat] = []
        var start: Int?
        for y in 0...rep.pixelsHigh {
            let isLine = y < rep.pixelsHigh && !isCellBackground(rep.colorAt(x: x, y: y))
            if isLine, start == nil { start = y }
            if !isLine, let first = start {
                found.append(CGFloat(first + y) / 2 / scale)
                start = nil
            }
        }
        return found
    }

    /// 머리줄 배경이나 깔아 둔 바탕이면 참. 표 밖의 투명한 픽셀도 테두리로 세지 않는다.
    private func isCellBackground(_ color: NSColor?) -> Bool {
        guard let color = color?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 else { return true }
        return [theme.tableHeaderBackground, canvas].contains { hex in
            let red = abs(color.redComponent * 255 - CGFloat((hex >> 16) & 0xFF))
            let green = abs(color.greenComponent * 255 - CGFloat((hex >> 8) & 0xFF))
            let blue = abs(color.blueComponent * 255 - CGFloat(hex & 0xFF))
            return red + green + blue < 24
        }
    }

    var scrollView: NSScrollView? { descendants(hosting).lazy.compactMap { $0 as? NSScrollView }.first }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
}
