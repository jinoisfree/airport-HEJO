import AppKit
import Testing
@testable import HejoApp

@Suite("아티팩트 표: CSV")
struct ArtifactTableTests {
    private func cell(_ row: Int, _ column: Int) -> ArtifactCell { ArtifactCell(row: row, column: column) }

    // MARK: 읽기

    @Test(arguments: [
        ("a,b\nc,d", [["a", "b"], ["c", "d"]]),
        ("a,b\r\nc,d\r\n", [["a", "b"], ["c", "d"]]),
        ("\"a,1\",\"그는 \"\"네\"\"라고\"\n\"첫 줄\n둘째 줄\",", [["a,1", "그는 \"네\"라고"], ["첫 줄\n둘째 줄", ""]]),
        (",,\n", [["", "", ""]]),
        ("a\n\nb", [["a"], [""], ["b"]]),
        ("이름,무게\nA\nB,1,남음\n", [["이름", "무게"], ["A"], ["B", "1", "남음"]]),
        ("\u{FEFF}이름,무게", [["이름", "무게"]]),
        ("5\" 화면,b", [["5\" 화면", "b"]]),
        ("", []),
        ("\"\"", [[""]]),
    ] as [(String, [[String]])])
    func 원문을_읽는다(csv: String, rows: [[String]]) {
        #expect(ArtifactTable(csv: csv).rows == rows)
    }

    @Test func 닫히지_않은_따옴표도_나머지_줄을_삼키지_않는다() {
        #expect(ArtifactTable(csv: "이름,메모\nA,\"안 닫힘\nB,2").rows == [["이름", "메모"], ["A", "\"안 닫힘"], ["B", "2"]])
    }

    @Test func 필요한_칸만_감싸서_쓴다() {
        let table = ArtifactTable(rows: [["가 나", "a,b"], ["\"인용\"", "두\n줄"], ["", "끝"]])
        #expect(table.csv == "가 나,\"a,b\"\n\"\"\"인용\"\"\",\"두\n줄\"\n,끝")
    }

    @Test(arguments: [[["a"], [""]], [[""]], [["", ""]], [["a\r\nb", "\r"], ["c"]], [["a"], [""], ["b", "\"", ","]]])
    func 쓰고_다시_읽으면_같다(rows: [[String]]) {
        #expect(ArtifactTable(csv: ArtifactTable(rows: rows).csv).rows == rows)
    }

    // MARK: 원문 지키기

