import AppKit
import HejoCore
import PDFKit
import SwiftUI

/// 무대 가운데: 종류에 맞는 화면. 종이를 그리는 화면들은 스스로 스크롤하므로 여기서 감싸지 않는다.
struct ArtifactViewerBody: View {
    let artifact: Artifact
    let content: ArtifactContent
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let session: ArtifactViewerSession
    let onQuote: ((String) -> Void)?

    var body: some View {
        Group {
            if let draft = model.editing {
                editor(draft.kind).allowsHitTesting(!session.isSaving)
            } else if session.isComparing(model: model, state: state) {
                comparison
            } else {
                viewing
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .id(content.artifactID)
    }

    @ViewBuilder private func editor(_ kind: ArtifactKind) -> some View {
        let text = Binding(get: { model.editing?.text ?? "" }, set: { model.editing?.text = $0 })
        if kind == .table {
            ArtifactTableEditor(text: text, zoom: state.zoom)
        } else {
            ArtifactDocumentEditor(text: text, zoom: state.zoom)
        }
    }

    @ViewBuilder private var comparison: some View {
        switch session.comparison {
        case .loading:
            ArtifactViewerWaiting(text: "앞 판을 읽는 중이에요")
        case .ready(let old, let kind, _):
            ArtifactDiffView(kind: kind, old: old.content, new: content.content, zoom: state.zoom)
        case .failed:
            ArtifactViewerMessage(symbol: "exclamationmark.triangle", title: "앞 판을 읽지 못했어요", detail: "연결을 확인하고 다시 시도해 주세요.") {
                ArtifactViewerLink(title: "다시 시도", identifier: "artifact.compare.retry") { session.retryComparison() }
            }
        }
    }

    @ViewBuilder private var viewing: some View {
        switch content.kind {
        case .document:
            ArtifactDocumentView(markdown: content.content, zoom: state.zoom, onQuote: onQuote)
        case .table:
            ArtifactTableView(table: ArtifactTable(csv: content.content), zoom: state.zoom, onQuote: onQuote)
        case .web:
            if state.showsCode {
                ArtifactSourceView(source: content.content, zoom: state.zoom)
            } else {
                ArtifactWebView(html: content.content, zoom: state.zoom)
            }
        case .image:
            ArtifactDrawingView(source: content.content, title: artifact.title, zoom: state.zoom)
        case .file:
            ArtifactFileView(content: content, title: artifact.title, model: model, zoom: state.zoom, onQuote: onQuote)
        case .unknown:
            ArtifactViewerMessage(symbol: ArtifactKind.unknown.symbol, title: "이 앱에서 열 수 없는 종류예요", detail: "앱을 새 버전으로 바꾸면 볼 수 있어요.")
        }
    }
}

// MARK: 코드와 글

/// 고를 수 있는 고정폭 코드.
struct ArtifactSourceView: View {
    let source: String
    let zoom: Int

    var body: some View {
        ArtifactAttributedView(text: Self.styled(source, font: .monospacedSystemFont(ofSize: 12.5, weight: .regular)), zoom: zoom)
    }

    static func styled(_ text: String, font: NSFont, paragraphSpacing: CGFloat = 0) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.3
        style.paragraphSpacing = paragraphSpacing
        return NSAttributedString(
            string: text, attributes: [.font: font, .foregroundColor: NSColor(Color(hex: ArtifactPaper.ink)), .paragraphStyle: style])
    }
}

// MARK: 그림

/// 직원이 그린 SVG. 격리된 웹 프로세스가 그린 그림만 받아 보인다. 그리지 못하면 코드를 보인다.
private struct ArtifactDrawingView: View {
    let source: String
    let title: String
    let zoom: Int
    @Local private var drawn: (source: String, image: NSImage?)?

