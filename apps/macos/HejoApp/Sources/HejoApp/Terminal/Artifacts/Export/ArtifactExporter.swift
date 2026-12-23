import AppKit
import HejoCore
import PDFKit

enum ArtifactExportOption: String, CaseIterable, Identifiable, Sendable {
    case copyText, copyTable, copyImage
    case pdf, word, markdown, excel, csv, webImage, html, png, svg
    case original, openElsewhere, print

    var id: String { rawValue }
    var title: String {
        switch self {
        case .copyText: "내용 복사"
        case .copyTable: "표 복사"
        case .copyImage: "그림 복사"
        case .pdf: "PDF로 저장"
        case .word: "Word로 저장"
        case .markdown: "마크다운으로 저장"
        case .excel: "Excel로 저장"
        case .csv: "CSV로 저장"
        case .webImage: "그림으로 저장"
        case .html: "웹페이지 파일로 저장"
        case .png: "PNG로 저장"
        case .svg: "SVG로 저장"
        case .original: "원본 저장"
        case .openElsewhere: "다른 앱으로 열기"
        case .print: "인쇄"
        }
    }
}

/// 내보낸 결과. 화면은 `message`를 알림으로 보인다.
struct ArtifactExportResult: Equatable, Sendable {
    var message: String
    /// 저장한 파일. 복사·인쇄는 `nil`.
    var url: URL?
}

enum ArtifactExportError: LocalizedError, Equatable {
    case unsupported, unreadable, badImage, webImage, tooWide, tooLarge, nothingPicked, nothingRead, noFolder, save, copy, print

    var errorDescription: String? {
        switch self {
        case .unsupported: "이 종류는 그렇게 내보낼 수 없어요."
        case .unreadable: "내용을 읽지 못해 내보내지 못했어요."
        case .badImage: "그림을 읽지 못해 내보내지 못했어요."
        case .webImage: "웹페이지를 그림으로 만들지 못했어요. 웹페이지 파일로 저장해 주세요."
        case .tooWide: "칸이나 열이 Excel 한도보다 커요. CSV로 저장해 주세요."
        case .tooLarge: "압축 파일이 너무 커요. 나눠서 골라 주세요."
        case .nothingPicked: "고른 것이 없어요."
        case .nothingRead: "고른 것을 하나도 읽지 못해 저장하지 않았어요."
        case .noFolder: "다운로드 폴더를 찾지 못했어요."
        case .save: "파일을 저장하지 못했어요. 남은 공간과 다운로드 폴더 권한을 확인해 주세요."
        case .copy: "복사하지 못했어요."
        case .print: "인쇄할 수 없는 결과물이에요."
        }
    }
}

/// 결과물을 클립보드·파일·인쇄로 내보낸다. 디스크에는 사용자가 저장한 것만 남는다.
@MainActor
struct ArtifactExporter {
    /// 저장하는 폴더. 같은 이름이 있으면 덮어쓰지 않고 번호를 붙인다.
    var folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    var pasteboard = NSPasteboard.general
    /// 저장한 파일을 다른 앱으로 연다. 열 앱이 없으면 `false`.
    var openFile: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    /// 인쇄 창을 연다(쪽, 작업 이름).
    var printPages: @MainActor (PDFDocument, String) -> Bool = { ArtifactExporter.showPrintPanel($0, title: $1) }
    var webSnapshot: @MainActor (String) async -> NSImage? = { await ArtifactWebSnapshot.full(html: $0, width: 1280) }
    var drawing: @MainActor (String) async -> NSImage? = { await ArtifactWebSnapshot.drawing($0) }

    static func options(for artifact: Artifact) -> [ArtifactExportOption] { options(artifact.kind, file: artifact.file) }

    private static func options(_ kind: ArtifactKind, file: ArtifactFile?) -> [ArtifactExportOption] {
        switch kind {
        case .document: [.copyText, .pdf, .word, .markdown, .print]
        case .table: [.copyTable, .excel, .csv, .pdf, .print]
        case .web: [.webImage, .html, .print]
        case .image: [.copyImage, .png, .svg, .print]
        case .file: [.original, .openElsewhere] + (["pdf", "png", "jpg", "jpeg"].contains(fileExtension(file).lowercased()) ? [.print] : [])
        case .unknown: []
        }
    }

