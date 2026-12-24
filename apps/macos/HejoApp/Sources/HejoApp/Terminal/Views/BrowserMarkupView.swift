import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// 화면과 합친 그림이 함께 쓰는 선 그리기. 선의 점은 그림 기준 0~1 좌표이고 원점은 좌상단이다.
enum BrowserMarkupRenderer {
    /// 원점이 좌상단이고 y가 아래로 커지는 좌표에 그린다. 굵기도 그림 크기에 비례해 화면과 합친 그림이 같다.
    static func draw(_ strokes: [[CGPoint]], in context: CGContext, size: CGSize) {
        let width = max(size.width, size.height) * 0.005
        context.setLineCap(.round)
        context.setLineJoin(.round)
        // 흰 테두리를 먼저 깔아 어두운 화면에서도 빨간 선이 보이게 한다.
        for (color, lineWidth) in [(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), width * 1.7),
                                   (CGColor(srgbRed: 0.9, green: 0.1, blue: 0.12, alpha: 1), width)] {
            context.setStrokeColor(color)
            context.setLineWidth(lineWidth)
            for stroke in strokes {
                guard let first = stroke.first else { continue }
                context.move(to: CGPoint(x: first.x * size.width, y: first.y * size.height))
                // 점 하나도 길이 0인 선으로 그려 둥근 점이 된다.
                for point in stroke.count == 1 ? stroke[...] : stroke.dropFirst() {
                    context.addLine(to: CGPoint(x: point.x * size.width, y: point.y * size.height))
                }
                context.strokePath()
            }
        }
    }

    /// 원본 픽셀 크기로 선을 합친 PNG. 만들지 못하면 nil.
    static func png(_ image: CGImage, strokes: [[CGPoint]]) -> Data? {
        let size = CGSize(width: image.width, height: image.height)
        // 원본의 색 공간을 그대로 써서 선이 없는 자리의 색이 바뀌지 않게 한다.
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
            ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        draw(strokes, in: context, size: size)
        let output = NSMutableData()
        guard let merged = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(
                output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, merged, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

/// 멈춘 그림 한 장과 그 위에 그린 선. 메모리에만 있다.
@MainActor @Observable
final class BrowserMarkup {
    static let guide = "화면에 표시한 뒤 입력칸에 붙이세요"
    static let renderFailure = "표시한 그림을 만들지 못했습니다. 다시 시도하세요."

    let image: CGImage
    private(set) var strokes: [[CGPoint]] = []
    /// 붙이는 중이거나 이미 붙였다. 붙인 뒤에는 이 화면을 연 쪽이 닫는다.
    private(set) var attaching = false
    /// 붙이지 못한 이유.
    private(set) var failure: String?
    /// 닫힌 뒤에는 만들던 그림을 넘기지 않는다.
    @ObservationIgnored var visible = true
    @ObservationIgnored private var dragStart: CGPoint?
    /// 끄는 도중 되돌리거나 지우면 그 끌기의 나머지는 그리지 않는다.
    @ObservationIgnored private var tracing = false

    init(image: CGImage) { self.image = image }

    /// 끌기 한 번이 선 하나다. 그림 밖의 점은 가장자리에 둔다.
    func drag(from start: CGPoint, to location: CGPoint, in rect: CGRect) {
        guard !attaching, let point = Self.point(location, in: rect) else { return }
        if dragStart != start {
            guard let first = Self.point(start, in: rect) else { return }
            dragStart = start
            tracing = true
            strokes.append(first == point ? [first] : [first, point])
        } else if tracing, strokes[strokes.count - 1].last != point {
            strokes[strokes.count - 1].append(point)
        }
    }

    func endDrag() { dragStart = nil }

    func undo() {
        guard !attaching, !strokes.isEmpty else { return }
        tracing = false
        strokes.removeLast()
    }

    func clear() {
        guard !attaching else { return }
        tracing = false
        strokes = []
    }

    /// 합친 그림을 넘긴다. 실패하면 이유를 남기고 그린 선은 그대로 둔다.
    func attach(render: @escaping @Sendable (CGImage, [[CGPoint]]) -> Data? = { BrowserMarkupRenderer.png($0, strokes: $1) },
                deliver: @MainActor (Data) async -> String?) async {
        guard !attaching else { return }
        attaching = true
        failure = nil
        let image = image, strokes = strokes
        let data = await Task.detached(priority: .userInitiated) { render(image, strokes) }.value
        guard visible else { attaching = false; return }
        failure = if let data { await deliver(data) } else { Self.renderFailure }
        if failure != nil { attaching = false }
    }

    private static func point(_ location: CGPoint, in rect: CGRect) -> CGPoint? {
        // 오른쪽·아래 경계는 `normalized`가 받지 않으므로 바로 안쪽으로 자른다.
        SecureScreenLayout.normalized(
            CGPoint(x: min(max(location.x, rect.minX), rect.maxX.nextDown),
                    y: min(max(location.y, rect.minY), rect.maxY.nextDown)), in: rect)
    }
}

/// 멈춘 브라우저 그림 위에 마우스로 표시해 한 장으로 넘기는 화면.
struct BrowserMarkupView: View {
    private let onCancel: @MainActor () -> Void
    private let onAttach: @MainActor (Data) async -> String?
    @Local private var markup: BrowserMarkup
    @Environment(\.palette) private var palette

    /// `onAttach`는 붙였으면 nil, 못 붙였으면 이유를 돌려준다.
    init(image: CGImage, onCancel: @escaping @MainActor () -> Void,
         onAttach: @escaping @MainActor (Data) async -> String?) {
        self.onCancel = onCancel
        self.onAttach = onAttach
        _markup = Local(wrappedValue: BrowserMarkup(image: image))
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let rect = SecureScreenLayout.fitted(
                    CGSize(width: markup.image.width, height: markup.image.height), in: proxy.size)
                drawing(rect.size)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
            .background(palette.background)
            bar
        }
        .foregroundStyle(palette.cardInk)
        .background(palette.agentBubble)
        .privacySensitive()
        .onAppear { markup.visible = true }
        .onDisappear { markup.visible = false }
    }

    private func drawing(_ size: CGSize) -> some View {
        let strokes = markup.strokes
        return Image(decorative: markup.image, scale: 1)
            .resizable()
            .interpolation(.high)
            .overlay {
                Canvas { context, size in
                    context.withCGContext { BrowserMarkupRenderer.draw(strokes, in: $0, size: size) }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged {
                    markup.drag(from: $0.startLocation, to: $0.location, in: CGRect(origin: .zero, size: size))
                }
                .onEnded { _ in markup.endDrag() })
            .accessibilityElement()
            .accessibilityLabel("표시할 화면")
            .accessibilityValue("표시 \(strokes.count)개")
            .accessibilityIdentifier("chat.browserMarkup.canvas")
    }

    private var bar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button("취소", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(markup.attaching)
                    .accessibilityIdentifier("chat.browserMarkup.cancel")
                Spacer(minLength: 8)
                Button("되돌리기") { markup.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(markup.strokes.isEmpty || markup.attaching)
                    .accessibilityIdentifier("chat.browserMarkup.undo")
                Button("모두 지우기") { markup.clear() }
                    .disabled(markup.strokes.isEmpty || markup.attaching)
                    .accessibilityIdentifier("chat.browserMarkup.clear")
                Button { Task { await markup.attach(deliver: onAttach) } } label: {
                    Label("입력칸에 붙이기", systemImage: "paperclip")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TerminalPalette.amberInk)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(palette.accent, in: RoundedRectangle(cornerRadius: 8))
                        .opacity(markup.attaching ? 0.5 : 1)
                }
                .buttonStyle(.plain)
                .disabled(markup.attaching)
                .accessibilityIdentifier("chat.browserMarkup.attach")
            }
            .frame(minHeight: 32)
            HStack(spacing: 5) {
                if markup.failure != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
                Text(verbatim: markup.failure ?? BrowserMarkup.guide)
                    .lineLimit(2)
                    .accessibilityIdentifier("chat.browserMarkup.notice")
            }
            .font(.caption)
        }
        .padding(8)
    }
}
