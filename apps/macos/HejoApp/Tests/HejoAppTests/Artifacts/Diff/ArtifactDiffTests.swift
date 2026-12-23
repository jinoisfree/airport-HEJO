import AppKit
import HejoCore
import Testing
@testable import HejoApp

/// 기대값은 모두 두 판을 나란히 놓고 손으로 셌다.
@Suite("아티팩트 판 비교 계산")
struct ArtifactDiffTests {
    private func count(_ kind: ArtifactKind, _ old: String, _ new: String) -> [Int] {
        let count = ArtifactDiff.count(kind: kind, old: old, new: new)
        return [count.added, count.removed]
    }

    // MARK: 문서

    private let trip = """
    # 제주 여행

    2박 3일 일정입니다.

    - 우도
    - 시장 구경
      - 고기 국수
    - 공항

    | 항목 | 값 |
    | --- | --- |
    | 숙소 | 30만 |
    | 식사 | 12만 |

    끝.
    """

    @Test func 같은_글은_바뀐_것이_없다() {
        #expect(count(.document, trip, trip) == [0, 0])
        #expect(count(.document, trip, trip.replacingOccurrences(of: "\n", with: "\r\n")) == [0, 0])
        #expect(count(.table, "가,나\n1,2", "가,나\r\n1,2\r\n") == [0, 0])
        #expect(count(.web, "<p>\n</p>", "<p>\r\n</p>") == [0, 0])
        #expect(count(.image, "", "") == [0, 0])
    }

    @Test(arguments: [
        ("2박 3일 일정입니다.", "3박 4일 일정입니다.", 1, 1),
        ("- 시장 구경\n", "- 시장 구경\n- 비 오면 박물관\n", 1, 0),
        ("- 우도\n", "", 0, 1),
        ("  - 고기 국수", "  - 흑돼지", 1, 1),
        ("# 제주 여행", "## 제주 여행", 1, 1),
        ("끝.", "끝.\n\n---\n\n덧붙임", 2, 0),
        ("| 식사 | 12만 |", "| 식사 | 15만 |", 1, 1),
        ("| 식사 | 12만 |", "| 식사 | 12만 |\n| 교통 | 5만 |", 1, 0),
        // 칸의 여백만 다른 것은 같은 줄이다.
        ("| 식사 | 12만 |", "|식사|12만|", 0, 0),
        // 머리가 바뀐 표는 옛 표와 새 표를 통째로 보인다.
        ("| 항목 | 값 |", "| 항목 | 금액 |", 1, 1),
    ])
    func 문서는_문단과_목록_줄과_표_줄로_센다(from: String, to: String, added: Int, removed: Int) {
        let next = trip.replacingOccurrences(of: from, with: to)
        #expect(next != trip)
        #expect(count(.document, trip, next) == [added, removed])
        #expect(count(.document, next, trip) == [removed, added])
    }

    @Test func 번호_목록_가운데에_넣으면_뒤_번호는_바뀐_것으로_치지_않는다() {
        #expect(count(.document, "1. 가\n2. 나\n3. 다", "1. 가\n2. 새것\n3. 나\n4. 다") == [1, 0])
    }

    @Test func 긴_울타리_안의_짧은_울타리는_내용이다() {
        let text = "````md\n```\n# 안\n```\n````\n끝"
        #expect(ArtifactDocumentDiff.units(text).count == 2)
        #expect(count(.document, text, text.replacingOccurrences(of: "# 안", with: "# 밖")) == [1, 1])
        // 코드 안에서는 줄 끝 공백도 다른 글이다.
        #expect(count(.document, "```\na\n```", "```\na  \n```") == [1, 1])
    }

    @Test func 코드_블록은_한_덩이다() {
        #expect(count(.document, "```\n# 가\n\n- 나\n```\n뒤", "```\n# 가\n\n- 다\n```\n뒤") == [1, 1])
    }