    /// 실패는 던진다. 보일 글은 `message(for:)`가 만든다.
    func run(_ option: ArtifactExportOption, artifact: Artifact, content: ArtifactContent,
             file: @MainActor () async throws -> Data) async throws -> ArtifactExportResult {
        let source = content.file ?? artifact.file
        guard Self.options(content.kind, file: source).contains(option) else { throw ArtifactExportError.unsupported }
        let title = artifact.title
        switch option {
        case .copyText:
            return try copy(Data(content.content.utf8), as: .string)
        case .copyTable:
            return try copy(Data(Self.tabbed(ArtifactTable(csv: content.content)).utf8), as: .string)
        case .copyImage:
            return try copy(ArtifactPages.png(await draw(content), scale: 2), as: .png)
        case .pdf:
            return try save(pages(content, title: title), title, "pdf")
        case .word:
            return try save(Self.word(Self.withAddresses(ArtifactRichText.make(content.content))), title, "docx")
        case .excel:
            return try save(ArtifactWorkbook.make(ArtifactTable(csv: content.content)), title, "xlsx")
        case .markdown, .csv, .html, .svg:
            guard let original = Self.original(content) else { throw ArtifactExportError.unsupported }
            var result = try save(original.data, title, original.ext)
            if option == .csv, Self.plainCells(content.content) != content.content {
                result.message += ". 수식으로 시작하는 칸은 앞에 '를 붙여 글자로 넣었어요"
            } else if option == .svg, content.content.contains(/<\s*([\w-]+:)?script|[\s\/"']on\w+\s*=|javascript:/.ignoresCase()) {
                result.message += ". 그림 안에 코드가 있어 브라우저에서 열면 실행될 수 있어요"
            } else if option == .html, content.content.contains(/<\s*script|[\s\/"']on\w+\s*=|javascript:|http-equiv/.ignoresCase()) {
                result.message += ". 브라우저에서 열면 앱과 달리 인터넷에 연결될 수 있어요"
            }
            return result
        case .webImage:
            let image = try await snapshot(content)
            // 찍힌 화소를 그대로 살린다.
            let pixels = image.representations.map(\.pixelsWide).max() ?? 0
            var result = try save(ArtifactPages.png(image, scale: pixels > 0 ? CGFloat(pixels) / image.size.width : 2), title, "png")
            if Self.isCut(image) { result.message += Self.cutText }
            return result
        case .png:
            return try save(ArtifactPages.png(await draw(content), scale: 2), title, "png")
        case .original:
            return try save(await file(), title, Self.fileExtension(source))
        case .openElsewhere:
            var result = try save(await file(), title, Self.fileExtension(source))
            result.message = result.url.map(openFile) == true ? "다른 앱으로 열었어요" : "다운로드 폴더에 저장했지만 열 수 있는 앱을 찾지 못했어요"
            return result
        case .print:
            let page = content.kind == .web ? try await snapshot(content) : nil
            let data: Data = switch content.kind {
            case .web: try ArtifactPages.longImage(page!, title: title)
            case .image: try ArtifactPages.image(await draw(content), title: title)
            case .file where Self.fileExtension(source).lowercased() == "pdf": try await file()
            case .file:
                if let image = ArtifactPicture.image(try await file()) { try ArtifactPages.image(image, title: title) } else { throw ArtifactExportError.badImage }
            default: try pages(content, title: title)
            }
            guard let document = PDFDocument(data: data), !document.isLocked, document.allowsPrinting, printPages(document, title) else {
                throw ArtifactExportError.print
            }
            return ArtifactExportResult(message: "인쇄 창을 열었어요" + (page.map(Self.isCut) == true ? Self.cutText : ""))
        }
    }

    /// 고른 것들을 압축 파일 하나로 저장한다. 읽지 못한 것은 빼고 그 수를 알린다. `missing`은 부르기 전에 이미 찾지 못한 수다.
    func archive(_ artifacts: [Artifact], model: any ArtifactScreenModel, missing: Int = 0) async throws -> ArtifactExportResult {
        guard !artifacts.isEmpty else { throw missing > 0 ? ArtifactExportError.nothingRead : .nothingPicked }
        let (url, handle) = try create("아티팩트 모음", "zip")
        do {
            var zip = ArtifactZip { try handle.write(contentsOf: $0) }
            var names = Set<String>()
            for artifact in artifacts {
                try Task.checkCancellation()
                guard let item = try? await Self.original(artifact, model: model) else { continue }
                let base = Self.fileName(artifact.title, ext: item.ext)
                var name = Self.join(base, item.ext), number = 2
                // 대소문자만 다른 이름도 풀 때 서로 덮어쓴다.
                while !names.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                    name = Self.join("\(base) \(number)", item.ext)
                    number += 1
                }
                try zip.add(name, item.data)
            }
            guard !names.isEmpty else { throw ArtifactExportError.nothingRead }
            try zip.finish()
            try handle.close()
            let missed = artifacts.count - names.count + missing
            return ArtifactExportResult(message: "\(names.count)개를 압축 파일로 저장했어요" + (missed > 0 ? ". \(missed)개는 읽지 못해 넣지 못했어요" : ""), url: url)
        } catch {
            throw Self.discard(url, handle, after: error)
        }
    }

    /// 알림에 보일 글.
    static func message(for error: any Error) -> String {
        // 연결이 바뀌어 읽기가 끊긴 것도 조용히 넘기지 않는다.
        let known = error is CancellationError ? ArtifactExportError.unreadable : error as? ArtifactExportError
        return known?.errorDescription ?? TerminalErrorText.text(error)
    }

    // MARK: 복사와 저장

    private func copy(_ data: Data, as type: NSPasteboard.PasteboardType) throws -> ArtifactExportResult {
        pasteboard.clearContents()
        guard pasteboard.setData(data, forType: type) else { throw ArtifactExportError.copy }
        return ArtifactExportResult(message: "복사했어요")
    }

    private func save(_ data: Data, _ title: String, _ ext: String) throws -> ArtifactExportResult {
        let (url, handle) = try create(title, ext)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            throw Self.discard(url, handle, after: error)
        }
        return ArtifactExportResult(message: "다운로드 폴더에 저장했어요", url: url)
    }