    var body: some View {
        Group {
            if let drawn, drawn.source == source {
                if let image = drawn.image {
                    ArtifactPictureView(image: image, title: title, zoom: zoom, isVector: true)
                } else {
                    ArtifactSourceView(source: source, zoom: zoom)
                }
            } else {
                ArtifactViewerWaiting(text: "그림을 그리는 중이에요")
            }
        }
        .task(id: source) {
            // 가장 크게 키웠을 때(200%)도 선명한 폭이다.
            let image = await ArtifactWebSnapshot.drawing(
                source, width: (ArtifactPaper.width - ArtifactPaper.padding * 2) * 4, background: ArtifactPaper.background)
            if !Task.isCancelled { drawn = (source, image) }
        }
    }
}

enum ArtifactPicture {
    /// 벡터 그림을 그대로 크게 그리면 메모리를 너무 쓰므로 세로를 막는다.
    static let maxVectorHeight: CGFloat = 4_000

    /// 사진 파일. 이름만 사진인 SVG나 PDF는 앱 안에서 그리지 않는다.
    static func image(_ data: Data) -> NSImage? {
        guard let bitmap = NSBitmapImageRep(data: data), bitmap.size.width > 0, bitmap.size.height > 0 else { return nil }
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        return image
    }

    /// 그림의 크기. SVG는 종이 폭에 맞추고, 사진은 원래보다 키우지 않는다. 확대는 그 크기에 곱한다.
    static func size(_ natural: CGSize, paper: CGFloat, zoom: Int, isVector: Bool) -> CGSize {
        var scale = paper / natural.width
        if isVector { scale = min(scale, maxVectorHeight / natural.height) } else { scale = min(scale, 1) }
        scale *= CGFloat(zoom) / 100
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }
}

struct ArtifactPictureView: View {
    private static let margin: CGFloat = 24
    let image: NSImage
    let title: String
    let zoom: Int
    var isVector = false

    var body: some View {
        GeometryReader { proxy in
            let paper = min(ArtifactPaper.width, max(240, proxy.size.width - Self.margin * 2))
            let inset = min(ArtifactPaper.padding, paper * 0.1)
            let size = ArtifactPicture.size(image.size, paper: paper - inset * 2, zoom: zoom, isVector: isVector)
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: scaled(size))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("artifact.picture")
                    .padding(inset * CGFloat(zoom) / 100)
                    .background(Color(hex: ArtifactPaper.background), in: RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 6)
                    .padding(Self.margin)
                    .frame(minWidth: proxy.size.width, minHeight: proxy.size.height, alignment: .top)
            }
        }
    }

    /// 벡터 그림은 보이는 크기로 그려야 확대해도 흐려지지 않는다.
    private func scaled(_ size: CGSize) -> NSImage {
        guard isVector, let copy = image.copy() as? NSImage else { return image }
        copy.size = size
        return copy
    }
}

// MARK: 파일

/// 파일 종류. PDF와 그림은 바이트를 받아 그리고, 나머지는 서버가 만든 미리보기를 보인다. 웹 보기는 쓰지 않는다.
struct ArtifactFileView: View {
    enum Format { case pdf, picture, preview }

    private enum Loaded {
        case pdf(PDFDocument)
        case picture(NSImage)
        /// 받았지만 열 수 없다(깨졌거나 암호가 있다).
        case unreadable
        case failed
    }

    private struct Key: Equatable {
        var artifactID: String
        var version: Int
        var attempt: Int
    }

    let content: ArtifactContent
    let title: String
    let model: any ArtifactScreenModel
    let zoom: Int
    let onQuote: ((String) -> Void)?
    @Local private var loaded: Loaded?
    @Local private var attempt = 0