    /// 화면에 붙는 기호의 수가 센 수와 같고, 자리를 맞추려고 함께 그린 줄은 남지 않는다.
    @Test func 문서_화면의_표시_수는_센_수와_같다() {
        let new = trip
            .replacingOccurrences(of: "2박", with: "3박")
            .replacingOccurrences(of: "  - 고기 국수\n", with: "  - 흑돼지\n  - 갈치\n")
            .replacingOccurrences(of: "- 공항\n", with: "- 공항\n\n---\n")
            .replacingOccurrences(of: "| 식사 | 12만 |", with: "| 식사 | 15만 |\n| 교통 | 5만 |")
        let pieces = ArtifactDocumentDiff.make(old: trip, new: new)
        // 추가: 문단, 흑돼지, 갈치, 선, 식사, 교통. 삭제: 문단, 고기 국수, 식사.
        #expect(ArtifactDocumentDiff.count(pieces) == ArtifactDiffCount(added: 6, removed: 3))
        let text = ArtifactDiffText.make(pieces).string
        #expect(text.components(separatedBy: ArtifactDiffText.addedSign).count - 1 == 6)
        #expect(text.components(separatedBy: ArtifactDiffText.removedSign).count - 1 == 3)
        for word in ["제주 여행", "3일 일정", "우도", "시장 구경", "고기 국수", "흑돼지", "갈치", "공항", "숙소", "12만", "15만", "교통", "끝."] {
            #expect(text.contains(word), "\(word)")
        }
        #expect(!text.contains("x"))
    }

    // MARK: 표

    private let table = "모델,무게,가격\nA,1.4,219\nB,1.1,168\nC,2.1,289"

    @Test(arguments: [
        ("바뀐 칸", "모델,무게,가격\nA,1.4,219\nB,1.1,172\nC,2.1,289", 1, 1),
        ("비운 칸", "모델,무게,가격\nA,1.4,219\nB,,168\nC,2.1,289", 0, 1),
        ("넣은 줄", "모델,무게,가격\nA,1.4,219\nD,1.8,199\nB,1.1,168\nC,2.1,289", 1, 0),
        ("넣은 열", "모델,배터리,무게,가격\nA,17,1.4,219\nB,14,1.1,168\nC,12,2.1,289", 1, 0),
        ("넣은 열과 바뀐 칸", "모델,무게,가격,평\nA,1.4,219,좋음\nB,1.1,172,\nC,2.1,289,무거움", 2, 1),
        ("열 이름", "모델,무게(kg),가격\nA,1.4,219\nB,1.1,168\nC,2.1,289", 1, 1),
        ("첫 칸", "모델,무게,가격\nA,1.4,219\nB2,1.1,168\nC,2.1,289", 1, 1),
        ("첫 칸과 넣은 줄", "모델,무게,가격\nA,1.4,219\nB2,1.1,168\nD,9,9\nC,2.1,289", 2, 1),
        ("아주 다른 줄", "모델,무게,가격\nA,1.4,219\nD,9,9\nC,2.1,289", 1, 1),
        ("줄 순서", "모델,무게,가격\nB,1.1,168\nA,1.4,219\nC,2.1,289", 1, 1),
    ])
    func 표는_줄과_열과_칸으로_센다(name: String, new: String, added: Int, removed: Int) {
        #expect(count(.table, table, new) == [added, removed], "\(name)")
        #expect(count(.table, new, table) == [removed, added], "\(name) 거꾸로")
    }

    @Test func 바뀐_칸은_옛_값과_새_값을_함께_준다() throws {
        let diff = try #require(ArtifactTableDiff(old: table, new: "모델,가격\nA,219\nB,172\nC,289"))
        #expect(diff.columns.map(\.change) == [.same, .removed, .same])
        #expect(diff.rows.map(\.change) == [.same, .same, .same, .same])
        #expect(diff.cell(diff.rows[2], diff.columns[1]) == .text("1.1"))
        #expect(diff.cell(diff.rows[2], diff.columns[2]) == .changed(old: "168", new: "172"))
    }

    @Test func 열이_아주_많은_표는_줄로_견준다() {
        let wide = Array(repeating: "가", count: 300).joined(separator: ",")
        #expect(ArtifactTableDiff(old: wide, new: wide) == nil)
        #expect(count(.table, wide + "\n1", wide + "\n2") == [1, 1])
    }