    /// 빈 파일을 새로 만들어 연다. 이미 있으면 여는 것 자체가 실패하므로 그 사이 생긴 파일도 덮어쓰지 않는다.
    private func create(_ title: String, _ ext: String) throws -> (URL, FileHandle) {
        var isFolder: ObjCBool = false
        guard let folder, FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw ArtifactExportError.noFolder
        }
        let base = Self.fileName(title, ext: ext)
        var number = 1
        while true {
            let url = folder.appendingPathComponent(Self.join(number == 1 ? base : "\(base) \(number)", ext), isDirectory: false)
            let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
            if descriptor >= 0 { return (url, FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)) }
            guard errno == EEXIST else { throw ArtifactExportError.save }
            number += 1
        }
    }

    /// 반쯤 쓴 파일을 지우고 던질 오류를 돌려준다.
    private static func discard(_ url: URL, _ handle: FileHandle, after error: any Error) -> any Error {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
        return error is ArtifactExportError || error is CancellationError ? error : ArtifactExportError.save
    }

    /// 제목으로 만든 파일 이름(확장자 빼고). 폴더를 벗어나거나 숨겨지거나 확장자를 속이는 이름이 되지 않게 한다.
    static func fileName(_ title: String, ext: String) -> String {
        let scalars = title.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            if "/:\\".unicodeScalars.contains(scalar) { return "-" }
            if scalar.properties.isBidiControl { return nil }
            return scalar.properties.generalCategory == .control || scalar.properties.isWhitespace ? " " : scalar
        }
        var name = String(String.UnicodeScalarView(scalars.drop { $0 == "." || $0 == " " }))
        if !ext.isEmpty, name.lowercased().hasSuffix("." + ext.lowercased()) { name.removeLast(ext.count + 1) }
        // 파일 이름은 255바이트까지다. 번호와 확장자 자리를 남긴다.
        while name.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "결과물" : name
    }

    private static func join(_ base: String, _ ext: String) -> String { ext.isEmpty ? base : "\(base).\(ext)" }

    private static func fileExtension(_ file: ArtifactFile?) -> String {
        let ext = ((file?.name ?? "") as NSString).pathExtension
        return ext.utf8.count <= 10 && ext.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) } ? ext : ""
    }

    // MARK: 바꾸기

    /// 원본 꼴의 파일. 표에는 엑셀이 한글을 바로 읽도록 UTF-8 표시(BOM)를 붙이고 수식으로 시작하는 칸을 글자로 만든다.
    /// 웹페이지에는 바깥과 이어지지 못하게 하는 규칙을 적는다.
    private static func original(_ content: ArtifactContent) -> (ext: String, data: Data)? {
        let text = content.content
        return switch content.kind {
        case .document: ("md", Data(text.utf8))
        case .table: ("csv", (text.unicodeScalars.first == "\u{FEFF}" ? Data() : Data([0xEF, 0xBB, 0xBF])) + Data(plainCells(text).utf8))
        case .web: ("html", Data(ArtifactWebIsolation.sealed(text).utf8))
        case .image: ("svg", Data(text.utf8))
        case .file, .unknown: nil
        }
    }

    private static func original(_ artifact: Artifact, model: any ArtifactScreenModel) async throws -> (ext: String, data: Data) {
        if artifact.kind == .file {
            let (file, data) = try await model.file(artifact.id, version: artifact.version)
            return (fileExtension(file), data)
        }
        guard let item = original(try await model.content(artifact.id, version: artifact.version)) else { throw ArtifactExportError.unsupported }
        return item
    }

    /// 수식으로 시작하는 칸만 글자로 바꾼 CSV. 나머지는 한 글자도 바꾸지 않는다.
    private static func plainCells(_ csv: String) -> String {
        let source = ArtifactTableSource(csv)
        var changed: [ArtifactCell: String] = [:]
        for (row, cells) in source.values.enumerated() {
            for (column, value) in cells.enumerated() {
                let text = ArtifactTable.asText(value)
                if text != value { changed[ArtifactCell(row: row, column: column)] = text }
            }
        }
        return changed.isEmpty ? csv : source.setting(changed)
    }

    private static let cutText = ". 페이지가 길어 앞부분만 담았어요"
    private static func isCut(_ page: NSImage) -> Bool { page.size.height >= ArtifactWebSnapshot.maxHeight }

    /// 종이와 Word에서는 링크를 누를 수 없으므로, 글이 주소와 다르면 뒤에 주소를 적는다.
    static func withAddresses(_ text: NSAttributedString) -> NSAttributedString {
        let full = NSMutableAttributedString(attributedString: text)
        var links: [(end: Int, address: String)] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let address = (value as? URL)?.absoluteString ?? value as? String else { return }
            let shown = text.attributedSubstring(from: range).string
            let same = [address, address.removingPercentEncoding ?? address].contains { $0 == shown || $0 == shown + "/" || $0.hasSuffix("://" + shown) }
            if !same { links.append((NSMaxRange(range), address)) }
        }
        for (end, address) in links.reversed() {
            var attributes = text.attributes(at: end - 1, effectiveRange: nil)
            attributes[.link] = nil
            full.insert(NSAttributedString(string: " (\(address))", attributes: attributes), at: end)
        }
        return full
    }

    /// 다른 앱의 표에 바로 붙는 글(칸은 탭, 줄은 줄바꿈). 수식으로 시작하는 칸은 글자로 붙는다.
    private static func tabbed(_ table: ArtifactTable) -> String {
        table.rows.map { row in
            row.map(ArtifactTable.asText).map { cell in
                cell.contains { $0 == "\t" || $0 == "\"" || $0.isNewline } ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    private func pages(_ content: ArtifactContent, title: String) throws -> Data {
        content.kind == .table ? try ArtifactPages.table(ArtifactTable(csv: content.content), title: title)
            : try ArtifactPages.document(Self.withAddresses(ArtifactRichText.make(content.content)), title: title)
    }

    static func word(_ text: NSAttributedString) throws -> Data {
        let flat = NSMutableAttributedString(attributedString: text)
        var cells: [(NSRange, NSParagraphStyle, isLast: Bool)] = []
        // AppKit의 Word 내보내기는 표를 칸마다 한 문단으로 푼다. 한 줄의 칸들이 한 줄에 남도록 탭으로 잇는다.
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle, let cell = style.textBlocks.last as? NSTextTableBlock else { return }
            cells.append((range, style, cell.startingColumn + cell.columnSpan >= cell.table.numberOfColumns))
        }
        for (range, style, isLast) in cells {
            if let plain = style.mutableCopy() as? NSMutableParagraphStyle {
                plain.textBlocks = []
                flat.addAttribute(.paragraphStyle, value: plain, range: range)
            }
            let end = NSRange(location: NSMaxRange(range) - 1, length: 1)
            if !isLast, flat.attributedSubstring(from: end).string == "\n" { flat.replaceCharacters(in: end, with: "\t") }
        }
        return try flat.data(from: NSRange(location: 0, length: flat.length), documentAttributes: [
            .documentType: NSAttributedString.DocumentType.officeOpenXML, .paperSize: NSValue(size: ArtifactPages.paper),
        ])
    }

    private func draw(_ content: ArtifactContent) async throws -> NSImage {
        guard let image = await drawing(content.content), image.size.width > 0 else { throw ArtifactExportError.badImage }
        return image
    }

    private func snapshot(_ content: ArtifactContent) async throws -> NSImage {
        guard let image = await webSnapshot(content.content), image.size.width > 0 else { throw ArtifactExportError.webImage }
        return image
    }

    private static func showPrintPanel(_ document: PDFDocument, title: String) -> Bool {
        guard let info = NSPrintInfo.shared.copy() as? NSPrintInfo else { return false }
        // 여백은 쪽 안에 이미 있다.
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (0, 0, 0, 0)
        guard let operation = document.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else { return false }
        operation.jobTitle = title
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
        return true
    }
}
