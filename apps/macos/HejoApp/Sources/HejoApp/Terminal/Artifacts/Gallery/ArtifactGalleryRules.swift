import Foundation
import HejoCore

// 목록 화면의 판단과 계산. 화면 없이 시험한다.

/// 벨트 아래에 보일 것.
enum ArtifactGalleryBody: Equatable {
    case items
    /// 처음 읽는 중.
    case loading
    case unsupported
    case failed(String)
    /// 아직 하나도 만들지 않았다.
    case empty
    case noMatch
    case trashEmpty
    /// 벨트나 끊김 띠만 보인다.
    case blank
}

/// 날짜로 나눈 묶음 하나. 이름순이면 머리 없는 묶음 하나다.
struct ArtifactGallerySection: Identifiable {
    var id: String
    var title: String?
    var items: [Artifact]
    /// 더 읽을 것이 있어 아직 다 세지 못했으면 `nil`.
    var count: Int?
}

/// 출발 안내판의 열. FLIGHT·제목·`···`는 늘 보인다.
enum ArtifactBoardColumn: CaseIterable {
    case kind, gate, person, date, tail

    static let flightWidth: CGFloat = 86
    static let menuWidth: CGFloat = 52
    static let minimumTitle: CGFloat = 200

    var width: CGFloat {
        switch self {
        case .kind, .gate: 88
        case .person: 108
        case .date: 102
        case .tail: 86
        }
    }

    var title: String {
        switch self {
        case .kind: "종류"
        case .gate: "게이트"
        case .person: "직원"
        case .date: "날짜"
        case .tail: ""
        }
    }

    /// 제목 자리가 남을 때까지 덜 중요한 열부터 뺀다.
    static func visible(width: CGFloat) -> [ArtifactBoardColumn] {
        var columns = allCases
        for drop in [ArtifactBoardColumn.gate, .tail, .kind, .person, .date] {
            let title = width - flightWidth - menuWidth - columns.reduce(0) { $0 + $1.width }
            if title >= minimumTitle { break }
            columns.removeAll { $0 == drop }
        }
        return columns
    }
}

enum ArtifactGalleryRules {
    static let cardMinimum: CGFloat = 212
    static let cardSpacing: CGFloat = 16

    // MARK: 무엇을 보일까

    static func body(phase: ArtifactPhase, query: ArtifactQuery, hasItems: Bool, hasBelt: Bool, trash: Int) -> ArtifactGalleryBody {
        if phase == .unsupported { return .unsupported }
        if hasItems { return .items }
        if hasBelt { return .blank }
        switch phase {
        case .loading: return .loading
        case .failed(let message): return .failed(message.isEmpty ? "결과물을 불러오지 못했어요" : message)
        case .offline, .unsupported: return .blank
        case .ready: break
        }
        if query.scope == .trash {
            var rest = query
            rest.scope = nil
            return trash == 0 || rest.isUnfiltered ? .trashEmpty : .noMatch
        }
        return query.isUnfiltered ? .empty : .noMatch
    }

    // MARK: 묶음

    /// 서버가 준 순서를 지키며 나눈다. 오래된 순이면 묶음도 저절로 거꾸로 온다.
    static func sections(_ items: [Artifact], sort: ArtifactQuery.Sort, hasMore: Bool, now: Date,
                         timeZone: TimeZone = .current) -> [ArtifactGallerySection] {
        guard !items.isEmpty else { return [] }
        if sort == .title { return [ArtifactGallerySection(id: "all", title: nil, items: items, count: nil)] }
        var sections: [ArtifactGallerySection] = []
        var positions: [String: Int] = [:]
        for item in items {
            let (id, title) = name(ArtifactDate.group(item.updatedAt, now: now, timeZone: timeZone), now: now, timeZone: timeZone)
            if let position = positions[id] {
                sections[position].items.append(item)
            } else {
                positions[id] = sections.count
                sections.append(ArtifactGallerySection(id: id, title: title, items: [item], count: nil))
            }
        }
        for index in sections.indices where !(hasMore && index == sections.count - 1) {
            sections[index].count = sections[index].items.count
        }
        return sections
    }

