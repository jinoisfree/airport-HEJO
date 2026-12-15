import Foundation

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
    static let minimumWidth = 280 + 174 + 380 + 2 * divider
    let content: Double
    let topics: Double
    let chat: Double

    init(width: Double, topics: Double, chat: Double) {
        let space = max(Self.minimumWidth, width) - 2 * Self.divider
        let middle = topics > 0 ? topics : (space * 0.238).rounded()
        self.topics = min(max(middle, 174), space - 660)
        let right = chat > 0 ? chat : space - (space * 0.324).rounded() - self.topics
        self.chat = min(max(right, 380), space - 280 - self.topics)
        content = space - self.chat - self.topics
    }

    func dragging(chatEdge: Bool, by translation: Double) -> TopicLayout {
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
