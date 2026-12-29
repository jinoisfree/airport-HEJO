import AppKit
import SwiftUI

/// 채팅 본문 서식 값. 기본값으로 바로 쓸 수 있다.
struct MessageTextStyle {
    /// 본문 글자 크기(기준 13.5). 제목·코드·표 크기는 같은 비율로 변한다.
    var bodySize: CGFloat = MarkdownMetrics.referenceBodySize
    /// 사용자 말풍선 본문이면 true. 사용자 말풍선은 밝은 테마에서도 검은 바탕이므로
    /// `scheme`을 따로 주지 않으면 늘 `.dark` 색표를 쓴다.
    var isUser = false
    /// 글이 얹히는 바탕의 색 계열. `nil`이면 `isUser`면 `.dark`, 아니면 터미널 팔레트(`\.palette`)의 다크·라이트를 따른다.
    var scheme: MarkdownScheme?
    /// 스트리밍 중이면 닫히지 않은 코드 블록을 끝까지 코드로 본다.
    var isStreaming = false
    /// 길이와 상관없이 서식 없이 그린다(여러 조각으로 나뉜 긴 답. `ArtifactFence.isLong`).
    var isPlain = false
    /// 링크 열기. 기본은 기본 브라우저(`NSWorkspace`). 시험이 대역을 넣는다.
    var openURL: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }

    init(bodySize: CGFloat = MarkdownMetrics.referenceBodySize, isUser: Bool = false, scheme: MarkdownScheme? = nil,
         isStreaming: Bool = false, isPlain: Bool = false,
         openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.bodySize = bodySize
        self.isUser = isUser
        self.scheme = scheme
        self.isStreaming = isStreaming
        self.isPlain = isPlain
        self.openURL = openURL
    }

    static let standard = MessageTextStyle()

    /// 실제로 쓸 색 계열. 우선순위: `scheme` → `isUser`(`.dark`) → 팔레트.
    func resolvedScheme(paletteIsDark: Bool) -> MarkdownScheme {
        if let scheme { return scheme }
        if isUser { return .dark }
        return paletteIsDark ? .dark : .light
    }
}

/// 메시지 본문(직원 답·사용자 메시지·고객 카드 markdown)을 서식으로 그린다. 글자만 그리고 HTML·스크립트·웹 보기는 쓰지 않는다.
/// 글자 선택·복사가 된다. `@직원` 칩을 누르면 `onMention(이름 조각)`, `HJ001` 칩은 `onFlight(전체 코드)`.
struct FormattedMessageText: View {
    let style: MessageTextStyle
    let onMention: (String) -> Void
    let onFlight: (String) -> Void

    @Environment(\.palette) private var palette
    /// 저장된 본문 글자 크기(설정 일반 탭). 바뀌면 이 보기가 곧바로 다시 그려진다.
    @ObservedObject private var sizeSource: BodyTextSizeSource
    private let blocks: [RevealedBlock]

    /// `sizeSource`를 주지 않으면 앱 전체 원본(`BodyTextSizeSource.shared`)을 쓴다. 시험은 격리된 저장소의 원본을 넣는다.
    init(source: String, style: MessageTextStyle, sizeSource: BodyTextSizeSource? = nil,
         onMention: @escaping (String) -> Void, onFlight: @escaping (String) -> Void) {
        let blocks = style.isPlain ? [.plain(source)] : MarkdownParser.parse(source, streaming: style.isStreaming)
        self.init(blocks: blocks.map { RevealedBlock(block: $0) }, style: style, sizeSource: sizeSource, onMention: onMention, onFlight: onFlight)
    }

    /// 이미 파싱해 보이는 데까지 자른 블록을 그린다. 답이 나타나는 동안 장면마다 새로 만들어진다.
    init(blocks: [RevealedBlock], style: MessageTextStyle, sizeSource: BodyTextSizeSource? = nil,
         onMention: @escaping (String) -> Void, onFlight: @escaping (String) -> Void) {
        self.style = style
        self.onMention = onMention
        self.onFlight = onFlight
        self._sizeSource = ObservedObject(wrappedValue: sizeSource ?? .shared)
        self.blocks = blocks
    }

    /// 실제로 쓰는 본문 크기: `style.bodySize` × (저장된 크기 / 기준 13.5). 기본 설정이면 `style.bodySize` 그대로.
    var effectiveBodySize: CGFloat { sizeSource.effectiveBodySize(for: style.bodySize) }

