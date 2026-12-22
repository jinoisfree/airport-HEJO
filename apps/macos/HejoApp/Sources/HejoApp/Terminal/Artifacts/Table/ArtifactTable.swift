import Foundation

/// CSV 표. 첫 줄이 머리다.
struct ArtifactTable: Equatable, Sendable {
    var rows: [[String]]

    init(rows: [[String]]) { self.rows = rows }

    init(csv: String) {
        rows = csv.split(whereSeparator: \.isNewline).map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
    }

    var csv: String { rows.map { $0.joined(separator: ",") }.joined(separator: "\n") }
    var columnCount: Int { rows.map(\.count).max() ?? 0 }
}
