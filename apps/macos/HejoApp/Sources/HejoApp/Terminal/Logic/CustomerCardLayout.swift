// HEJO v1 10단계(갈래 D). 고객 채널 카드(`Message.card`)를 화면에 그리는 계산. 순수 값이라 시험한다.
// 계약 5절 `CustomerCard`: 모르는 type·kind·role·tone·키는 무시하고, 그릴 수 없으면 `markdown`을 글로 보여 준다.
import Foundation
import HejoCore

/// 카드를 위에서 아래로 그릴 요소 목록. `CustomerCard`(계약 모양)에서 그릴 수 있는 것만 뽑아 평평하게 만든다.
struct CustomerCardLayout: Equatable, Sendable {
    enum Element: Equatable, Sendable {
        /// `role`이 없거나 모르는 값이면 본문(`body`)으로 그린다.
        case text(role: CustomerCardTextRole, text: String, tone: CustomerCardTone?)
        case badge(text: String, tone: CustomerCardTone?)
        case divider

        /// 소리·요약용 글(구분선은 `nil`).
        var plainText: String? {
            switch self {
            case .text(_, let text, _), .badge(let text, _): return text
            case .divider: return nil
            }
        }
    }

    struct Section: Equatable, Sendable {
        /// `true`면 항목을 가로로 늘어놓는다(`layout == "row"`).
        var isRow: Bool
        var elements: [Element]
    }

    /// 접기 기준: 추정 줄 수가 이보다 많으면 기본 접힘(`더 보기`)으로 그린다.
    static let foldLineLimit = 10
    /// 접었을 때 보이는 높이(pt). 뷰가 쓴다.
    static let foldedHeight: Double = 190
    /// 글 한 줄에 들어간다고 보는 글자 수(줄 수 추정용).
    private static let charactersPerLine = 28

    var sections: [Section]

    /// 그릴 것이 있는 카드만 만든다. 그릴 수 있는 구획이 하나도 없으면 `nil`(= 글로 대신 보인다).
    init?(card: CustomerCard) {
        var result: [Section] = []
        for block in card.cards {
            var blockSections: [Section] = []
            for section in block.sections {
                let elements = section.knownItems.compactMap(Self.element(from:))
                if !elements.isEmpty { blockSections.append(Section(isRow: section.isRow, elements: elements)) }
            }
            guard !blockSections.isEmpty else { continue }
            // 카드가 둘 이상이면 카드 사이에 구분선을 넣는다.
            if !result.isEmpty { result.append(Section(isRow: false, elements: [.divider])) }
            result += blockSections
        }
        guard !result.isEmpty else { return nil }
        sections = result
    }

    private static func element(from item: CustomerCardElement) -> Element? {
        switch item {
        case .text(let role, let text, let tone): return .text(role: role ?? .body, text: text, tone: tone)
        case .badge(let text, let tone): return .badge(text: text, tone: tone)
        case .divider: return .divider
        case .unknown: return nil
        }
    }

    var elements: [Element] { sections.flatMap(\.elements) }

    /// 카드 제목: 첫 `heading` 글, 없으면 첫 글, 없으면 첫 배지.
    var title: String? {
        let all = elements
        for case .text(.heading, let text, _) in all where !text.isEmpty { return text }
        for case .text(_, let text, _) in all where !text.isEmpty { return text }
        for case .badge(let text, _) in all where !text.isEmpty { return text }
        return nil
    }

    /// 카드 전체의 읽기 쉬운 라벨: `고객 카드, <제목>, <다음 항목 몇 개>`.
    var accessibilitySummary: String {
        var parts = ["고객 카드"]
        let title = self.title
        if let title { parts.append(Self.shortened(title, 40)) }
        var skippedTitle = false
        var details: [String] = []
        for element in elements {
            guard let text = element.plainText, !text.isEmpty else { continue }
            if !skippedTitle, text == title { skippedTitle = true; continue }
            details.append(Self.shortened(text, 30))
            if details.count == 3 { break }
        }
        return (parts + details).joined(separator: ", ")
    }