    // MARK: 코드

    @Test func 코드는_줄로_세고_줄_번호를_단다() {
        let lines = ArtifactCodeDiff.make(old: "<svg>\n<a/>\n<b/>\n</svg>", new: "<svg>\n<a/>\n<c/>\n<d/>\n</svg>\n")
        #expect(ArtifactDiffCount(changes: lines.map(\.change)) == ArtifactDiffCount(added: 2, removed: 1))
        #expect(lines.map(\.oldNumber) == [1, 2, 3, nil, nil, 4])
        #expect(lines.map(\.newNumber) == [1, 2, nil, 3, 4, 5])
    }

    @Test func 멀리_떨어진_같은_줄만_접는다() {
        let old = (1...30).map { "줄 \($0)" }
        var new = old
        new[9] = "바뀐 10"
        new[18] = "바뀐 19"
        // 앞 9줄 중 6줄, 사이 8줄 중 2줄, 뒤 11줄 중 8줄이 접힌다. 바뀐 줄은 옛것과 새것 두 줄이다.
        let lines = ArtifactCodeDiff.make(old: old.joined(separator: "\n"), new: new.joined(separator: "\n"))
        #expect(ArtifactCodeDiff.folds(lines) == [0..<6, 14..<16, 24..<32])
    }

    // MARK: 공통 부분

    /// 무작위 짧은 줄기에서 교과서의 표 계산과 길이가 같고, 두 줄기를 빠짐없이 순서대로 덮는다.
    @Test func 가장_긴_공통_부분을_찾는다() {
        var seed: UInt64 = 7
        func random(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        for _ in 0..<800 {
            let letters = 1 + random(4)
            let old = (0..<random(14)).map { _ in random(letters) }
            let new = (0..<random(14)).map { _ in random(letters) }
            var longest = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
            for i in old.indices.reversed() {
                for j in new.indices.reversed() {
                    longest[i][j] = old[i] == new[j] ? longest[i + 1][j + 1] + 1 : max(longest[i + 1][j], longest[i][j + 1])
                }
            }
            var next = (old: 0, new: 0)
            var same = 0
            for step in ArtifactSequenceDiff.steps(old, new) {
                switch step {
                case .same(let o, let n):
                    #expect(o == next.old && n == next.new && old[o] == new[n])
                    next = (o + 1, n + 1)
                    same += 1
                case .gap(let o, let n):
                    #expect(o.lowerBound == next.old && n.lowerBound == next.new && !(o.isEmpty && n.isEmpty))
                    next = (o.upperBound, n.upperBound)
                }
            }
            #expect(next == (old.count, new.count))
            #expect(same == longest[0][0], "\(old) \(new)")
        }
    }

    /// 한도(100,000자)의 글 두 판, 3,000줄이 전부 다르거나 거꾸로 놓인 경우. 다른 시험에 밀리지 않게 이 스레드의 일한 시간을 잰다.
    /// 혼자 돌면 0.6초 안이고, 전체 시험으로 코어가 다 차면 1.1초까지 는다.
    @Test(arguments: [ArtifactKind.document, .table, .web])
    func 큰_글도_이_초_안에_끝난다(kind: ArtifactKind) {
        func text(_ mark: String) -> String {
            let line = { (n: Int) in "\(mark)\(n)," + String(repeating: "가", count: 26 - String(n).count) }
            return (1...3_000).map(line).joined(separator: kind == .document ? "\n\n" : "\n")
        }
        let old = text("옛")
        #expect((85_000...100_000).contains(ArtifactLimits.count(old)))
        let shuffled = old.components(separatedBy: "\n").reversed().joined(separator: "\n")
        for new in [text("새"), shuffled] {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = ArtifactDiffPage(ArtifactDiffInput(kind: kind, old: old, new: new))
            let seconds = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
            #expect(seconds < 2)
        }
        if kind == .web { #expect(count(kind, old, text("새")) == [3_000, 3_000]) }
    }
}
