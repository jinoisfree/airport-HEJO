import Foundation

/// 두 줄기(줄, 문단, 칸)의 가장 긴 공통 부분을 찾는다.
enum ArtifactSequenceDiff {
    enum Step: Equatable, Sendable {
        case same(old: Int, new: Int)
        /// 공통 부분 사이의 다른 부분. 한쪽은 빌 수 있다.
        case gap(old: Range<Int>, new: Range<Int>)
    }

    /// 앞에서부터 차례로, 두 줄기를 빠짐없이 덮는다.
    static func steps<Key: Hashable>(_ old: [Key], _ new: [Key]) -> [Step] {
        var steps: [Step] = []
        var i = 0
        var j = 0
        for (o, n) in matches(old, new) {
            if o > i || n > j { steps.append(.gap(old: i..<o, new: j..<n)) }
            steps.append(.same(old: o, new: n))
            i = o + 1
            j = n + 1
        }
        if i < old.count || j < new.count { steps.append(.gap(old: i..<old.count, new: j..<new.count)) }
        return steps
    }

    private static func matches<Key: Hashable>(_ old: [Key], _ new: [Key]) -> [(Int, Int)] {
        let shorter = min(old.count, new.count)
        var head = 0
        while head < shorter, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < shorter - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }

        // 한쪽에만 있는 것은 공통 부분이 될 수 없으므로 먼저 뺀다. 전부 다른 큰 글이 여기서 끝난다.
        let oldKeys = Set(old[head..<(old.count - tail)])
        let newKeys = Set(new[head..<(new.count - tail)])
        let oldIndices = (head..<(old.count - tail)).filter { newKeys.contains(old[$0]) }
        let newIndices = (head..<(new.count - tail)).filter { oldKeys.contains(new[$0]) }
        var ids: [Key: Int] = [:]
        for index in oldIndices where ids[old[index]] == nil { ids[old[index]] = ids.count }
        var search = ArtifactSnakeSearch(oldIndices.map { ids[old[$0]] ?? -1 }, newIndices.map { ids[new[$0]] ?? -1 })

        return (0..<head).map { ($0, $0) }
            + search.run().map { (oldIndices[$0.0], newIndices[$0.1]) }
            + (0..<tail).map { (old.count - tail + $0, new.count - tail + $0) }
    }
}

/// Myers의 선형 메모리 방법: 앞과 뒤에서 함께 더듬어 만난 자리에서 둘로 나눈다.
/// 더듬는 깊이에 상한을 두어, 줄이 크게 뒤섞인 아주 긴 글에서는 가장 긴 것이 아닐 수 있지만 늘 바른 공통 부분을 준다.
private struct ArtifactSnakeSearch {
    private enum Work {
        case box(Range<Int>, Range<Int>)
        case run(Int, Int, count: Int)
    }

    private let a: [Int]
    private let b: [Int]
    private let limit: Int
    /// 대각선 0의 자리.
    private let zero: Int
    private var forward: [Int]
    private var backward: [Int]

    init(_ a: [Int], _ b: [Int]) {
        self.a = a
        self.b = b
        // 전체 일의 양이 (a + b) × limit에 비례하므로 길이에 맞춰 줄인다. 양쪽 3,000줄이면 1,000이다.
        limit = max(64, 6_000_000 / max(1, a.count + b.count))
        zero = min(limit, (a.count + b.count + 1) / 2) + 2
        forward = Array(repeating: 0, count: zero * 2 + 1)
        backward = forward
    }

    mutating func run() -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        var work: [Work] = [.box(0..<a.count, 0..<b.count)]
        while let next = work.popLast() {
            switch next {
            case .run(let i, let j, let count):
                for step in 0..<count { pairs.append((i + step, j + step)) }
            case .box(let rows, let columns):
                var (a0, a1, b0, b1) = (rows.lowerBound, rows.upperBound, columns.lowerBound, columns.upperBound)
                while a0 < a1, b0 < b1, a[a0] == b[b0] {
                    pairs.append((a0, b0))
                    a0 += 1
                    b0 += 1
                }
                var tail = 0
                while a0 < a1, b0 < b1, a[a1 - 1] == b[b1 - 1] {
                    a1 -= 1
                    b1 -= 1
                    tail += 1
                }
                if tail > 0 { work.append(.run(a1, b1, count: tail)) }
                guard a0 < a1, b0 < b1 else { continue }
                let (x, y) = split(a0, a1, b0, b1)
                work.append(.box(x..<a1, y..<b1))
                work.append(.box(a0..<x, b0..<y))
            }
        }
        return pairs
    }

    /// 가장 짧은 고침이 지나는 자리. 양 끝을 뗀 상자만 받으므로 상자의 모서리가 나오지 않는다.
    private mutating func split(_ a0: Int, _ a1: Int, _ b0: Int, _ b1: Int) -> (Int, Int) {
        let n = a1 - a0
        let m = b1 - b0
        let delta = n - m
        let odd = delta % 2 != 0
        forward[zero + 1] = 0
        backward[zero + 1] = 0
        for d in 0...min(limit, (n + m + 1) / 2) {
            for k in stride(from: -d, through: d, by: 2) {
                var x = k == -d || (k != d && forward[zero + k - 1] < forward[zero + k + 1]) ? forward[zero + k + 1] : forward[zero + k - 1] + 1
                while x < n, x - k < m, a[a0 + x] == b[b0 + x - k] { x += 1 }
                forward[zero + k] = x
                if odd, abs(delta - k) < d, x + backward[zero + delta - k] >= n { return (a0 + x, b0 + x - k) }
            }
            for k in stride(from: -d, through: d, by: 2) {
                var x = k == -d || (k != d && backward[zero + k - 1] < backward[zero + k + 1]) ? backward[zero + k + 1] : backward[zero + k - 1] + 1
                while x < n, x - k < m, a[a1 - 1 - x] == b[b1 - 1 - x + k] { x += 1 }
                backward[zero + k] = x
                if !odd, abs(delta - k) <= d, x + forward[zero + delta - k] >= n { return (a1 - x, b1 - x + k) }
            }
        }
        // 상한에 닿았다. 앞에서 가장 멀리 간 자리에서 나눈다.
        var best = (x: n / 2, y: m / 2)
        var reach = 0
        for k in stride(from: -limit, through: limit, by: 2) {
            let x = forward[zero + k]
            let y = x - k
            if x <= n, y <= m, x + y > reach {
                best = (x, y)
                reach = x + y
            }
        }
        return (a0 + best.x, b0 + best.y)
    }
}