    static func format(_ name: String) -> Format {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": .pdf
        case "png", "jpg", "jpeg": .picture
        default: .preview
        }
    }

    var body: some View {
        let format = Self.format(content.file?.name ?? "")
        if format == .preview {
            preview
        } else {
            bytes.task(id: Key(artifactID: content.artifactID, version: content.version, attempt: attempt)) { await load(format) }
        }
    }

    @ViewBuilder private var preview: some View {
        switch content.filePreview {
        case .rows(let rows):
            ArtifactTableView(table: ArtifactTable(rows: rows), zoom: zoom, sheet: true, onQuote: onQuote)
        case .paragraphs(let paragraphs):
            ArtifactAttributedView(
                text: ArtifactSourceView.styled(paragraphs.joined(separator: "\n"), font: .systemFont(ofSize: 14), paragraphSpacing: 8), zoom: zoom)
        case nil:
            unreadable
        }
    }

    @ViewBuilder private var bytes: some View {
        switch loaded {
        case nil:
            ArtifactViewerWaiting(text: "파일을 읽는 중이에요")
        case .pdf(let document):
            ArtifactPDFView(document: document, zoom: zoom)
        case .picture(let image):
            ArtifactPictureView(image: image, title: title, zoom: zoom)
        case .unreadable:
            unreadable
        case .failed:
            ArtifactViewerMessage(symbol: "exclamationmark.triangle", title: "파일을 읽지 못했어요", detail: "연결을 확인하고 다시 시도해 주세요.") {
                ArtifactViewerLink(title: "다시 시도", identifier: "artifact.file.retry") { attempt += 1 }
            }
        }
    }

    private var unreadable: some View {
        let kind = content.file.map { "\($0.formatName) 파일, \($0.sizeText)" } ?? "파일"
        return ArtifactViewerMessage(symbol: "paperclip", title: "미리 볼 수 없는 파일이에요", detail: "\(kind). 내보내기에서 '원본 저장'을 누르면 열어 볼 수 있어요.")
    }

    private func load(_ format: Format) async {
        loaded = nil
        do {
            let data = try await model.file(content.artifactID, version: content.version).data
            guard !Task.isCancelled else { return }
            if format == .pdf {
                loaded = ArtifactPDF.open(data).map(Loaded.pdf) ?? .unreadable
            } else {
                loaded = ArtifactPicture.image(data).map(Loaded.picture) ?? .unreadable
            }
        } catch {
            if !Task.isCancelled { loaded = .failed }
        }
    }
}

// MARK: PDF

@MainActor
enum ArtifactPDF {
    /// 열 수 없거나 암호가 걸렸으면 `nil`. 문서 안 이동을 뺀 링크와 양식의 동작을 모두 뗀다.
    static func open(_ data: Data) -> PDFDocument? {
        guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else { return nil }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations {
                annotation.isReadOnly = true
                if annotation.url != nil { annotation.url = nil }
                if let action = annotation.action, !(action is PDFActionGoTo) { annotation.action = nil }
            }
        }
        return document
    }
}

private struct ArtifactPDFView: NSViewRepresentable {
    let document: PDFDocument
    let zoom: Int

    /// 바깥으로 나가는 링크를 받아 아무것도 하지 않는다. `PDFView`는 자기 자신을 델리게이트로 두면 배율을 바꿀 때 끝없이 자기를 부른다.
    final class Coordinator: NSObject, @preconcurrency PDFViewDelegate {
        @MainActor func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}
        @MainActor func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) {}
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ArtifactQuietPDFView {
        let view = ArtifactQuietPDFView()
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .clear
        view.autoScales = false
        view.delegate = context.coordinator
        view.setAccessibilityIdentifier("artifact.pdf")
        return view
    }

    func updateNSView(_ view: ArtifactQuietPDFView, context: Context) {
        if view.document !== document { view.document = document }
        let scale = CGFloat(zoom) / 100
        guard view.scaleFactor != scale || view.minScaleFactor != scale else { return }
        // 손가락 확대로 바닥줄의 숫자와 어긋나지 않게 배율을 묶는다.
        view.minScaleFactor = min(view.minScaleFactor, scale)
        view.maxScaleFactor = max(view.maxScaleFactor, scale)
        view.scaleFactor = scale
        view.minScaleFactor = scale
        view.maxScaleFactor = scale
    }
}

/// 문서 안에서만 움직이는 PDF 화면.
final class ArtifactQuietPDFView: PDFView {
    override func perform(_ action: PDFAction) {
        if action is PDFActionGoTo { super.perform(action) }
    }

    /// 기본 메뉴의 확대·쪽 배치는 바닥줄과 어긋나고 웹 검색은 바깥으로 나가므로 복사만 둔다.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard currentSelection != nil else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "복사", action: #selector(copy(_:)), keyEquivalent: "").target = self
        return menu
    }
}
