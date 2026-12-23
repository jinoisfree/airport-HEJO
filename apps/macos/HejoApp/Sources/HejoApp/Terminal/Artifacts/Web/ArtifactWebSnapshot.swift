import AppKit
import WebKit

/// 같은 격리로 웹페이지를 그림으로 찍는다. 한 번에 하나씩, 3초 안에. 찍지 못하면 `nil`.
@MainActor
enum ArtifactWebSnapshot {
    /// 카드 그림이 담는 화면. 시안의 종이 폭과 높이다.
    static let page = CGSize(width: ArtifactPaper.width, height: 640)
    /// 카드 그림의 폭. 메모리를 아끼려고 줄여서 둔다.
    static let thumbnailWidth: CGFloat = 360
    /// `full`이 담는 가장 긴 높이. 이보다 긴 페이지는 여기서 잘리고 아래쪽은 그림에 없다.
    static let maxHeight: CGFloat = 10_000

    /// `drawing`이 만드는 그림의 가장 긴 쪽.
    static let maxDrawingSide: CGFloat = 4_000

    static let queue = ArtifactSnapshotQueue()
    /// 열어 보기와 내보내기의 그림. 카드 그림을 기다리지 않는다.
    static let front = ArtifactSnapshotQueue()

    /// 카드용 작은 그림. `key`(아티팩트 id와 판)로 최대 60장을 메모리에 둔다.
    static func thumbnail(key: String, html: String, limit: Duration = .seconds(3), in queue: ArtifactSnapshotQueue = queue) async -> NSImage? {
        await queue.image(key: key) {
            await capture(html, size: page, limit: limit) { page in
                let configuration = WKSnapshotConfiguration()
                configuration.snapshotWidth = NSNumber(value: Double(thumbnailWidth))
                return await withCheckedContinuation { done in
                    page.webView.takeSnapshot(with: configuration) { image, _ in done.resume(returning: image) }
                }
            }
        }
    }

    /// 저장용: 폭 `width`로 페이지 전체를 찍는다. 높이는 `maxHeight`까지만 담는다(더 길면 잘린다).
    /// 사용자가 기다리는 일이라 카드 그림보다 먼저 찍고, 긴 페이지를 위해 10초까지 기다린다.
    static func full(html: String, width: CGFloat, limit: Duration = .seconds(10), in queue: ArtifactSnapshotQueue = queue) async -> NSImage? {
        guard width >= 1 else { return nil }
        let size = CGSize(width: width, height: (width * 0.75).rounded())
        return await queue.image(key: nil) {
            await capture(html, size: size, limit: limit) { await wholePage($0, size: size) }
        }
    }

    /// 직원이 그린 SVG를 폭 `width`(없으면 원래의 두 배)로 그린다. 그림의 `size`는 원래 크기다. 읽을 수 없거나 오래 걸리면 `nil`.
    static func drawing(_ source: String, key: String? = nil, width: CGFloat? = nil, background: UInt32 = 0xFFFFFF,
                        limit: Duration = .seconds(5), in queue: ArtifactSnapshotQueue = front) async -> NSImage? {
        await queue.image(key: key) {
            guard let drawing = ArtifactDrawing(source) else { return nil }
            let natural = drawing.size
            let scale = min((width ?? natural.width * 2) / natural.width, maxDrawingSide / max(natural.width, natural.height))
            let size = CGSize(width: max(1, (natural.width * scale).rounded()), height: max(1, (natural.height * scale).rounded()))
            let image = await capture(drawing.page(background: background), size: size, limit: limit) { page in
                await withCheckedContinuation { done in
                    page.webView.takeSnapshot(with: nil) { image, _ in done.resume(returning: image) }
                }
            }
            image?.size = natural
            return image
        }
    }

    /// 연결이 바뀌었을 때 비운다. 기다리던 것도 그만둔다.
    static func clear() { queue.clear() }

    /// 보이지 않는 창에서 열고, 그려지기를 잠깐 기다린 뒤 찍는다. 페이지가 멈춰 있으면 `limit`에서 그만둔다.
    static func capture(
        _ html: String, size: CGSize, limit: Duration, shoot: @escaping @MainActor (ArtifactWebPage) async -> NSImage?
    ) async -> NSImage? {
        guard let rules = await ArtifactWebIsolation.rules(), !Task.isCancelled else { return nil }
        let page = ArtifactWebPage(rules: rules, size: size)
        let window = SnapshotWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.contentView?.addSubview(page.webView)
        page.webView.autoresizingMask = [.width, .height]
        defer { page.close() }

        // 멈춘 페이지는 답을 주지 않으므로, 먼저 끝난 쪽(찍음, 시간 초과, 취소)을 받는다.
        let shot = Shot()
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        let work = Task {
            if await page.finishLoading() {
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled { shot.image = await shoot(page) }
            }
            end.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            end.finish()
        }
        page.load(html)
        for await _ in ended {}
        work.cancel()
        timer.cancel()
        withExtendedLifetime(window) {}
        return Task.isCancelled ? nil : shot.image
    }

    @MainActor
    private final class Shot { var image: NSImage? }

