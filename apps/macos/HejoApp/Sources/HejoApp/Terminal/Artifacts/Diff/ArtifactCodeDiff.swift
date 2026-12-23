import Foundation

/// 웹페이지와 그림(SVG)의 코드 줄 비교.
enum ArtifactCodeDiff {
    struct Line: Equatable, Sendable {
        var change: ArtifactDiffChange
        /// 1부터 세는 줄 번호.
        var oldNumber: Int?
        var newNumber: Int?
        var text: String
    }

    /// 바뀐 곳의 앞뒤로 남기는 같은 줄 수.
    static let context = 3

    static func make(old: String, new: String) -> [Line] {
        let old = ArtifactDiff.lines(old)
        let new = ArtifactDiff.lines(new)
        var lines: [Line] = []
        for step in ArtifactSequenceDiff.steps(old, new) {
            switch step {
            case .same(let o, let n): lines.append(Line(change: .same, oldNumber: o + 1, newNumber: n + 1, text: new[n]))
            case .gap(let o, let n):
                lines += o.map { Line(change: .removed, oldNumber: $0 + 1, text: old[$0]) }
                lines += n.map { Line(change: .added, newNumber: $0 + 1, text: new[$0]) }
            }
        }
        return lines
    }

    /// 접을 자리. 한 줄뿐이면 접어도 짧아지지 않으므로 그대로 둔다.
    static func folds(_ lines: [Line]) -> [Range<Int>] {
        var folds: [Range<Int>] = []
        var start = 0
        while start < lines.count {
            guard lines[start].change == .same else {
                start += 1
                continue
            }
            let end = lines[start...].firstIndex { $0.change != .same } ?? lines.count
            let from = start == 0 ? 0 : start + context
            let to = end == lines.count ? end : end - context
            if to - from > 1 { folds.append(from..<to) }
            start = end
        }
        return folds
    }
}