    var body: some View {
        let scheme = style.resolvedScheme(paletteIsDark: palette.isDark)
        let bodySize = effectiveBodySize
        let router = MarkdownLinkRouter(onMention: onMention, onFlight: onFlight, open: style.openURL)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, revealed in
                MarkdownBlockView(revealed: revealed, scheme: scheme, bodySize: bodySize).equatable()
                    .modifier(SelectableWhenSharp(isSharp: revealed.isSharp))
                    .padding(.top, index == 0 ? 0 : MarkdownMetrics.gap(before: blocks[index - 1].block, after: revealed.block))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(Color(hex: MarkdownTheme.make(scheme).linkInk))
        .environment(\.openURL, OpenURLAction { url in
            MainActor.assumeIsolated { router.handle(url) } ? .handled : .discarded
        })
    }
}

/// 글자 선택은 다 선명해진 블록만 켠다. 켜 두면 장면마다 선택용 배치를 한 번 더 만들고, 바뀌는 글은 어차피 선택이 풀린다.
private struct SelectableWhenSharp: ViewModifier {
    let isSharp: Bool

    func body(content: Content) -> some View {
        if isSharp { content.textSelection(.enabled) } else { content }
    }
}

/// 블록 하나. 저장 값이 모두 같으면 다시 그리지 않는다(`.equatable()`). 색은 `scheme`만으로 정해지므로 색표 대신 계열을 갖는다.
private struct MarkdownBlockView: View, Equatable {
    let revealed: RevealedBlock
    let scheme: MarkdownScheme
    let bodySize: CGFloat

    private var theme: MarkdownTheme { .make(scheme) }
    private var metrics: MarkdownMetrics { MarkdownMetrics(bodySize: bodySize) }

    private func text(_ runs: [MarkdownInline], _ role: MarkdownTextRole = .body) -> Text {
        Text(MarkdownStyler.attributed(runs, role: role, bodySize: bodySize, theme: theme))
    }

    /// 틀(상자·선·상자 제목)의 색. 안의 글은 조각마다 제 투명도가 있으므로 이 값을 쓰지 않는다.
    private func frameColor(_ hex: UInt32) -> Color { Color(hex: hex, opacity: revealed.alpha) }