    @Test func 고친_칸_말고는_한_글자도_바뀌지_않는다() {
        let source = ArtifactTableSource("\u{FEFF}\"이름\",무게 \r\nA,\"1.4kg\"\nB,\"x\"\"y\"\r\n")
        #expect(source.setting([cell(1, 0): "C"]).utf8.elementsEqual("\u{FEFF}\"이름\",무게 \r\nC,\"1.4kg\"\nB,\"x\"\"y\"\r\n".utf8))
        // 감싸여 있던 칸은 감싼 채, 아니던 칸은 필요할 때만 감싼다.
        #expect(source.setting([cell(1, 1): "2kg", cell(2, 0): "B,2"]).utf8
            .elementsEqual("\u{FEFF}\"이름\",무게 \r\nA,\"2kg\"\n\"B,2\",\"x\"\"y\"\r\n".utf8))
        #expect(source.setting([cell(2, 1): "x\"y"]).utf8.elementsEqual(source.text.utf8))
    }

    @Test func 짧은_줄의_없는_칸은_채울_때만_만든다() {
        let source = ArtifactTableSource("a,b,c\nx\n")
        #expect(source.setting([cell(1, 2): "z"]) == "a,b,c\nx,,z\n")
        #expect(source.setting([cell(1, 2): ""]) == "a,b,c\nx\n")
        #expect(ArtifactTableSource("a,").setting([cell(0, 1): "b", cell(0, 2): "c"]) == "a,b,c")
    }

    @Test func 표_밖을_채우면_줄이_늘고_줄바꿈_종류를_따른다() {
        #expect(ArtifactTableSource("a,b\r\n1,2\r\n").setting([cell(2, 1): "4"]) == "a,b\r\n1,2\r\n,4\r\n")
        #expect(ArtifactTableSource("a,b\n1,2").setting([cell(2, 0): "3"]) == "a,b\n1,2\n3,")
        #expect(ArtifactTableSource("").setting([cell(0, 0): "처음"]) == "처음")
    }

    @Test func 비운_한_칸짜리_줄은_사라지지_않는다() {
        let text = ArtifactTableSource("a\nb").setting([cell(1, 0): ""])
        #expect(ArtifactTable(csv: text).rows == [["a"], [""]])
    }

    @Test func 닫히지_않은_칸_뒤를_고쳐도_칸이_합쳐지지_않는다() {
        let source = ArtifactTableSource("a,\"열림\n1,2")
        #expect(source.setting([cell(1, 0): "3"]) == "a,\"열림\n3,2")
        #expect(ArtifactTable(csv: source.setting([cell(1, 0): "3,4"])).rows == [["a", "\"열림"], ["3,4", "2"]])
    }

    @Test func 줄을_넣고_지운다() {
        let source = ArtifactTableSource("a,b\r\n\"1\",2\r\n3,4")
        #expect(source.insertingRow(at: 1) == "a,b\r\n,\r\n\"1\",2\r\n3,4")
        #expect(source.insertingRow(at: 3) == "a,b\r\n\"1\",2\r\n3,4\r\n,")
        #expect(source.deletingRows(1...1) == "a,b\r\n3,4")
        #expect(source.deletingRows(2...2) == "a,b\r\n\"1\",2")
        #expect(source.deletingRows(0...2) == source.text)
        #expect(ArtifactTableSource("a\nb\n").deletingRows(1...1) == "a\n")
    }

    @Test func 열을_넣고_지운다() {
        let source = ArtifactTableSource("a,\"b\",c\n1,2,3\n짧음\n")
        #expect(source.insertingColumn(at: 1) == "a,,\"b\",c\n1,,2,3\n짧음\n")
        #expect(source.insertingColumn(at: 3) == "a,\"b\",c,\n1,2,3,\n짧음\n")
        #expect(source.deletingColumns(1...1) == "a,c\n1,3\n짧음\n")
        #expect(source.deletingColumns(1...2) == "a\n1\n짧음\n")
        #expect(ArtifactTable(csv: source.deletingColumns(0...0)).rows == [["b", "c"], ["2", "3"], [""]])
        #expect(source.deletingColumns(0...2) == source.text)
    }

    // MARK: 붙여 넣는 글

    @Test func 탭으로_나눈_글을_읽는다() {
        let rows = { ArtifactTableSource($0, separator: "\t").values }
        #expect(rows("1\t2,000\r\n\"두\n줄\"\t4\r\n") == [["1", "2,000"], ["두\n줄", "4"]])
        // 글에 원래 있던 따옴표는 벗기지 않는다.
        #expect(rows("\"안녕\" 하고\t\"끝\"") == [["\"안녕\" 하고", "\"끝\""]])
    }

    @Test func 복사한_글은_다시_붙여도_같다() {
        let table = ArtifactTable(rows: [["가", "두\n줄"], ["\"인용\"", "탭\t안"]])
        let text = table.tabbed(ArtifactCellRange(cell(0, 0), cell(1, 1)))
        #expect(text.hasPrefix("가\t\"두\n줄\"\n"))
        #expect(ArtifactTableSource(text, separator: "\t").values == table.rows)
        // 끝이 빈 한 열도 줄 수가 남는다.
        let column = ArtifactTable(rows: [["가"], ["나"], [""]])
        #expect(ArtifactTableSource(column.tabbed(ArtifactCellRange(cell(0, 0), cell(2, 0))), separator: "\t").values == column.rows)
    }

    @Test func 수식이_될_칸만_글자로_만든다() {
        for value in ["=1+1", "+82-10-0000-0000", "@이름", "-cmd|'/c'!A1", "=HYPERLINK(\"http://127.0.0.1\")"] {
            #expect(ArtifactTable.asText(value) == "'" + value)
        }
        for value in ["-50,000", "+3%", "-", "", "서울", "₩-3,000", "2026-12-22"] { #expect(ArtifactTable.asText(value) == value) }
    }

    // MARK: 숫자 열과 부탁하는 글

    @Test(arguments: ["1,980,000", "-50,000", "₩3,000", "1.4kg", "17시간", "219만", "12 %", "0", "(300)", "$-3.5", "5m²"])
    func 숫자_꼴이다(value: String) { #expect(ArtifactTable.isNumeric(value)) }

    @Test(arguments: ["2026-12-22", "18:30", "A 14형", "3박 4일", "1. 서론", "없음", "-", "3 는 아주 긴 설명입니다"])
    func 숫자_꼴이_아니다(value: String) { #expect(!ArtifactTable.isNumeric(value)) }

    private let laptops = ArtifactTable(csv: "모델,무게,가격,메모\nA 14형,1.4kg,219만,\nB 13형,1.1kg,,가벼움\n")

    @Test func 머리를_뺀_값이_모두_숫자인_열만_오른쪽이다() {
        #expect(laptops.numericColumns == [false, true, true, false])
        #expect(ArtifactTable(csv: "a,b\n,\n").numericColumns == [false, false])
    }

    @Test func 고른_칸을_알아볼_수_있는_글로_넘긴다() {
        #expect(laptops.quote(ArtifactCellRange(cell(1, 1)), sheet: false) == "A 14형 줄의 무게 칸: 1.4kg")
        #expect(laptops.quote(ArtifactCellRange(cell(2, 2)), sheet: false) == "B 13형 줄의 가격 칸: (빈 칸)")
        #expect(laptops.quote(ArtifactCellRange(cell(0, 1)), sheet: false) == "머리 줄의 2번째 칸: 무게")
        // 여러 칸은 머리와 첫 열을 함께 넘긴다.
        #expect(laptops.quote(ArtifactCellRange(cell(2, 2), cell(1, 1)), sheet: false) == "모델,무게,가격\nA 14형,1.4kg,219만\nB 13형,1.1kg,")
        #expect(laptops.quote(ArtifactCellRange(cell(1, 1)), sheet: true) == "B2 칸: 1.4kg")
        #expect(laptops.quote(ArtifactCellRange(cell(0, 1), cell(1, 2)), sheet: true) == "B1:C2 칸\n무게,가격\n1.4kg,219만")
        // 첫 열의 이름이 겹치면 줄 번호로 부른다.
        let twins = ArtifactTable(csv: "이름,값\nA,1\nA,2\n")
        #expect(twins.quote(ArtifactCellRange(cell(2, 1)), sheet: false) == "머리 아래 2번째 줄의 값 칸: 2")
    }

    @Test func 한도를_넘는_글은_자르지_않고_자리를_적는다() {
        let table = ArtifactTable(rows: [["이름", "값"]] + (1...900).map { ["항목 \($0)", "값 \($0)"] })
        #expect(table.quote(ArtifactCellRange(cell(1, 0), cell(900, 1)), sheet: false) == "표의 머리 아래 1~900번째 줄, 이름부터 값까지")
    }

    @Test func 엑셀의_열_글자() {
        #expect([0, 25, 26, 51, 52, 701, 702].map(ArtifactTable.letters) == ["A", "Z", "AA", "AZ", "BA", "ZZ", "AAA"])
    }
}

@Suite("아티팩트 표: 자리 계산")
@MainActor
struct ArtifactGridLayoutTests {
    private let style = ArtifactGridStyle(sheet: false, zoom: 100)

    @Test func 줄은_폭을_넘지_않고_글자를_잃지_않는다() {
        let ruler = ArtifactTextRuler(.systemFont(ofSize: 14))
        let text = "띄어쓰기가 있는 글과 띄어쓰기가없는아주아주아주아주긴글\n둘째 문단"
        let lines = ruler.lines(text, width: 90)
        #expect(lines.joined() == text.replacingOccurrences(of: "\n", with: ""))
        #expect(lines.last == "둘째 문단")
        for line in lines { #expect(NSAttributedString(string: line.trimmingCharacters(in: .whitespaces), attributes: [.font: ruler.font]).size().width <= 91) }
    }

    @Test func 종이는_가운데에_있고_열이_많으면_넓어진다() {
        let small = ArtifactGridMeasure(ArtifactTable(csv: "a,b\n1,2"), style: style).layout(width: 1000)
        #expect(small.paper == CGRect(x: 140, y: 24, width: 720, height: small.paper.height))
        let wide = ArtifactGridMeasure(ArtifactTable(rows: [(0..<30).map { "열 이름 \($0)" }]), style: style).layout(width: 1000)
        #expect(wide.paper.minX == 24)
        #expect(wide.size.width > 1000)
    }

    @Test func 자리에서_칸을_찾는다() {
        let grid = ArtifactGridMeasure(ArtifactTable(csv: "a,b\n1,2\n3,4"), style: style).layout(width: 800)
        for row in 0..<3 {
            for column in 0..<2 {
                let cell = ArtifactCell(row: row, column: column), box = grid.rect(cell)
                #expect(grid.cell(at: CGPoint(x: box.midX, y: box.midY)) == cell)
            }
        }
        #expect(grid.cell(at: CGPoint(x: grid.origin.x - 5, y: grid.origin.y + 5)) == nil)
        #expect(grid.nearest(CGPoint(x: 10_000, y: 10_000)) == ArtifactCell(row: 2, column: 1))
    }

    @Test func 확대하면_종이와_글자가_함께_커진다() {
        let table = ArtifactTable(csv: "a,b\n1,2")
        let grid = ArtifactGridMeasure(table, style: ArtifactGridStyle(sheet: false, zoom: 150)).layout(width: 1000)
        #expect(grid.paper.width == 1080)
        #expect(ArtifactGridStyle(sheet: false, zoom: 150).fontSize == 21)
    }
}
