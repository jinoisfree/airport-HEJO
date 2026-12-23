import Foundation

/// 고른 칸을 부르는 이름과 글(고치기 부탁, 복사, 화면 낭독).
extension ArtifactTable {
    /// 엑셀의 열 글자: A…Z, AA…
    static func letters(_ column: Int) -> String {
        var number = column + 1
        var text = ""
        while number > 0 {
            let rest = (number - 1) % 26
            text = String(UnicodeScalar(UInt8(65 + rest))) + text
            number = (number - 1) / 26
        }
        return text
    }

    /// 직원에게 넘길 글. 칸 하나는 `A 14형 줄의 무게 칸: 1.4kg`, 여러 칸은 머리를 붙인 CSV다.
    /// 한도를 넘으면 자르지 않고 어디부터 어디까지인지만 적는다.
    func quote(_ range: ArtifactCellRange, sheet: Bool) -> String {
        if range.isSingle {
            let value = self[range.anchor]
            let name = name(of: range.anchor, sheet: sheet)
            let text = "\(name): \(value.isEmpty ? "(빈 칸)" : value)"
            return ArtifactLimits.count(text) > ArtifactLimits.quote ? "표의 \(name)" : text
        }
        let place: String
        var columns = Array(range.columns)
        var picked = Array(range.rows)
        if sheet {
            place = "\(Self.letters(range.columns.lowerBound))\(range.rows.lowerBound + 1):\(Self.letters(range.columns.upperBound))\(range.rows.upperBound + 1) 칸"
        } else {
            // 어느 줄의 무엇인지 알 수 있게 머리와 첫 열을 붙인다.
            if columns.first != 0 { columns.insert(0, at: 0) }
            if picked.first != 0 { picked.insert(0, at: 0) }
            let first = max(range.rows.lowerBound, 1), last = range.rows.upperBound
            let rows = last == 0 ? "머리 줄" : first == last ? "머리 아래 \(first)번째 줄" : "머리 아래 \(first)~\(last)번째 줄"
            let from = header(range.columns.lowerBound), to = header(range.columns.upperBound)
            place = "\(rows), " + (from == to ? "\(from) 열" : "\(from)부터 \(to)까지")
        }
        let csv = ArtifactTable(rows: picked.map { row in columns.map { self[ArtifactCell(row: row, column: $0)] } }).csv
        let text = sheet ? "\(place)\n\(csv)" : csv
        return ArtifactLimits.count(text) > ArtifactLimits.quote ? "표의 \(place)" : text
    }

    /// 화면 낭독과 고치기 부탁이 함께 쓰는 칸 이름.
    func name(of cell: ArtifactCell, sheet: Bool) -> String {
        if sheet { return "\(Self.letters(cell.column))\(cell.row + 1) 칸" }
        if cell.row == 0 { return "머리 줄의 \(cell.column + 1)번째 칸" }
        let label = Self.oneLine(self[ArtifactCell(row: cell.row, column: 0)])
        let isUnique = !label.isEmpty && rows.dropFirst().filter { $0.first.map(Self.oneLine) == label }.count == 1
        return "\(isUnique ? label : "머리 아래 \(cell.row)번째") 줄의 \(header(cell.column)) 칸"
    }

    /// 탭으로 나눈 글(엑셀에 그대로 붙는다).
    func tabbed(_ range: ArtifactCellRange) -> String {
        range.rows.map { row in
            range.columns.map { column in
                let value = self[ArtifactCell(row: row, column: column)]
                let needsQuote = value.hasPrefix("\"") || value.contains { $0 == "\t" || $0.isNewline }
                return needsQuote ? ArtifactTableSource.encode(value, quoted: true) : value
            }.joined(separator: "\t")
        }.joined(separator: "\n") + (range.rows.count > 1 ? "\n" : "")  // 엑셀처럼 끝맺어야 마지막 빈 줄이 남는다
    }

    /// 머리를 뺀 값이 모두 숫자·통화·단위 꼴인 열. 오른쪽으로 맞춘다.
    var numericColumns: [Bool] {
        (0..<columnCount).map { column in
            var found = false
            for row in rows.dropFirst() where row.indices.contains(column) {
                let value = row[column].trimmingCharacters(in: .whitespaces)
                if value.isEmpty { continue }
                guard Self.isNumeric(value) else { return false }
                found = true
            }
            return found
        }
    }

    private static let signs: Set<Character> = ["-", "+", "−", "±"]
    private static let currency: Set<Character> = ["₩", "$", "€", "£", "¥", "￦"]

    /// `1,980,000` `-50,000` `₩3,000` `1.4kg` `17시간` `219만` `12 %` `(300)`. 날짜와 시각은 아니다.
    static func isNumeric(_ value: String) -> Bool {
        var rest = Substring(value)
        if rest.hasPrefix("("), rest.hasSuffix(")") { rest = rest.dropFirst().dropLast() }
        if let first = rest.first, signs.contains(first) { rest = rest.dropFirst() }
        if let first = rest.first, currency.contains(first) { rest = rest.dropFirst().drop(while: { $0 == " " }) }
        if let first = rest.first, signs.contains(first) { rest = rest.dropFirst() }
        let digits = rest.prefix(while: { $0.isASCII && ($0.isNumber || $0 == "," || $0 == ".") })
        // `1. 서론`은 숫자가 아니다.
        guard digits.first?.isNumber == true, digits.last?.isNumber == true else { return false }
        rest = rest[digits.endIndex...]
        if rest.first == " " { rest = rest.dropFirst() }
        return rest.count <= 6 && rest.allSatisfy { $0.isLetter || "%‰°℃℉/²³".contains($0) }
    }

    /// 다른 표 프로그램에서 수식으로 실행될 칸은 앞에 `'`를 붙여 글자로 만든다. 수와 `-` 하나는 그대로 둔다.
    static func asText(_ value: String) -> String {
        guard let first = value.first, "=+-@\t\r".contains(first), value.count > 1, !isNumeric(value) else { return value }
        return "'" + value
    }

    private func header(_ column: Int) -> String {
        let text = Self.oneLine(self[ArtifactCell(row: 0, column: column)])
        return text.isEmpty ? "\(column + 1)번째" : text
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
