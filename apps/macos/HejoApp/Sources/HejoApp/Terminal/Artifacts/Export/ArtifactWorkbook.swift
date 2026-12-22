import Foundation

/// 표 하나를 Excel 파일(xlsx)로 만든다. 첫 줄은 굵게 쓰고 고정한다.
enum ArtifactWorkbook {
    /// Excel이 받는 한도. 넘으면 파일을 열지 못하므로 만들지 않는다.
    static let cellLimit = 32_767
    static let columnLimit = 16_384

    static func make(_ table: ArtifactTable) throws -> Data {
        guard table.columnCount <= columnLimit, !table.rows.contains(where: { $0.contains { $0.utf16.count > cellLimit } }) else {
            throw ArtifactExportError.tooWide
        }
        var file = Data()
        var zip = ArtifactZip { file.append($0) }
        for (name, xml) in parts { try zip.add(name, Data((head + xml).utf8)) }
        try zip.add("xl/worksheets/sheet1.xml", Data((head + sheet(table)).utf8))
        try zip.finish()
        return file
    }

    /// 계산에 써도 글자가 그대로 보이는 보통 수. 앞이 0이거나(전화번호) 끝이 0인 소수, 정밀도를 넘는 긴 수(카드 번호)는 글자로 둔다.
    static func isNumber(_ text: String) -> Bool {
        text.utf8.count <= 17 && text != "-0" && text.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]*[1-9])?/) != nil
            && text.utf8.count(where: { (48...57).contains($0) }) <= 15
    }

    static func column(_ index: Int) -> String {
        var name = "", rest = index + 1
        while rest > 0 {
            name = String(UnicodeScalar(UInt8(65 + (rest - 1) % 26))) + name
            rest = (rest - 1) / 26
        }
        return name
    }

    private static func sheet(_ table: ArtifactTable) -> String {
        let columns = (0..<table.columnCount).map(column)
        var xml = #"<worksheet xmlns="\#(main)"><sheetViews><sheetView workbookViewId="0">"#
            + #"<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews><sheetData>"#
        for (row, cells) in table.rows.enumerated() {
            xml += #"<row r="\#(row + 1)">"#
            for (index, cell) in cells.enumerated() where !cell.isEmpty {
                let place = #"<c r="\#(columns[index])\#(row + 1)" s="\#(row == 0 ? 1 : 0)""#
                // 글자는 수식이 될 수 없는 자리(inlineStr)에 넣는다.
                xml += isNumber(cell) ? "\(place)><v>\(cell)</v></c>"
                    : #"\#(place) t="inlineStr"><is><t xml:space="preserve">\#(escaped(cell))</t></is></c>"#
            }
            xml += "</row>"
        }
        return xml + "</sheetData></worksheet>"
    }

    /// XML에 넣을 수 없는 글자는 뺀다. 하나라도 있으면 Excel이 파일 전체를 열지 못한다.
    private static func escaped(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            switch scalar.value {
            case 0x26: result.append(contentsOf: "&amp;".unicodeScalars)
            case 0x3C: result.append(contentsOf: "&lt;".unicodeScalars)
            case 0x3E: result.append(contentsOf: "&gt;".unicodeScalars)
            case 0x0D: result.append("\n")
            case 0x09, 0x0A, 0x20...0xFFFD, 0x10000...: result.append(scalar)
            default: break
            }
        }
        return String(result)
    }

    private static let head = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"#
    private static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let links = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let package = "http://schemas.openxmlformats.org/package/2006"
    private static let type = "application/vnd.openxmlformats-officedocument.spreadsheetml"

    private static let parts: [(String, String)] = [
        ("[Content_Types].xml", #"""
        <Types xmlns="\#(package)/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\#
        <Default Extension="xml" ContentType="application/xml"/>\#
        <Override PartName="/xl/workbook.xml" ContentType="\#(type).sheet.main+xml"/>\#
        <Override PartName="/xl/styles.xml" ContentType="\#(type).styles+xml"/>\#
        <Override PartName="/xl/worksheets/sheet1.xml" ContentType="\#(type).worksheet+xml"/></Types>
        """#),
        ("_rels/.rels", #"""
        <Relationships xmlns="\#(package)/relationships"><Relationship Id="rId1" Type="\#(links)/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """#),
        ("xl/workbook.xml", #"""
        <workbook xmlns="\#(main)" xmlns:r="\#(links)"><sheets><sheet name="표" sheetId="1" r:id="rId1"/></sheets></workbook>
        """#),
        ("xl/_rels/workbook.xml.rels", #"""
        <Relationships xmlns="\#(package)/relationships"><Relationship Id="rId1" Type="\#(links)/worksheet" Target="worksheets/sheet1.xml"/>\#
        <Relationship Id="rId2" Type="\#(links)/styles" Target="styles.xml"/></Relationships>
        """#),
        ("xl/styles.xml", #"""
        <styleSheet xmlns="\#(main)"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts>\#
        <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>\#
        <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>\#
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>\#
        <cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>\#
        <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs></styleSheet>
        """#),
    ]
}
