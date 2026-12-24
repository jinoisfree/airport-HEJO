// 답 글자를 흐르듯 나타낼 때, 한 장면에 무엇을 얼마나 선명하게 보일지 나타내는 값.
import Foundation

/// 한 장면에서 보일 글자. `solid` 앞은 완전히 선명하고, `alphas`는 `solid..<shown`의 투명도다(`alphas.count == shown - solid`).
struct RevealFrame: Equatable, Sendable {
    var shown: Int
    var solid: Int
    var alphas: [Double]

    /// 모두 보이고 모두 선명하다.
    static let all = RevealFrame(shown: .max, solid: .max, alphas: [])

    /// 전체 번호의 `offset..<offset + count`를 0부터 센 장면. 그 구간이 모두 선명하면 `.all`이다.
    func slice(offset: Int, count: Int) -> RevealFrame {
        if solid == .max || solid - offset >= count { return .all }
        let shown = min(max(shown - offset, 0), count)
        let solid = min(max(solid - offset, 0), shown)
        guard shown > solid else { return RevealFrame(shown: shown, solid: solid, alphas: []) }
        let first = offset + solid - self.solid
        return RevealFrame(shown: shown, solid: solid, alphas: Array(alphas[first..<first + shown - solid]))
    }

    /// 안 보이면 0, 선명하면 1.
    func alpha(at index: Int) -> Double {
        if index < solid { return 1 }
        return index < shown ? alphas[index - solid] : 0
    }
}

/// 보이는 데까지 자른 블록.
struct RevealedBlock: Equatable, Sendable {
    var block: MarkdownBlock
    /// 블록 틀(상자, 선)의 투명도.
    var alpha: Double = 1
    /// 이 블록 끝 글자들의 투명도. 글자마다 서식 조각이 없는 `code`와 `plain`에서만 쓴다.
    var tail: [Double] = []

    /// 옅은 글자가 없다.
    var isSharp: Bool {
        guard alpha == 1, tail.isEmpty else { return false }
        func sharp(_ lines: [[MarkdownInline]]) -> Bool { lines.allSatisfy { $0.allSatisfy { $0.alpha == 1 } } }
        switch block {
        case .heading(_, let content), .paragraph(let content): return sharp([content])
        case .list(let items): return sharp(items.map(\.content))
        case .quote(let meta, let lines): return sharp(lines + [meta ?? []])
        case .callout(_, let lines): return sharp(lines)
        case .table(let table): return sharp(table.header) && table.rows.allSatisfy(sharp)
        case .code, .plain, .rule: return true
        }
    }
}