    /// 카드 글 전체(줄바꿈으로 구분, 가로 구획은 ` · `). 접근성 값으로 쓴다.
    var plainText: String {
        sections.map { section in
            section.elements.compactMap(\.plainText).filter { !$0.isEmpty }.joined(separator: section.isRow ? " · " : "\n")
        }
        .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// 화면에서 차지할 줄 수의 추정(접기 판단용). 가로 구획은 가장 긴 항목, 세로 구획은 항목의 합.
    var estimatedLines: Int {
        sections.reduce(0) { total, section in
            let lines = section.elements.map(Self.lines(of:))
            return total + (section.isRow ? (lines.max() ?? 0) : lines.reduce(0, +))
        }
    }

    /// 길어서 접을 수 있는가(`더 보기`·`접기` 버튼을 보인다).
    var needsFolding: Bool { estimatedLines > Self.foldLineLimit }

    private static func lines(of element: Element) -> Int {
        switch element {
        case .text(_, let text, _):
            let paragraphs = text.split(separator: "\n", omittingEmptySubsequences: false)
            return paragraphs.reduce(0) { $0 + max(1, ($1.count + charactersPerLine - 1) / charactersPerLine) }
        case .badge, .divider: return 1
        }
    }

    private static func shortened(_ text: String, _ limit: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }
}

/// 직원 메시지를 카드로 그릴지 글로 그릴지, 카드 아래 버튼을 언제 보일지 정하는 규칙.
enum CustomerCardRules {
    /// 카드 칸은 분할 과정에서 공백과 줄바꿈을 잃는다. 대조에만 쓰고 원문은 markdown에서 가져온다.
    static func instagramReplyText(card: CustomerCard, isInstagram: Bool) -> String? {
        guard isInstagram else { return nil }
        var label: String?
        var body = ""
        var reason = ""
        for block in card.cards {
            var collecting = false
            for section in block.sections {
                if section.layout != nil { collecting = false }
                for item in section.items {
                    if case .text(.caption, let text, _) = item, text == "보낼 답장" || text == "보낸 답장" {
                        guard label == nil, section.layout == nil else { return nil }
                        label = text
                        collecting = true
                        continue
                    }
                    guard collecting else { continue }
                    switch item {
                    case .text(.body, let text, _) where reason.isEmpty:
                        body += text
                    case .text(.caption, let text, _) where !reason.isEmpty || text.hasPrefix("근거:"):
                        reason += text
                    default:
                        collecting = false
                    }
                }
            }
        }
        let expected = replyComparison(body)
        guard let label, !expected.isEmpty else { return nil }

        var source = card.markdown[...]
        if !reason.isEmpty {
            guard let boundary = source.range(of: "\n\n근거:", options: .backwards),
                replyComparison(source[boundary.lowerBound...]) == replyComparison(reason)
            else { return nil }
            source = source[..<boundary.lowerBound]
        }

        // 고객 글에도 같은 표지가 있을 수 있어 문단 첫 줄과 뒤따르는 본문 전체를 확인한다.
        var match: Substring?
        var remaining = source
        while let marker = remaining.range(of: label + "\n") {
            remaining = source[marker.upperBound...]
            guard marker.lowerBound == source.startIndex || source[..<marker.lowerBound].hasSuffix("\n\n"),
                replyComparison(remaining) == expected
            else { continue }
            guard match == nil else { return nil }
            match = remaining
        }
        return match.map { String($0) }
    }

    /// 칸 경계에서 사라진 공백을 구분할 수 없어 비교할 때만 모든 공백과 생성기가 지우는 문자를 제외한다.
    private static func replyComparison(_ text: some StringProtocol) -> [Unicode.Scalar] {
        text.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0...0x1F, 0x200B, 0x2060, 0xFEFF, 0x202A...0x202E, 0x2066...0x2069: return false
            default: return !scalar.properties.isWhitespace
            }
        }
    }

    /// 카드 모양으로 그릴 메시지의 배치. `card`가 없거나(`nil`) 그릴 수 없는 모양(`isDrawable`이 거짓)이면 `nil`이다(글로 대신 보인다).
    static func layout(for message: Message) -> CustomerCardLayout? {
        guard let card = message.card, card.isDrawable else { return nil }
        return CustomerCardLayout(card: card)
    }

    /// 카드로 그리지 않을 때 보이는 글. 카드가 있는데 `text`가 비었으면 `card.markdown`을 쓴다.
    static func fallbackText(for message: Message) -> String {
        if message.text.isEmpty, let markdown = message.card?.markdown { return markdown }
        return message.text
    }

    /// 지금 눌릴 수 있는 카드 버튼. 주제의 **마지막 메시지가 카드일 때만** 그 카드의 `next`(빈 글자·중복 뺀 것)를 돌려준다.
    /// 아래쪽에 아직 불러오지 않은 메시지가 있으면(`hasMoreBelow`) 마지막 메시지를 알 수 없으므로 버튼이 없다.
    static func activeButtons(in messages: [Message], hasMoreBelow: Bool = false) -> (messageID: String, labels: [String])? {
        guard !hasMoreBelow, let last = messages.max(by: { $0.seq < $1.seq }) else { return nil }
        var seen = Set<String>()
        let labels = Message.lastCardNextButtons(in: messages).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0).inserted
        }
        return labels.isEmpty ? nil : (last.id, labels)
    }

    /// 이 메시지 아래 보일 버튼 글자(마지막 카드가 아니면 빈 배열).
    static func buttons(for message: Message, in messages: [Message], hasMoreBelow: Bool = false) -> [String] {
        guard let active = activeButtons(in: messages, hasMoreBelow: hasMoreBelow), active.messageID == message.id else { return [] }
        return active.labels
    }

    /// 버튼의 접근성 이름.
    static func buttonAccessibilityName(_ label: String) -> String { "고객 카드 버튼 \(label)" }

    /// 접기 버튼의 글자와 접근성 이름.
    static func foldTitle(expanded: Bool) -> String { expanded ? "접기" : "더 보기" }
    static func foldAccessibilityName(expanded: Bool) -> String { expanded ? "고객 카드 접기" : "고객 카드 더 보기" }
}