    var body: some View {
        switch revealed.block {
        case .heading(let level, let content):
            VStack(alignment: .leading, spacing: 0) {
                text(content, .heading(level)).lineSpacing(metrics.lineSpacing / 2).fixedSize(horizontal: false, vertical: true)
                if level == 1 {
                    Rectangle().fill(Color(hex: theme.headingRule, opacity: MarkdownStyler.leadAlpha(content))).frame(height: 1).padding(.top, 6)
                }
            }
        case .paragraph(let runs):
            text(runs).lineSpacing(metrics.lineSpacing).fixedSize(horizontal: false, vertical: true)
        case .plain(let string):
            Text(MarkdownStyler.plain(string, bodySize: bodySize, theme: theme, tail: revealed.tail)).lineSpacing(metrics.lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in listItem(item) }
            }
        case .quote(let meta, let lines):
            HStack(alignment: .top, spacing: 0) {
                Rectangle().fill(frameColor(theme.quoteBar)).frame(width: 3)
                VStack(alignment: .leading, spacing: 2) {
                    if let meta { text(meta, .meta) }
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        if line.isEmpty { Color.clear.frame(height: 6) } else { text(line, .quote).lineSpacing(metrics.lineSpacing) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            .background(frameColor(theme.quoteBackground), in: UnevenRoundedRectangle(bottomTrailingRadius: 8, topTrailingRadius: 8))
        case .callout(let kind, let lines):
            callout(kind, lines)
        case .code(let language, let code, _):
            codeBlock(language: language, code: code)
        case .table(let table):
            tableView(table)
        case .rule:
            Rectangle().fill(frameColor(theme.rule)).frame(height: 1)
        }
    }

    // MARK: 목록

    @ViewBuilder private func listItem(_ item: MarkdownListItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            marker(item).frame(minWidth: metrics.markerWidth, alignment: .trailing)
            text(item.content).lineSpacing(metrics.lineSpacing).fixedSize(horizontal: false, vertical: true)
        }
        // 푸시 안내의 커밋·대상 브랜치 줄이면 온전히 보이는지 잰다. 채팅 행만 그 값을 읽는다.
        .background { if PushNoticeTarget.isLine(item) { PushNoticeLineMark(line: item) } }
        .padding(.leading, CGFloat(item.depth) * metrics.listIndent)
    }

    @ViewBuilder private func marker(_ item: MarkdownListItem) -> some View {
        let size = bodySize
        let alpha = MarkdownStyler.leadAlpha(item.content)
        switch item.marker {
        case .bullet:
            Text(item.depth == 0 ? "•" : "◦").font(.system(size: size)).foregroundStyle(Color(hex: theme.accent, opacity: alpha))
        case .number(let number):
            Text("\(number).").font(.system(size: size)).foregroundStyle(Color(hex: theme.accent, opacity: alpha))
        case .check(let done):
            Text(done ? "☑" : "☐").font(.system(size: size))
                .foregroundStyle(Color(hex: done ? theme.checkDone : theme.meta, opacity: alpha))
        }
    }

    // MARK: 안내 상자

    @ViewBuilder private func callout(_ kind: MarkdownCalloutKind, _ lines: [[MarkdownInline]]) -> some View {
        let (background, border, title): (UInt32, UInt32, UInt32) = {
            switch kind {
            case .caution: return (theme.cautionBackground, theme.cautionBorder, theme.cautionTitle)
            case .note: return (theme.noteBackground, theme.noteBorder, theme.noteTitle)
            case .done: return (theme.doneBackground, theme.doneBorder, theme.doneTitle)
            }
        }()
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                if index == 0 {
                    Text(titleText(kind, title)) + Text(" ") + text(line, .callout(kind))
                } else {
                    text(line, .callout(kind))
                }
            }
            if lines.isEmpty { Text(titleText(kind, title)) }
        }
        .lineSpacing(metrics.lineSpacing)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(frameColor(background), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(frameColor(border), lineWidth: 1))
    }

    private func titleText(_ kind: MarkdownCalloutKind, _ color: UInt32) -> AttributedString {
        let spec = MarkdownSpanSpec(size: Double(bodySize), bold: true, italic: false, mono: false, foreground: color, background: nil)
        var piece = AttributedString(kind.title)
        piece.font = MarkdownStyler.font(spec)
        piece.foregroundColor = frameColor(color)
        piece[MarkdownSpanSpecKey.self] = spec
        return piece
    }

    private func titleText(_ kind: MarkdownCalloutKind, _ color: UInt32) -> Text { Text(titleText(kind, color) as AttributedString) }

    // MARK: 코드 블록

    @ViewBuilder private func codeBlock(language: String?, code: String) -> some View {
        ZStack(alignment: .topTrailing) {
            ScrollView(.horizontal) {
                Text(MarkdownStyler.code(code, bodySize: bodySize, theme: theme, tail: revealed.tail))
                    .lineSpacing(metrics.codeBlockSize * 0.5 - 0.2 * metrics.codeBlockSize)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .padding(.top, language == nil ? 0 : 6)
            }
            if let language {
                Text(language).font(.system(size: metrics.languageSize)).foregroundStyle(frameColor(theme.codeLanguageInk))
                    .padding(.top, 6).padding(.trailing, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(frameColor(theme.codeBlockBackground), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(frameColor(theme.codeBlockBorder), lineWidth: 1))
    }

    // MARK: 표

    /// 표 칸 글의 최대 너비와 좌우 여백. 열 너비 상한은 이 둘에서 나온다.
    private static let tableTextWidth: CGFloat = 260
    private static let tableCellPadding: CGFloat = 8

    @ViewBuilder private func tableView(_ table: MarkdownTable) -> some View {
        ScrollView(.horizontal) {
            MarkdownTableLayout(columns: table.header.count, maxColumnWidth: Self.tableTextWidth + Self.tableCellPadding * 2) {
                ForEach(Array(table.header.enumerated()), id: \.offset) { column, cell in
                    tableCell(cell, .tableHeader, table.alignments[column], background: theme.tableHeaderBackground)
                }
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        tableCell(cell, .tableCell, table.alignments[column], background: nil)
                    }
                }
            }
            .overlay(Rectangle().strokeBorder(frameColor(theme.tableLine), lineWidth: 1))
        }
    }

    @ViewBuilder private func tableCell(_ runs: [MarkdownInline], _ role: MarkdownTextRole, _ alignment: MarkdownColumnAlignment, background: UInt32?) -> some View {
        let frameAlignment: Alignment = alignment == .center ? .center : (alignment == .trailing ? .trailing : .leading)
        text(runs, role)
            .multilineTextAlignment(alignment == .center ? .center : (alignment == .trailing ? .trailing : .leading))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: Self.tableTextWidth, alignment: frameAlignment)
            .padding(.horizontal, Self.tableCellPadding).padding(.vertical, 5)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(background.map { frameColor($0) } ?? .clear)
            .overlay(Rectangle().strokeBorder(frameColor(theme.tableLine), lineWidth: 0.5))
    }
}
