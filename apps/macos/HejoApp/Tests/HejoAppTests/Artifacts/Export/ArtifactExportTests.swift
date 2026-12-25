import AppKit
import HejoCore
import PDFKit
import SwiftUI
import Testing
@testable import HejoApp

/// 만든 파일은 앱의 코드가 아니라 시스템의 `unzip`·Python·PDFKit으로 다시 읽는다.
@Suite("아티팩트 내보내기")
@MainActor
struct ArtifactExportTests {
    // MARK: 차림표

    @Test func 차림표는_종류별_순서와_문구를_따른다() {
        func titles(_ kind: ArtifactKind, _ file: String? = nil) -> [String] {
            ArtifactExporter.options(for: ArtifactFixtureModel.artifact("a", "제목", kind, file: file.map { ArtifactFile(name: $0, mime: "", size: 1) })).map(\.title)
        }
        #expect(titles(.document) == ["내용 복사", "PDF로 저장", "Word로 저장", "마크다운으로 저장", "인쇄"])
        #expect(titles(.table) == ["표 복사", "Excel로 저장", "CSV로 저장", "PDF로 저장", "인쇄"])
        #expect(titles(.web) == ["그림으로 저장", "웹페이지 파일로 저장", "인쇄"])
        #expect(titles(.image) == ["그림 복사", "PNG로 저장", "SVG로 저장", "인쇄"])
        for name in ["a.pdf", "a.png", "a.JPG", "a.jpeg"] { #expect(titles(.file, name) == ["원본 저장", "다른 앱으로 열기", "인쇄"]) }
        for name in ["a.xlsx", "a.docx", "a.csv", "a.txt", "a.md"] { #expect(titles(.file, name) == ["원본 저장", "다른 앱으로 열기"]) }
        #expect(titles(.unknown).isEmpty)
    }

    @Test func 차림표에서_고르면_결과와_실패를_알린다() async throws {
        let box = try Box()
        let artifact = ArtifactFixtureModel.artifact("a", "일정표", .document)
        let model = ArtifactFixtureModel.viewing(artifact, content: "# 일정")
        let menu = ArtifactExportMenu(artifact: artifact, model: model, exporter: box.exporter)
        await menu.run(.markdown)
        #expect(model.notice?.text == "다운로드 폴더에 저장했어요")
        #expect(try box.files() == ["일정표.md"])
        model.contents = [:]
        await menu.run(.markdown)
        #expect(model.notice?.text == "내용을 읽지 못해 내보내지 못했어요.")
        #expect(try box.files() == ["일정표.md"])
    }

    @available(macOS 14.4, *)
    @Test func 진짜_메뉴의_항목을_누르면_저장된다() async throws {
        // 앱 객체가 없으면 메뉴 동작이 전달되지 않는다.
        _ = NSApplication.shared
        let box = try Box()
        let artifact = ArtifactFixtureModel.artifact("a", "비교", .table, version: 2)
        let model = ArtifactFixtureModel.viewing(artifact, content: "가,나")
        // 1판은 문서였다. 보고 있는 판의 종류를 따른다.
        model.contents[1] = ArtifactContent(artifactID: "a", version: 1, kind: .document, content: "# 가", createdAt: "")
        func menu(_ version: Int?) -> NSMenu {
            let menu = NSHostingMenu(rootView: ArtifactExportMenu(artifact: artifact, version: version, model: model, exporter: box.exporter))
            menu.update()
            return menu
        }
        let latest = menu(nil)
        #expect(latest.items.map { $0.isSeparatorItem ? "-" : $0.title } == ["표 복사", "Excel로 저장", "CSV로 저장", "PDF로 저장", "-", "인쇄"])
        latest.performActionForItem(at: 2)
        for _ in 0..<200 where model.notice == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.notice?.text == "다운로드 폴더에 저장했어요")
        #expect(try box.files() == ["비교.csv"])

        model.shownVersion = model.contents[1]
        #expect(menu(1).items.map(\.title).contains("마크다운으로 저장"))
    }

    // MARK: 파일 이름

    @Test(arguments: [
        ("일정: 3/4 계획", "일정- 3-4 계획"),
        ("../../.숨김", "-..-.숨김"),
        ("..숨김", "숨김"),
        (". .", "결과물"),
        ("줄\n바꿈\u{0}끝", "줄 바꿈 끝"),
        ("보고서.md", "보고서"),
        ("보고서\u{202E}dm.exe", "보고서dm.exe"),
        ("", "결과물"),
    ])
    func 파일_이름에서_위험한_글자를_뺀다(title: String, expected: String) {
        #expect(ArtifactExporter.fileName(title, ext: "md") == expected)
    }

    @Test func 긴_제목도_저장되고_같은_이름은_번호가_붙는다() async throws {
        let box = try Box()
        let long = String(repeating: "가", count: 120)
        let first = try await box.run(.markdown, .document, "하나", title: long)
        #expect(first.message == "다운로드 폴더에 저장했어요")
        for text in ["둘", "셋"] { _ = try await box.run(.markdown, .document, text, title: long) }
        let base = String(repeating: "가", count: 66)
        #expect(try Set(box.files()) == ["\(base).md", "\(base) 2.md", "\(base) 3.md"])
        #expect(try String(contentsOf: #require(first.url), encoding: .utf8) == "하나")
        #expect(try String(contentsOf: box.folder.appendingPathComponent("\(base) 3.md"), encoding: .utf8) == "셋")
    }

    /// 끊어진 링크는 '파일 없음'으로 보인다. 확인한 뒤 만들면 링크를 따라가 다른 곳에 쓰게 된다.
    @Test func 없는_것처럼_보이는_이름도_덮어쓰지_않는다() async throws {
        let box = try Box()
        let outside = box.root.appendingPathComponent("밖.md")
        try FileManager.default.createSymbolicLink(at: box.folder.appendingPathComponent("제목.md"), withDestinationURL: outside)
        let result = try await box.run(.markdown, .document, "글")
        #expect(result.url?.lastPathComponent == "제목 2.md")
        #expect(!FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func 실패하면_파일을_남기지_않는다() async throws {
        let box = try Box()
        await #expect(throws: CancellationError.self) {
            _ = try await box.exporter.run(.original, artifact: box.artifact(.file, file: "a.pdf"), content: box.content(.file, "", file: "a.pdf")) { throw CancellationError() }
        }
        await #expect(throws: ArtifactExportError.badImage) { _ = try await box.run(.png, .image, "그림이 아님") }
        await #expect(throws: ArtifactExportError.webImage) { _ = try await box.run(.webImage, .web, "<p>가</p>") }
        await #expect(throws: ArtifactExportError.tooWide) { _ = try await box.run(.excel, .table, "이름\n" + String(repeating: "가", count: 32_768)) }
        await #expect(throws: ArtifactExportError.unsupported) { _ = try await box.run(.excel, .document, "글") }
        #expect(try box.files().isEmpty)

        var exporter = box.exporter
        exporter.folder = box.root.appendingPathComponent("없는 폴더")
        await #expect(throws: ArtifactExportError.noFolder) {
            _ = try await exporter.run(.markdown, artifact: box.artifact(.document), content: box.content(.document, "글")) { Data() }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: box.folder.path)
        await #expect(throws: ArtifactExportError.save) { _ = try await box.run(.markdown, .document, "글") }
    }

    // MARK: 복사와 원본

    @Test func 복사한다() async throws {
        let box = try Box()
        #expect(try await box.run(.copyText, .document, "# 제목\n글") == ArtifactExportResult(message: "복사했어요"))
        #expect(box.pasteboard.string(forType: .string) == "# 제목\n글")
        _ = try await box.run(.copyTable, .table, "모델,가격\nA,219만")
        #expect(box.pasteboard.string(forType: .string) == "모델\t가격\nA\t219만")
        _ = try await box.run(.copyImage, .image, Self.svg)
        let data = try #require(box.pasteboard.data(forType: .png))
        #expect(NSBitmapImageRep(data: data)?.pixelsWide == 600)
        #expect(try box.files().isEmpty)
    }

    @Test func 원본_꼴로_저장한다() async throws {
        let box = try Box()
        func bytes(_ option: ArtifactExportOption, _ kind: ArtifactKind, _ text: String) async throws -> (String, Data) {
            let url = try #require(try await box.run(option, kind, text).url)
            return (url.pathExtension, try Data(contentsOf: url))
        }
        let mark = Data([0xEF, 0xBB, 0xBF])
        #expect(try await bytes(.markdown, .document, "# 가") == ("md", Data("# 가".utf8)))
        #expect(try await bytes(.csv, .table, "가,나\n1,2") == ("csv", mark + Data("가,나\n1,2".utf8)))
        // 수식으로 시작하는 칸만 글자로 바뀐다.
        #expect(try await bytes(.csv, .table, "가,\"나\"\n=1+1,-5") == ("csv", mark + Data("가,\"나\"\n'=1+1,-5".utf8)))
        #expect(try await bytes(.svg, .image, Self.svg) == ("svg", Data(Self.svg.utf8)))
    }

    @Test func 저장한_웹페이지에는_바깥을_막는_규칙이_맨_앞에_있다() async throws {
        let box = try Box()
        for (page, type) in [("<!DOCTYPE html>\n<html><head><script>1</script></head></html>", "<!DOCTYPE html>"), ("<p>가</p>", "<!doctype html>")] {
            let url = try #require(try await box.run(.html, .web, page).url)
            let saved = try String(contentsOf: url, encoding: .utf8)
            #expect(saved.hasPrefix(type + "<meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; "))
            #expect(saved.contains("connect-src 'none'") && !saved.contains("sandbox"))
            #expect(saved.hasSuffix(page.replacingOccurrences(of: "<!DOCTYPE html>", with: "")))
        }
    }

    @Test func 숨은_위험과_잘린_것을_알린다() async throws {
        let box = try Box()
        #expect(try await box.run(.csv, .table, "=1+1").message.contains("글자로 넣었어요"))
        #expect(try await box.run(.html, .web, "<script>1</script>").message.contains("인터넷에 연결될 수 있어요"))
        #expect(try await box.run(.html, .web, "<img src=x/onerror=\"1\">").message.contains("인터넷에 연결될 수 있어요"))
        #expect(try await !box.run(.html, .web, "<p>가</p>").message.contains("인터넷"))
        #expect(try await box.run(.csv, .table, "가,-5").message == "다운로드 폴더에 저장했어요")
        #expect(try await box.run(.svg, .image, "<svg><script>1</script></svg>").message.contains("코드가 있어"))
        #expect(try await box.run(.svg, .image, Self.svg).message == "다운로드 폴더에 저장했어요")
        _ = try await box.run(.copyTable, .table, "=1+1,-5")
        #expect(box.pasteboard.string(forType: .string) == "'=1+1\t-5")
        var exporter = box.exporter
        exporter.webSnapshot = { _ in NSImage(size: NSSize(width: 10, height: ArtifactWebSnapshot.maxHeight), flipped: false) { _ in true } }
        let cut = try await exporter.run(.webImage, artifact: box.artifact(.web), content: box.content(.web, "<p>가</p>")) { Data() }
        #expect(cut.message.contains("앞부분만"))
    }

    @Test func 링크는_주소를_함께_적는다() {
        let text = ArtifactRichText.make("[예약](https://example.com/a) 하고 https://example.com/b 보기")
        #expect(ArtifactExporter.withAddresses(text).string.contains("예약 (https://example.com/a) 하고 https://example.com/b 보기"))
    }

    @Test func 파일은_원본을_저장하고_저장한_뒤에_연다() async throws {
        let box = try Box()
        let data = Data([0x25, 0x50, 0, 0xFF])
        var opened: [Data?] = []
        var exporter = box.exporter
        exporter.openFile = { opened.append(try? Data(contentsOf: $0)); return opened.count == 1 }
        let artifact = box.artifact(.file, file: "guide.pdf"), content = box.content(.file, "", file: "guide.pdf")
        let saved = try await exporter.run(.original, artifact: artifact, content: content) { data }
        let url = try #require(saved.url)
        #expect(url.lastPathComponent == "제목.pdf")
        #expect(try Data(contentsOf: url) == data)
        #expect(opened.isEmpty)
        #expect(try await exporter.run(.openElsewhere, artifact: artifact, content: content) { data }.message == "다른 앱으로 열었어요")
        #expect(opened == [data])
        let failed = try await exporter.run(.openElsewhere, artifact: artifact, content: content) { data }
        #expect(failed.message == "다운로드 폴더에 저장했지만 열 수 있는 앱을 찾지 못했어요" && failed.url != nil)
    }

    // MARK: Excel과 Word

    @Test func 엑셀을_다시_읽으면_내용이_같고_수식은_글자다() async throws {
        let box = try Box()
        let table = ArtifactTable(rows: [
            ["이름", "값", "<태그> & \"따옴표\""],
            ["=1+1", "+82", "-1+2"],
            ["@SUM(A1)", "010", "1.50"],
            ["219", "-3.5", "1234567890123456"],
            ["앞\u{1}뒤", "줄\n둘", " 빈칸 "],
            ["", "0", "1e5"],
        ])
        let url = box.root.appendingPathComponent("표.xlsx")
        try ArtifactWorkbook.make(table).write(to: url)
        let entries = try Self.unzip(url)
        #expect(Set(entries.keys) == ["[Content_Types].xml", "_rels/.rels", "xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/styles.xml", "xl/worksheets/sheet1.xml"])
        for data in entries.values { _ = try XMLDocument(data: data) }

        let sheet = try XMLDocument(data: #require(entries["xl/worksheets/sheet1.xml"]))
        var texts: [String: String] = [:], numbers: [String: String] = [:]
        for case let cell as XMLElement in try sheet.nodes(forXPath: "//*[local-name()='c']") {
            let place = try #require(cell.attribute(forName: "r")?.stringValue)
            if cell.attribute(forName: "t")?.stringValue == "inlineStr" { texts[place] = cell.stringValue } else { numbers[place] = cell.stringValue }
        }
        #expect(texts == [
            "A1": "이름", "B1": "값", "C1": "<태그> & \"따옴표\"", "A2": "=1+1", "B2": "+82", "C2": "-1+2", "A3": "@SUM(A1)", "B3": "010", "C3": "1.50",
            "C4": "1234567890123456", "A5": "앞뒤", "B5": "줄\n둘", "C5": " 빈칸 ", "C6": "1e5",
        ])
        #expect(numbers == ["A4": "219", "B4": "-3.5", "B6": "0"])
        #expect(try sheet.nodes(forXPath: "//*[local-name()='f']").isEmpty)
        #expect(try sheet.nodes(forXPath: "//*[local-name()='pane'][@state='frozen']").count == 1)
        var wide = Array(repeating: "", count: 703)
        for column in [0, 25, 26, 701, 702] { wide[column] = "값" }
        let wideURL = box.root.appendingPathComponent("열.xlsx")
        try ArtifactWorkbook.make(ArtifactTable(rows: [wide])).write(to: wideURL)
        let wideEntries = try Self.unzip(wideURL)
        let wideSheet = try XMLDocument(data: #require(wideEntries["xl/worksheets/sheet1.xml"]))
        let addresses = try wideSheet.nodes(forXPath: "//*[local-name()='c']/@r").compactMap(\.stringValue)
        #expect(addresses == ["A1", "Z1", "AA1", "ZZ1", "AAA1"])

        let saved = try await box.run(.excel, .table, "모델,가격\nA,219")
        #expect(saved.url?.lastPathComponent == "제목.xlsx")
        #expect(try Self.unzip(#require(saved.url)).count == 6)
    }

    @Test func 워드를_다시_읽으면_내용이_같다() async throws {
        let box = try Box()
        let url = try #require(try await box.run(.word, .document, "제주 일정 & <준비>").url)
        #expect(url.pathExtension == "docx")
        #expect(try Self.wordText(url).contains("제주 일정 & <준비>"))

        // 표의 한 줄은 한 문단에 탭으로 남는다.
        let grid = box.root.appendingPathComponent("표.docx")
        try ArtifactExporter.word(Self.grid(rows: 2, cell: { "r\($0)c\($1)" })).write(to: grid)
        #expect(try Self.wordText(grid) == "머리글\nr0c0\tr0c1\nr1c0\tr1c1\n끝글")
    }

    // MARK: PDF와 인쇄

    @Test func 문서_PDF는_A4로_나뉘고_글자를_고를_수_있다() async throws {
        let box = try Box()
        let lines = (1...200).map { "\($0)번째줄" }
        let url = try #require(try await box.run(.pdf, .document, lines.joined(separator: "\n\n")).url)
        let pdf = try #require(PDFDocument(url: url))
        #expect(pdf.pageCount > 2)
        #expect(pdf.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 595, height: 842))
        let found = Self.words(pdf).filter { $0.hasSuffix("번째줄") }
        #expect(found == lines)
        // 글자는 여백 안에 있다.
        let page = try #require(pdf.page(at: 0))
        let bounds = try #require(page.selection(for: CGRect(x: 0, y: 0, width: 595, height: 842))?.bounds(for: page))
        #expect(bounds.minX >= 47 && bounds.maxX <= 548 && bounds.maxY <= 800)
    }

    /// 쪽마다 칸을 따로 두는 방식은 여기서 글을 잃는다.
    @Test func 한_쪽보다_긴_표_칸도_글이_빠지지_않는다() throws {
        let long = (1...400).map { "말\($0)끝" }.joined(separator: " ")
        let text = Self.grid(rows: 60) { $0 == 1 && $1 == 0 ? long : "r\($0)c\($1)" }
        let pdf = try #require(PDFDocument(data: ArtifactPages.document(text, title: "표")))
        let words = Self.words(pdf)
        #expect(words.filter { $0.hasPrefix("말") }.count == 400)
        #expect(Set((0..<60).map { "r\($0)c1" } + ["말400끝", "머리글", "끝글"]).subtracting(words) == [])
        #expect(words.filter { $0 == "r59c1" }.count == 1)
    }

    @Test func 쪽은_줄과_작은_상자를_가르지_않는다() {
        let rect = { (y: CGFloat, height: CGFloat) in CGRect(x: 0, y: y, width: 10, height: height) }
        #expect(ArtifactPages.pageTops([rect(0, 40), rect(40, 40), rect(80, 40)], total: 120, height: 100) == [0, 80])
        #expect(ArtifactPages.pageTops([rect(70, 20), rect(90, 20)], total: 110, height: 100) == [0, 90])
        // 옆 칸과 줄이 엇갈려 틈이 없으면 쪽 끝에서 자르고 멈추지 않는다.
        #expect(ArtifactPages.pageTops([rect(0, 250)], total: 250, height: 100) == [0, 100, 200])
        #expect(ArtifactPages.pageTops([], total: 0, height: 100) == [0])
    }

    @Test func 표_PDF는_넓으면_눕고_머리가_쪽마다_나온다() async throws {
        let box = try Box()
        let narrow = "이름,값\n" + (1...120).map { "행\($0)끝,\($0)" }.joined(separator: "\n")
        let url = try #require(try await box.run(.pdf, .table, narrow).url)
        let tall = try #require(PDFDocument(url: url))
        #expect(tall.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 595, height: 842))
        #expect(tall.pageCount > 1)
        let words = Self.words(tall)
        #expect(words.filter { $0.hasPrefix("행") } == (1...120).map { "행\($0)끝" })
        #expect(words.filter { $0 == "이름" }.count == tall.pageCount)

        let heads = (1...14).map { "열제목\($0)번" }
        let wide = try #require(PDFDocument(data: ArtifactPages.table(ArtifactTable(rows: [heads, heads.map { _ in "값" }]), title: "표")))
        #expect(wide.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 842, height: 595))
        let joined = Self.words(wide).joined()
        #expect(joined.filter { $0 == "값" }.count == 14)

        let cell = (1...900).map { "말\($0)끝" }.joined(separator: " ")
        let deep = try #require(PDFDocument(data: ArtifactPages.table(ArtifactTable(rows: [["머리", "글"], [cell, "옆"], ["마지막", ""]]), title: "표")))
        #expect(Self.words(deep).filter { $0.hasPrefix("말") }.count == 900)
        #expect(Self.words(deep).contains("마지막"))
        #expect(ArtifactPages.fit([50, 300, 400], to: 450) == [50, 200, 200])
    }

    @Test func 빈_것도_한_쪽이_나온다() throws {
        #expect(try PDFDocument(data: ArtifactPages.document(NSAttributedString(), title: ""))?.pageCount == 1)
        #expect(try PDFDocument(data: ArtifactPages.table(ArtifactTable(rows: []), title: ""))?.pageCount == 1)
    }

    @Test func 인쇄는_종류마다_쪽을_만들어_창을_연다() async throws {
        let box = try Box()
        var printed: [(PDFDocument, String)] = []
        var exporter = box.exporter
        exporter.printPages = { printed.append(($0, $1)); return true }
        // 폭 100, 높이 400인 그림은 A4 폭에 맞추면 499 x 1996이라 쪽 높이 746으로 세 쪽이다.
        exporter.webSnapshot = { _ in NSImage(data: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="100" height="400"><rect width="100" height="400" fill="red"/></svg>"#.utf8)) }
        let pdf = try ArtifactPages.document(NSAttributedString(string: "원본글"), title: "")
        for (kind, text) in [(ArtifactKind.document, "문서글"), (.table, "표글,값"), (.image, Self.svg), (.web, "<p>가</p>"), (.file, "")] {
            let file = kind == .file ? "a.pdf" : nil
            let result = try await exporter.run(.print, artifact: box.artifact(kind, file: file), content: box.content(kind, text, file: file)) { pdf }
            #expect(result == ArtifactExportResult(message: "인쇄 창을 열었어요"))
        }
        #expect(printed.map(\.0.pageCount) == [1, 1, 1, 3, 1])
        #expect(printed.allSatisfy { $0.1 == "제목" })
        #expect(printed[0].0.string?.contains("문서글") == true && printed[1].0.string?.contains("표글") == true && printed[4].0.string?.contains("원본글") == true)
        #expect(try box.files().isEmpty)
        await #expect(throws: ArtifactExportError.print) {
            _ = try await exporter.run(.print, artifact: box.artifact(.file, file: "a.pdf"), content: box.content(.file, "", file: "a.pdf")) { Data("깨짐".utf8) }
        }
    }

    // MARK: 그림

    @Test func 그림은_두_배_크기_PNG가_되고_아주_크면_줄인다() async throws {
        let box = try Box()
        let url = try #require(try await box.run(.png, .image, Self.svg).url)
        let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
        #expect(bitmap.pixelsWide == 600 && bitmap.pixelsHigh == 400)
        let color = try #require(bitmap.colorAt(x: 300, y: 200)?.usingColorSpace(.sRGB))
        #expect(color.redComponent > 0.9 && color.blueComponent < 0.1)

        let huge = try #require(NSImage(data: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="100000" height="50000"><rect width="9" height="9"/></svg>"#.utf8)))
        let small = try #require(NSBitmapImageRep(data: ArtifactPages.png(huge, scale: 2)))
        #expect(small.pixelsWide * small.pixelsHigh <= 40_000_000 && small.pixelsWide > 8_000)
        #expect(abs(Double(small.pixelsWide) / Double(small.pixelsHigh) - 2) < 0.01)
    }

    @Test func 웹페이지_그림은_찍힌_화소를_그대로_둔다() async throws {
        let box = try Box()
        var exporter = box.exporter
        exporter.webSnapshot = { _ in
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 4,
                                          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let image = NSImage(size: NSSize(width: 100, height: 200))
            image.addRepresentation(bitmap)
            return image
        }
        let result = try await exporter.run(.webImage, artifact: box.artifact(.web), content: box.content(.web, "<p>가</p>")) { Data() }
        let url = try #require(result.url)
        let saved = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
        #expect(url.lastPathComponent == "제목.png")
        #expect(saved.pixelsWide == 300 && saved.pixelsHigh == 600)
    }

    // MARK: 압축

    @Test func 압축은_원본들을_담고_못_읽은_수를_알린다() async throws {
        let box = try Box()
        let model = ArtifactFixtureModel()
        let kinds: [(ArtifactKind, String)] = [(.document, "# 가"), (.document, "# 나"), (.table, "가,나"), (.web, "<meta charset=utf-8>"), (.image, Self.svg)]
        for (index, item) in kinds.enumerated() { model.contents[index + 1] = box.content(item.0, item.1) }
        let binary = Data((0..<70_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        model.files[6] = (ArtifactFile(name: "guide.pdf", mime: "application/pdf", size: binary.count), binary)
        func item(_ version: Int, _ title: String, _ kind: ArtifactKind) -> Artifact {
            ArtifactFixtureModel.artifact("art_\(version)", title, kind, version: version)
        }
        let good = [item(1, "Plan", .document), item(2, "plan", .document), item(3, "비교 표", .table), item(4, "흐름", .web), item(5, "배치/도", .image), item(6, "안내", .file)]

        let full = try await box.exporter.archive(good, model: model)
        #expect(full.message == "6개를 압축 파일로 저장했어요")
        let entries = try Self.unzip(#require(full.url))
        #expect(entries == [
            "Plan.md": Data("# 가".utf8), "plan 2.md": Data("# 나".utf8), "비교 표.csv": Data([0xEF, 0xBB, 0xBF]) + Data("가,나".utf8),
            "흐름.html": Data(ArtifactWebIsolation.sealed("<meta charset=utf-8>").utf8), "배치-도.svg": Data(Self.svg.utf8), "안내.pdf": binary,
        ])

        let part = try await box.exporter.archive([good[0], item(90, "없음", .document), item(91, "없는 파일", .file)], model: model)
        #expect(part.message == "1개를 압축 파일로 저장했어요. 2개는 읽지 못해 넣지 못했어요")
        #expect(try Self.unzip(#require(part.url)).keys.sorted() == ["Plan.md"])

        let gone = try await box.exporter.archive([good[0]], model: model, missing: 2)
        #expect(gone.message == "1개를 압축 파일로 저장했어요. 2개는 읽지 못해 넣지 못했어요")

        let before = try box.files()
        await #expect(throws: ArtifactExportError.nothingRead) { _ = try await box.exporter.archive([], model: model, missing: 1) }
        await #expect(throws: ArtifactExportError.nothingRead) { _ = try await box.exporter.archive([item(90, "없음", .document)], model: model) }
        await #expect(throws: ArtifactExportError.nothingPicked) { _ = try await box.exporter.archive([], model: model) }
        #expect(try box.files() == before)
    }

    @Test func CRC는_표준_확인값과_같다() {
        #expect(ArtifactZip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
    }

    // MARK: 도구

    static let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 200"><rect width="300" height="200" fill="red"/></svg>"#

    /// 시험 하나의 임시 폴더와 클립보드.
    @MainActor
    final class Box {
        let root: URL
        let folder: URL
        private let board = NSPasteboard.Name("hejo.test.export.\(UUID().uuidString)")
        let pasteboard: NSPasteboard
        let exporter: ArtifactExporter

        init() throws {
            pasteboard = NSPasteboard(name: board)
            root = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-export-\(UUID().uuidString)")
            folder = root.appendingPathComponent("저장")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            exporter = ArtifactExporter(
                folder: folder, pasteboard: pasteboard,
                openFile: { _ in Issue.record("파일을 열면 안 된다"); return false },
                printPages: { _, _ in Issue.record("인쇄 창을 열면 안 된다"); return false },
                webSnapshot: { _ in nil },
                drawing: { NSImage(data: Data($0.utf8)) })
        }

        deinit {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: root)
            NSPasteboard(name: board).releaseGlobally()
        }

        func files() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).map(\.precomposedStringWithCanonicalMapping).sorted()
        }

        func artifact(_ kind: ArtifactKind, title: String = "제목", file: String? = nil) -> Artifact {
            ArtifactFixtureModel.artifact("a", title, kind, file: file.map { ArtifactFile(name: $0, mime: "", size: 1) })
        }

        func content(_ kind: ArtifactKind, _ text: String, file: String? = nil) -> ArtifactContent {
            ArtifactContent(artifactID: "a", version: 1, kind: kind, content: text, file: file.map { ArtifactFile(name: $0, mime: "", size: 1) }, createdAt: "")
        }

        func run(_ option: ArtifactExportOption, _ kind: ArtifactKind, _ text: String, title: String = "제목") async throws -> ArtifactExportResult {
            try await exporter.run(option, artifact: artifact(kind, title: title), content: content(kind, text)) { Data() }
        }
    }

    /// 두 열짜리 표가 든 서식 글.
    static func grid(rows: Int, cell: (Int, Int) -> String) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: 14)
        let out = NSMutableAttributedString(string: "머리글\n", attributes: [.font: font])
        let table = NSTextTable()
        table.numberOfColumns = 2
        for row in 0..<rows {
            for column in 0..<2 {
                let style = NSMutableParagraphStyle()
                let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setWidth(10, type: .absoluteValueType, for: .padding)
                style.textBlocks = [block]
                out.append(NSAttributedString(string: cell(row, column) + "\n", attributes: [.font: font, .paragraphStyle: style]))
            }
        }
        out.append(NSAttributedString(string: "끝글", attributes: [.font: font]))
        return out
    }

    static func words(_ pdf: PDFDocument) -> [String] {
        (0..<pdf.pageCount).flatMap { (pdf.page(at: $0)?.string ?? "").split(whereSeparator: \.isWhitespace).map(String.init) }
    }

    static func wordText(_ url: URL) throws -> String {
        let document = try XMLDocument(data: #require(try unzip(url)["word/document.xml"]))
        return try document.nodes(forXPath: "//*[local-name()='p']").map { paragraph in
            try paragraph.nodes(forXPath: ".//*[local-name()='t' or (local-name()='tab' and local-name(..)='r')]")
                .map { $0.localName == "tab" ? "\t" : $0.stringValue ?? "" }.joined()
        }.joined(separator: "\n")
    }

    /// `unzip -t`로 검사하고 Python의 zipfile로 내용을 읽는다. Python이 없는 기기에서는 `unzip`으로 읽는다.
    static func unzip(_ url: URL) throws -> [String: Data] {
        let check = try tool("/usr/bin/unzip", ["-t", url.path])
        #expect(check.status == 0)
        let script = """
        import base64, json, sys, zipfile
        z = zipfile.ZipFile(sys.argv[1])
        assert z.testzip() is None
        assert len(set(z.namelist())) == len(z.namelist())
        print(json.dumps({n: base64.b64encode(z.read(n)).decode() for n in z.namelist()}))
        """
        if try tool("/usr/bin/python3", ["-I", "-c", "import zipfile"]).status == 0 {
            let result = try tool("/usr/bin/python3", ["-I", "-c", script, url.path])
            #expect(result.status == 0)
            return try JSONDecoder().decode([String: Data].self, from: result.output)
        }
        let names = String(decoding: try tool("/usr/bin/unzip", ["-Z1", url.path]).output, as: UTF8.self).split(separator: "\n").map(String.init)
        return try Dictionary(uniqueKeysWithValues: names.map { name in
            let pattern = name.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            return (name, try tool("/usr/bin/unzip", ["-p", url.path, pattern]).output)
        })
    }

    private static func tool(_ path: String, _ arguments: [String]) throws -> (status: Int32, output: Data) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }
}
