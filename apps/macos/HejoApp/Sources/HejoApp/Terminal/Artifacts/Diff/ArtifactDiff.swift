import Foundation
import HejoCore
import os

struct ArtifactDiffCount: Equatable, Sendable {
    var added = 0
    var removed = 0
}

/// 조각이 어느 판에 있는가.
enum ArtifactDiffChange: Equatable, Sendable { case same, added, removed }

/// 두 판의 비교 계산.
enum ArtifactDiff {
    /// 띠에 보이는 '추가 n'·'삭제 n'. 화면이 그리는 `result`에서 세므로 색이 칠해진 덩어리 수와 같다.
    static func count(kind: ArtifactKind, old: String, new: String) -> ArtifactDiffCount {
        // 띠는 다시 그려질 때마다 부른다. 내용은 남기지 않고 마지막 답만 기억한다.
        var hasher = Hasher()
        hasher.combine(kind)
        hasher.combine(old)
        hasher.combine(new)
        let key = hasher.finalize()
        if let last = last.withLock({ $0 }), last.key == key { return last.count }
        let count = result(kind: kind, old: old, new: new).count
        last.withLock { $0 = (key, count) }
        return count
    }

    private static let last = OSAllocatedUnfairLock<(key: Int, count: ArtifactDiffCount)?>(initialState: nil)

    static func result(kind: ArtifactKind, old: String, new: String) -> ArtifactDiffResult {
        switch kind {
        case .document:
            return .document(ArtifactDocumentDiff.make(old: old, new: new))
        case .table:
            if let table = ArtifactTableDiff(old: old, new: new) { return .table(table) }
            return .code(ArtifactCodeDiff.make(old: old, new: new))
        case .web, .image, .file, .unknown:
            return .code(ArtifactCodeDiff.make(old: old, new: new))
        }
    }

    /// 줄바꿈 종류를 LF 하나로 맞춘다.
    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// 줄로 나눈다. 글 끝의 줄바꿈은 빈 줄로 치지 않는다.
    static func lines(_ text: String) -> [String] {
        var lines = normalized(text).components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }
}

enum ArtifactDiffResult: Equatable, Sendable {
    case document([ArtifactDocumentDiff.Piece])
    case table(ArtifactTableDiff)
    case code([ArtifactCodeDiff.Line])

    var count: ArtifactDiffCount {
        switch self {
        case .document(let pieces): ArtifactDocumentDiff.count(pieces)
        case .table(let table): table.count
        case .code(let lines): ArtifactDiffCount(changes: lines.map(\.change))
        }
    }
}

extension ArtifactDiffCount {
    init(changes: some Sequence<ArtifactDiffChange>) {
        for change in changes { add(change) }
    }

    mutating func add(_ change: ArtifactDiffChange) {
        switch change {
        case .same: break
        case .added: added += 1
        case .removed: removed += 1
        }
    }
}