    private static func wholePage(_ page: ArtifactWebPage, size: CGSize) async -> NSImage? {
        // 화면에 들어올 때 나타나는 부분을 깨우려고 끝까지 내려갔다 온다. 창을 길게 펼치면 화면 높이를 따르는 부분까지 늘어난다.
        guard let first = await height(of: page) else { return nil }
        let stops = Array(stride(from: size.height, to: first, by: size.height)) + [0]
        let pause = Duration.milliseconds(min(80, 3000 / stops.count))
        for top in stops {
            guard !Task.isCancelled else { return nil }
            page.webView.evaluateJavaScript("scrollTo({ top: \(Int(top)), behavior: 'instant' })", in: nil, in: .defaultClient)
            try? await Task.sleep(for: pause)
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, let height = await height(of: page) else { return nil }

        // 웹 보기의 그림 찍기는 보이는 부분만 그리므로 전체는 PDF로 받아 그림으로 바꾼다.
        let bounds = CGRect(x: 0, y: 0, width: size.width, height: max(1, height))
        let configuration = WKPDFConfiguration()
        configuration.rect = bounds
        let data: Data? = await withCheckedContinuation { done in
            page.webView.createPDF(configuration: configuration) { done.resume(returning: try? $0.get()) }
        }
        guard let data, let pdf = NSPDFImageRep(data: data) else { return nil }
        return bitmap(pdf, size: bounds.size)
    }

    /// 페이지의 스크립트가 바꿔 놓을 수 없는 별도 공간에서 잰다.
    private static func height(of page: ArtifactWebPage) async -> CGFloat? {
        let script = "Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0)"
        let value: Double? = await withCheckedContinuation { done in
            page.webView.evaluateJavaScript(script, in: nil, in: .defaultClient) {
                done.resume(returning: (try? $0.get()) as? Double)
            }
        }
        return value.map { min(CGFloat($0), maxHeight) }
    }

    /// 두 배 선명하게 그린다.
    private static func bitmap(_ source: NSImageRep, size: CGSize) -> NSImage? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        // 그리기 전에 크기를 정해야 두 배 배율이 문맥에 반영된다.
        bitmap.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let whole = CGRect(origin: .zero, size: size)
        NSColor.white.setFill()
        whole.fill()
        source.draw(in: whole)
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }
}

/// 화면에 올리지 않는 창. 보이는 창이라고 답해야 WebKit이 움직임과 `requestAnimationFrame`을 멈추지 않는다.
private final class SnapshotWindow: NSWindow {
    override var isVisible: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 한 번에 하나씩 찍는 줄과 메모리의 그림. 같은 `key`를 함께 기다리면 한 번만 찍는다.
@MainActor
final class ArtifactSnapshotQueue {
    typealias Render = @MainActor () async -> NSImage?

    static let capacity = 60

    private final class Job {
        let key: String?
        let render: Render
        var waiters: [UUID: CheckedContinuation<NSImage?, Never>] = [:]
        var task: Task<Void, Never>?

        init(key: String?, render: @escaping Render) {
            self.key = key
            self.render = render
        }

        func answer(_ image: NSImage?) {
            let all = waiters.values
            waiters = [:]
            all.forEach { $0.resume(returning: image) }
        }
    }

    /// 비운 횟수. 기다리는 사이 달라졌으면 찍지 못한 것이 아니라 그만둔 것이다.
    private(set) var clears = 0
    private var waiting: [Job] = []
    private var running: Job?
    /// 오래 쓰지 않은 것이 앞에 있다.
    private var images: [(key: String, image: NSImage)] = []
    /// 찍지 못한 횟수. 멈추는 페이지를 카드가 보일 때마다 다시 열지 않게 두 번까지만 해 본다.
    private var failures: [String: Int] = [:]

    /// `key`가 없으면 기억하지 않고, 기다리는 것들보다 먼저 찍는다.
    func image(key: String?, render: @escaping Render) async -> NSImage? {
        if let index = images.firstIndex(where: { $0.key == key }) {
            let hit = images.remove(at: index)
            images.append(hit)
            return hit.image
        }
        if let key, failures[key, default: 0] >= 2 { return nil }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                guard !Task.isCancelled else { return waiter.resume(returning: nil) }
                if key != nil, let same = ([running].compactMap { $0 } + waiting).first(where: { $0.key == key && !$0.waiters.isEmpty }) {
                    same.waiters[id] = waiter
                    return
                }
                let job = Job(key: key, render: render)
                job.waiters[id] = waiter
                waiting.insert(job, at: key == nil ? 0 : waiting.count)
                startNext()
            }
        } onCancel: {
            Task { @MainActor in self.leave(id) }
        }
    }

    func clear() {
        clears += 1
        images = []
        failures = [:]
        let dropped = waiting
        waiting = []
        dropped.forEach { $0.answer(nil) }
        running?.task?.cancel()
        running?.answer(nil)
    }

    private func startNext() {
        guard running == nil, !waiting.isEmpty else { return }
        let job = waiting.removeFirst()
        running = job
        job.task = Task {
            let image = await job.render()
            running = nil
            // 기다리는 이가 없으면 그만둔 것이다(취소, 연결 바뀜). 남기지 않는다.
            if let key = job.key, !job.waiters.isEmpty {
                if let image {
                    images.append((key, image))
                    if images.count > Self.capacity { images.removeFirst() }
                } else {
                    failures[key, default: 0] += 1
                }
            }
            job.answer(image)
            startNext()
        }
    }

    /// 기다리던 이가 떠난다. 아무도 남지 않으면 줄에서 빼고, 찍는 중이면 멈춘다.
    private func leave(_ id: UUID) {
        guard let job = ([running].compactMap { $0 } + waiting).first(where: { $0.waiters[id] != nil }) else { return }
        job.waiters.removeValue(forKey: id)?.resume(returning: nil)
        guard job.waiters.isEmpty else { return }
        if job === running { job.task?.cancel() } else { waiting.removeAll { $0 === job } }
    }
}