    private static func name(_ group: ArtifactDate.Group, now: Date, timeZone: TimeZone) -> (id: String, title: String) {
        switch group {
        case .today: return ("today", "오늘")
        case .week: return ("week", "이번 주")
        case .month(let year, let month):
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let title = calendar.component(.year, from: now) == year ? "\(month)월" : "\(year)년 \(month)월"
            return ("\(year)-\(month)", title)
        }
    }

    // MARK: 글

    /// 카드와 줄의 끝 표시.
    static func tail(_ artifact: Artifact) -> String {
        if artifact.daily { return "매일 갱신" }
        if let file = artifact.file { return file.formatName }
        return artifact.version > 1 ? "\(artifact.version)판" : ""
    }

    static func summary(_ belt: ArtifactBelt) -> String {
        let working = belt.requests.filter { $0.state == .working }
        let revising = working.filter { $0.mode == .revise }.count
        let parts = [
            ("새 결과물", belt.unread.count), ("만드는 중", working.count - revising), ("고치는 중", revising),
            ("실패", belt.requests.filter { $0.state == .failed }.count),
            ("결과물 없음", belt.requests.filter { $0.state == .empty }.count),
        ]
        return parts.filter { $0.1 > 0 }.map { "\($0.0) \($0.1)개" }.joined(separator: ", ")
    }

    /// 벨트에 올라온 것의 이름표. 같은 결과물의 새 판은 다른 짐이다.
    static func bagKeys(_ belt: ArtifactBelt) -> Set<String> {
        Set(belt.unread.map { "\($0.id)@\($0.version)" } + belt.requests.map(\.messageID))
    }

    /// 검색에 걸린 글을 한 줄에 보이게 줄인다: 첫 일치 앞은 여덟 글자만 남긴다.
    static func snippet(_ match: String, query: String) -> [(text: String, marked: Bool)] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, let first = match.range(of: needle, options: .caseInsensitive) else { return [(match, false)] }
        let start = match.index(first.lowerBound, offsetBy: -8, limitedBy: match.startIndex) ?? match.startIndex
        var parts: [(text: String, marked: Bool)] = []
        var rest = start
        while let hit = match.range(of: needle, options: .caseInsensitive, range: rest..<match.endIndex) {
            if hit.lowerBound > rest { parts.append((String(match[rest..<hit.lowerBound]), false)) }
            parts.append((String(match[hit]), true))
            rest = hit.upperBound
        }
        if rest < match.endIndex { parts.append((String(match[rest...]), false)) }
        if start > match.startIndex { parts.insert(("…", false), at: 0) }
        return parts
    }

    // MARK: 방향키

    enum Direction { case up, down, left, right }

    static func columnCount(width: CGFloat) -> Int {
        max(1, Int((width + cardSpacing) / (cardMinimum + cardSpacing)))
    }

    /// 화면에 놓인 줄. 묶음이 바뀌면 새 줄에서 시작한다.
    static func rows(_ sections: [ArtifactGallerySection], columns: Int) -> [[String]] {
        sections.flatMap { section in
            stride(from: 0, to: section.items.count, by: columns).map { start in
                section.items[start..<min(start + columns, section.items.count)].map(\.id)
            }
        }
    }

    /// 옮겨 갈 곳. 처음이면 첫 것이고, 끝에서는 그 자리에 머문다.
    static func step(from id: String?, _ direction: Direction, rows: [[String]]) -> String? {
        guard let id, let row = rows.firstIndex(where: { $0.contains(id) }), let column = rows[row].firstIndex(of: id) else {
            return rows.first?.first
        }
        switch direction {
        case .left: return column > 0 ? rows[row][column - 1] : (row > 0 ? rows[row - 1].last : id)
        case .right: return column + 1 < rows[row].count ? rows[row][column + 1] : (row + 1 < rows.count ? rows[row + 1].first : id)
        case .up: return row > 0 ? rows[row - 1][min(column, rows[row - 1].count - 1)] : id
        case .down: return row + 1 < rows.count ? rows[row + 1][min(column, rows[row + 1].count - 1)] : id
        }
    }
}
