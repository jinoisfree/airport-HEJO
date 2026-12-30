import AppKit
import HejoCore
import Observation
import SwiftUI

enum TopicOrder {
    /// 진행 중(계약 6절 active)이거나 새 글이 있으면 0(지금 볼 것), 고정은 1, 나머지는 2. 0에 든 고정 주제는 일이 끝나고 읽으면 고정 자리로 돌아간다.
    static func rank(_ topic: Topic, unread: Bool) -> Int {
        TopicFilter.active.includes(topic) || unread ? 0 : topic.pinOrder != nil ? 1 : 2
    }

    /// 지금 볼 것은 최근순, 고정은 고정한 차례, 나머지는 최근순이다(계약 6절 priority). 시각은 서버의 UTC 초 단위 문자열이다.
    /// 두 시각까지 같으면 원래 목록 순서(인스타 수신 순서, 편명 페이지)를 지킨다.
    static func sorted(_ topics: [Topic], messageTimes: [String: String], unread: (String) -> Bool) -> [Topic] {
        func activity(_ topic: Topic) -> String {
            guard let at = messageTimes[topic.id] else { return topic.lastMessageAt ?? topic.createdAt }
            return max(at, topic.lastMessageAt ?? "")
        }
        let keyed = topics.map { (topic: $0, rank: rank($0, unread: unread($0.id)), at: activity($0)) }
        return keyed.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.rank == 1, a.topic.pinOrder != b.topic.pinOrder { return (a.topic.pinOrder ?? .max) < (b.topic.pinOrder ?? .max) }
            return a.at != b.at ? a.at > b.at : a.topic.createdAt > b.topic.createdAt
        }.map(\.topic)
    }

    /// 표시 순서의 아래쪽도 로더에는 편명 페이지의 아래쪽으로 알린다. 페이지 밖에서 도착한 줄은 제외한다.
    static func anchor(at index: Int, count: Int, page: [Topic]) -> String? {
        guard !page.isEmpty else { return nil }
        return page[max(0, index - (count - page.count))].id
    }
}

/// 가리키고 누르는 동안만 줄 위치를 기억한다. 포인터가 멎으면 목록을 떠나지 않아도 풀린다.
@MainActor @Observable final class TopicRowOrder {
    private var positions: [String: Int]?
    /// 멈춰 둔 줄의 칸(`TopicOrder.rank`). 가리키는 동안 일이 끝나도 줄이 다른 칸으로 뛰지 않는다.
    @ObservationIgnored private var ranks: [String: Int] = [:]
    @ObservationIgnored private var release: Task<Void, Never>?
    @ObservationIgnored var pressing: @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    var held: Bool { positions != nil }

    func hover<Row: Identifiable>(_ inside: Bool, rows: [Row], rank: (Row) -> Int = { _ in 2 }) where Row.ID == String {
        release?.cancel()
        guard inside || pressing() else { positions = nil; return }
        if positions == nil {
            positions = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
            ranks = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, rank($0)) })
        }
        release = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            while !Task.isCancelled, self?.pressing() == true {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !Task.isCancelled { self?.positions = nil }
        }
    }

    /// 멈춰 둔 동안 새로 온 줄은 맨 끝에 놓이므로 마지막 칸이다.
    func rank(of id: String, now: Int) -> Int { positions == nil ? now : ranks[id] ?? 2 }

    func arranged<Row: Identifiable>(_ rows: [Row]) -> [Row] where Row.ID == String {
        guard let positions else { return rows }
        return rows.sorted { (positions[$0.id] ?? .max) < (positions[$1.id] ?? .max) }
    }
}

extension View {
    /// 멈춘 지 오래된 뒤 그 자리에서 누르는 경우도 보호한다. 행의 Button이 선택을 처리한다.
    func protectTopicOrder<Row: Identifiable>(
        _ order: TopicRowOrder, rows: [Row], rank: @escaping (Row) -> Int = { _ in 2 }
    ) -> some View where Row.ID == String {
        onContinuousHover { phase in
            switch phase {
            case .active: order.hover(true, rows: rows, rank: rank)
            case .ended: order.hover(false, rows: rows)
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in order.hover(true, rows: rows, rank: rank) })
    }
}

enum TopicActivity {
    static func opacity(at seconds: Double) -> Double {
        0.74 + 0.26 * cos(2 * .pi * seconds / 2.6)
    }

    static func phase(at seconds: Double, offset: Double = 0) -> Double {
        (seconds / 3.8 + offset).truncatingRemainder(dividingBy: 1)
    }
}

struct TopicLayout {
    static let divider = 10.0
    static let twoColumnMinimum = 174 + 380 + divider
    static let minimumWidth = 280 + divider + twoColumnMinimum
    let content: Double
    let topics: Double
    let chat: Double

    init(width: Double, topics: Double, chat: Double, showsContent: Bool = true) {
        if !showsContent {
            let space = max(Self.twoColumnMinimum, width) - Self.divider
            content = 0
            self.topics = min(max(topics > 0 ? topics : (space * 0.32).rounded(), 174), space - 380)
            self.chat = space - self.topics
            return
        }
        let space = max(Self.minimumWidth, width) - 2 * Self.divider
        let middle = topics > 0 ? topics : (space * 0.238).rounded()
        self.topics = min(max(middle, 174), space - 660)
        let right = chat > 0 ? chat : space - (space * 0.324).rounded() - self.topics
        self.chat = min(max(right, 380), space - 280 - self.topics)
        content = space - self.chat - self.topics
    }

    func dragging(chatEdge: Bool, by translation: Double) -> TopicLayout {
        if content == 0 {
            guard chatEdge else { return self }
            return TopicLayout(width: topics + chat + Self.divider,
                               topics: max(174, topics + translation), chat: 0, showsContent: false)
        }
        let delta = chatEdge
            ? min(max(translation, 174 - topics), chat - 380)
            : min(max(translation, 280 - content), topics - 174)
        return TopicLayout(width: content + topics + chat + 2 * Self.divider,
                           topics: topics + (chatEdge ? delta : -delta),
                           chat: chatEdge ? chat - delta : chat)
    }

    static func linkY(row: CGRect, viewport: CGRect) -> CGFloat? {
        let visible = row.intersection(viewport)
        return visible.height >= 10 ? visible.midY : nil
    }
}

struct TopicResults {
    private let matches: [TopicRowData]

    init(_ rows: [TopicRowData], search: String) {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        matches = query.isEmpty ? rows : rows.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.preview.localizedCaseInsensitiveContains(query)
        }
    }

    func rows(_ filter: TopicListFilter) -> [TopicRowData] {
        switch filter {
        case .all: matches.filter { !$0.archived }
        case .active: matches.filter { !$0.completed && !$0.archived }
        case .completed: matches.filter { $0.completed && !$0.archived }
        case .archived: matches.filter(\.archived)
        }
    }
}
