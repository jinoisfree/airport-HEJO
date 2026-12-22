import AppKit
import ImageIO
import QuartzCore
import Testing
import UniformTypeIdentifiers
@testable import HejoApp

/// 시험용 표시 대상. 받은 호출 순서를 기록한다.
@MainActor
private final class RecordingSink: BrowserFrameSink {
    enum Call: Equatable { case present(Int, Int), pointer(BrowserPointerMark?), clear }
    var calls: [Call] = []
    var current: CGImage?
    var presentCount: Int { calls.filter { if case .present = $0 { true } else { false } }.count }
    var clearCount: Int { calls.filter { $0 == .clear }.count }

    func present(_ image: CGImage) {
        current = image
        calls.append(.present(image.width, image.height))
    }
    func setPointer(_ mark: BrowserPointerMark?) { calls.append(.pointer(mark)) }
    func clear() {
        current = nil
        calls.append(.clear)
    }
}

@MainActor
@Suite("원격 화면 레이어 파이프라인")
struct BrowserFrameLayerTests {
    // MARK: 그림 만들기

    /// 크기와 내용 번호가 다른 그림을 만든다. 번호마다 줄무늬 위치가 달라 내용이 서로 다르다.
    private func encoded(width: Int = 8, height: Int = 6, index: Int = 0,
                         type: UTType = .jpeg) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: Double(index % 7) / 7, green: 0.8, blue: Double(index % 5) / 5, alpha: 1))
        let band = max(1, width / 16)
        for step in 0..<8 {
            let x = (index * 7 + step * band * 2) % max(1, width)
            context.fill(CGRect(x: x, y: 0, width: band, height: height))
        }
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// 파이프라인이 대기 칸과 진행 중인 디코딩을 모두 비울 때까지 기다린다.
    private func settle(_ pipeline: BrowserFramePipeline, until done: @MainActor () -> Bool) async {
        for _ in 0..<2000 where !done() {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private func idle(_ pipeline: BrowserFramePipeline) -> Bool {
        let stats = pipeline.stats
        return stats.decoded + stats.decodeFailed + stats.droppedStale >= stats.submitted
    }

    // MARK: 파이프라인

    @Test("submit한 그림은 표시되고 순번이 뒤진 그림은 버린다")
    func submitAndStaleOrder() async throws {
        let pipeline = BrowserFramePipeline()
        let sink = RecordingSink()
        pipeline.addSink(sink)
        pipeline.submit(try encoded(width: 8, height: 6), seq: 5)
        await settle(pipeline) { pipeline.image != nil }
        #expect(pipeline.imageSize == CGSize(width: 8, height: 6))
        #expect(sink.current?.width == 8)

        pipeline.submit(try encoded(width: 4, height: 4), seq: 5)
        pipeline.submit(try encoded(width: 4, height: 4), seq: 3)
        #expect(pipeline.stats.droppedStale == 2)
        try await Task.sleep(for: .milliseconds(30))
        #expect(pipeline.imageSize == CGSize(width: 8, height: 6))
        #expect(pipeline.stats.decoded == 1)

        // 이미 디코딩된 그림을 그대로 보여 줄 수도 있다. 순번 규칙은 같다.
        let direct = try #require(BrowserFramePipeline.decodeImage(try encoded(width: 3, height: 2)))
        pipeline.show(direct, seq: 4)
        #expect(pipeline.imageSize == CGSize(width: 8, height: 6))
        pipeline.show(direct, seq: 6)
        #expect(pipeline.imageSize == CGSize(width: 3, height: 2))
        #expect(sink.current === direct)
    }

    @Test("빠른 120장은 대기 칸에 쌓이지 않고 마지막 순번이 표시된다")
    func burstKeepsOnlyLatest() async throws {
        let pipeline = BrowserFramePipeline()
        let frames = try (0..<120).map { try encoded(width: 64, height: 48, index: $0) }
        for (seq, data) in frames.enumerated() { pipeline.submit(data, seq: seq + 1) }
        await settle(pipeline) { idle(pipeline) && pipeline.stats.displayed > 0 }
        let stats = pipeline.stats
        #expect(stats.submitted == 120)
        #expect(stats.maxPending <= 1)
        // 메인에서 한꺼번에 넣었으므로 디코딩은 첫 장과 마지막 대기 한 장뿐이다.
        #expect(stats.decoded <= 2)
        #expect(stats.decoded + stats.droppedStale == 120)
        #expect(stats.displayed == stats.decoded)
        // 마지막 순번(120)이 표시됐다: 더 높은 순번이 없으니 120 이하는 모두 버려진다.
        pipeline.submit(frames[0], seq: 120)
        #expect(pipeline.stats.droppedStale == stats.droppedStale + 1)
        pipeline.submit(frames[0], seq: 121)
        await settle(pipeline) { pipeline.stats.displayed == stats.displayed + 1 }
        #expect(pipeline.stats.displayed == stats.displayed + 1)
    }

    @Test("AC-03a: 첫 그림 뒤 120장 연속 동안 표시 대상이 한 번도 비지 않는다")
    func noBlankDuringStream() async throws {
        let pipeline = BrowserFramePipeline()
        let sink = RecordingSink()
        pipeline.addSink(sink)
        pipeline.submit(try encoded(width: 32, height: 24, index: 0), seq: 0)
        await settle(pipeline) { pipeline.image != nil }
        let firstCalls = sink.calls.count
        var nilObserved = 0
        for seq in 1...120 {
            pipeline.submit(try encoded(width: 32, height: 24, index: seq), seq: seq)
            if pipeline.image == nil || sink.current == nil { nilObserved += 1 }
            // 일부는 디코딩이 끝나도록 사이사이 양보한다.
            if seq % 3 == 0 { try await Task.sleep(for: .milliseconds(1)) }
            if pipeline.image == nil || sink.current == nil { nilObserved += 1 }
        }
        await settle(pipeline) { idle(pipeline) }
        let streamCalls = sink.calls[firstCalls...]
        #expect(nilObserved == 0)
        #expect(sink.clearCount == 0)
        #expect(streamCalls.allSatisfy { if case .present = $0 { true } else { false } })
        #expect(sink.presentCount >= 2)
        #expect(pipeline.stats.displayed == sink.presentCount)
    }

    @Test("reset: 그림 유지는 포인터만 지우고, 그림 버림은 표시 대상을 비운다")
    func resetKeepsOrClears() async throws {
        let pipeline = BrowserFramePipeline()
        let sink = RecordingSink()
        pipeline.addSink(sink)
        pipeline.submit(try encoded(), seq: 1)
        await settle(pipeline) { pipeline.image != nil }
        pipeline.setPointer(BrowserPointerMark(kind: .move, x: 0.5, y: 0.5))
        pipeline.submit(try encoded(index: 2), seq: 2)
        pipeline.reset(keepImage: true)
        #expect(pipeline.image != nil)
        #expect(pipeline.pointer == nil)
        #expect(sink.calls.last == .pointer(nil))
        #expect(sink.clearCount == 0)
        // 대기 중이던 seq 2는 버려졌고 다음 스트림은 순번을 처음부터 쓸 수 있다.
        try await Task.sleep(for: .milliseconds(30))
        #expect(pipeline.stats.displayed == 1)
        pipeline.submit(try encoded(width: 5, height: 5), seq: 0)
        await settle(pipeline) { pipeline.imageSize == CGSize(width: 5, height: 5) }
        #expect(pipeline.imageSize == CGSize(width: 5, height: 5))

        var sizeChanges = 0
        pipeline.onImageSizeChange = { sizeChanges += 1 }
        pipeline.reset(keepImage: false)
        #expect(pipeline.image == nil)
        #expect(sink.calls.last == .clear)
        #expect(sink.current == nil)
        #expect(sizeChanges == 1)
    }

    @Test("불량 데이터는 버리고 이전 그림을 유지한다")
    func badDataKeepsImage() async throws {
        let pipeline = BrowserFramePipeline()
        let sink = RecordingSink()
        pipeline.addSink(sink)
        pipeline.submit(try encoded(), seq: 1)
        await settle(pipeline) { pipeline.image != nil }
        let before = pipeline.image
        for (offset, bad) in [Data(), Data([0xff, 0xd8, 0xff, 0xd9]), Data("not an image".utf8)].enumerated() {
            pipeline.submit(bad, seq: offset + 2)
        }
        await settle(pipeline) { idle(pipeline) }
        #expect(pipeline.stats.decodeFailed >= 1)
        #expect(pipeline.image === before)
        #expect(sink.current === before)
        #expect(sink.clearCount == 0)
    }

    @Test("크기 상한을 넘는 그림과 여러 장 그림은 풀지 않는다")
    func decodeLimits() throws {
        #expect(BrowserFramePipeline.decodeImage(try encoded(width: 8193, height: 1, type: .png)) == nil)
        let ok = try #require(BrowserFramePipeline.decodeImage(try encoded(width: 1700, height: 10, type: .png)))
        // 축소본을 만들지 않는다.
        #expect(ok.width == 1700)
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.tiff.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(destination, ok, nil)
        CGImageDestinationAddImage(destination, ok, nil)
        #expect(CGImageDestinationFinalize(destination))
        #expect(BrowserFramePipeline.decodeImage(output as Data) == nil)
    }

    @Test("크기 변경 콜백은 같은 크기 120장에 한 번만 불린다")
    func sizeCallbackOnce() async throws {
        let pipeline = BrowserFramePipeline()
        var first = 0, sizes = 0
        pipeline.onFirstImage = { first += 1 }
        pipeline.onImageSizeChange = { sizes += 1 }
        for seq in 1...120 {
            pipeline.submit(try encoded(width: 16, height: 9, index: seq), seq: seq)
            if seq % 2 == 0 { try await Task.sleep(for: .milliseconds(1)) }
        }
        await settle(pipeline) { idle(pipeline) }
        #expect(pipeline.stats.displayed >= 2)
        #expect(first == 1)
        #expect(sizes == 1)
        pipeline.submit(try encoded(width: 9, height: 16), seq: 200)
        await settle(pipeline) { pipeline.imageSize == CGSize(width: 9, height: 16) }
        #expect(sizes == 2)
        #expect(first == 1)
    }

    @Test("여러 표시 대상은 약한 참조로 등록되고 등록 즉시 현재 그림을 받는다")
    func multipleSinks() async throws {
        let pipeline = BrowserFramePipeline()
        pipeline.submit(try encoded(), seq: 1)
        await settle(pipeline) { pipeline.image != nil }
        let small = RecordingSink()
        pipeline.addSink(small)
        #expect(small.calls.first == .present(8, 6))
        pipeline.setPointer(BrowserPointerMark(kind: .click, x: 0.25, y: 0.5))
        do {
            let large = RecordingSink()
            pipeline.addSink(large)
            // 클릭은 다시 재생하지 않고 위치만 보인다.
            #expect(large.calls == [.present(8, 6), .pointer(BrowserPointerMark(kind: .move, x: 0.25, y: 0.5))])
            #expect(pipeline.sinkCount == 2)
        }
        #expect(pipeline.sinkCount == 1)
        pipeline.removeSink(small)
        #expect(pipeline.sinkCount == 0)
    }

    // MARK: 좌표 변환

    @Test("비율 좌표는 보이는 그림 사각형 기준 점이 된다", arguments: [
        CGSize(width: 400, height: 100), CGSize(width: 100, height: 400), CGSize(width: 160, height: 90)
    ])
    func pointConversion(_ container: CGSize) {
        let image = CGSize(width: 1280, height: 720)
        let bounds = CGRect(origin: .zero, size: container)
        let rect = SecureScreenLayout.fitted(image, in: container)
        for (x, y) in [(0.0, 0.0), (0.5, 0.5), (0.999, 0.999)] {
            let point = BrowserFrameNSView.point(for: BrowserPointerMark(kind: .move, x: x, y: y),
                                                 imageSize: image, in: bounds)
            let expected = CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
            #expect(point != nil)
            #expect(abs((point?.x ?? -99) - expected.x) <= 0.5)
            #expect(abs((point?.y ?? -99) - expected.y) <= 0.5)
            // 기존 입력 쪽 변환과 왕복이 맞는다.
            if let point, let back = SecureScreenLayout.normalized(point, in: rect) {
                #expect(abs(back.x - x) < 0.001 && abs(back.y - y) < 0.001)
            } else {
                Issue.record("입력 변환 왕복 실패")
            }
        }
        // 가로로 긴 곳은 좌우 여백, 세로로 긴 곳은 위아래 여백이 생긴다.
        let origin = BrowserFrameNSView.point(for: BrowserPointerMark(kind: .move, x: 0, y: 0), imageSize: image, in: bounds)
        if container.width / container.height > 16.0 / 9 {
            #expect((origin?.x ?? 0) > 0 && abs(origin?.y ?? 1) < 0.001)
        } else if container.width / container.height < 16.0 / 9 {
            #expect((origin?.y ?? 0) > 0 && abs(origin?.x ?? 1) < 0.001)
        }
        #expect(BrowserFrameNSView.point(for: BrowserPointerMark(kind: .move, x: 0.5, y: 0.5),
                                         imageSize: nil, in: bounds) == nil)
        #expect(BrowserFrameNSView.point(for: BrowserPointerMark(kind: .move, x: 1, y: 0.5),
                                         imageSize: image, in: bounds) == nil)
    }

    // MARK: 실제 NSView

    @Test("레이어 뷰는 그림을 레이어에 넣고 포인터를 배치·제거한다")
    func nsViewLayers() async throws {
        let view = BrowserFrameNSView(frame: CGRect(x: 0, y: 0, width: 400, height: 100))
        #expect(view.layer != nil)
        #expect(view.hitTest(CGPoint(x: 10, y: 10)) == nil)
        let pipeline = BrowserFramePipeline()
        view.attach(pipeline)
        #expect(pipeline.sinkCount == 1)
        let image = try #require(BrowserFramePipeline.decodeImage(try encoded(width: 160, height: 90)))
        pipeline.show(image, seq: 1)
        #expect(view.imageLayer.contents != nil)
        #expect(view.imageLayer.contentsGravity == .resizeAspect)
        #expect(view.imageLayer.frame == view.bounds)

        let mark = BrowserPointerMark(kind: .move, x: 0.5, y: 0.25)
        pipeline.setPointer(mark)
        let cursor = try #require(view.cursorLayer)
        let expected = try #require(BrowserFrameNSView.point(for: mark, imageSize: CGSize(width: 160, height: 90), in: view.bounds))
        #expect(cursor.position == expected)
        #expect(cursor.superlayer === view.overlayLayer)
        #expect(!cursor.isHidden)

        // 크기가 바뀌면 마지막 비율 좌표로 다시 놓는다.
        view.setFrameSize(CGSize(width: 100, height: 400))
        let moved = try #require(BrowserFrameNSView.point(for: mark, imageSize: CGSize(width: 160, height: 90), in: view.bounds))
        #expect(view.cursorLayer?.position == moved)
        #expect(view.imageLayer.frame == view.bounds)
        #expect(moved != expected)

        // 클릭은 원을 잠깐 그리고 0.3초 뒤 지운다.
        pipeline.setPointer(BrowserPointerMark(kind: .click, x: 0.1, y: 0.1))
        #expect(view.clickLayers.count == 1)
        #expect(view.clickLayers.first?.animation(forKey: "click") != nil)
        // 정리는 0.3초 뒤 메인 작업에서 한다. 다른 시험이 메인 스레드를 오래 점유해도 되도록 양보 횟수로 기다린다.
        var waits = 0
        while !view.clickLayers.isEmpty, waits < 400 {
            try await Task.sleep(for: .milliseconds(20))
            waits += 1
        }
        #expect(view.clickLayers.isEmpty)
        #expect(view.cursorLayer != nil)

        // 권한을 가져오면 커서와 진행 중 원을 즉시 지운다.
        pipeline.setPointer(BrowserPointerMark(kind: .click, x: 0.2, y: 0.2))
        pipeline.setPointer(nil)
        #expect(view.cursorLayer == nil)
        #expect(view.clickLayers.isEmpty)
        #expect(view.overlayLayer.sublayers?.isEmpty ?? true)

        pipeline.reset(keepImage: false)
        #expect(view.imageLayer.contents == nil)
        view.attach(nil)
        #expect(pipeline.sinkCount == 0)
    }

    @Test("창에 붙은 레이어 뷰는 커서를 그림과 같은 좌상단 원점 좌표에 그린다")
    func renderedOrientation() throws {
        // 위 절반 빨강, 아래 절반 파랑(그림 좌표 기준 위쪽 = 첫 행).
        let context = try #require(CGContext(
            data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 20, width: 40, height: 20))
        let image = try #require(context.makeImage())

        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = BrowserFrameNSView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let pipeline = BrowserFramePipeline()
        view.attach(pipeline)
        pipeline.show(image, seq: 1)
        pipeline.setPointer(BrowserPointerMark(kind: .move, x: 0.1, y: 0.1))

        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        let render = try #require(NSGraphicsContext(bitmapImageRep: rep))
        let layer = try #require(view.layer)
        render.cgContext.scaleBy(x: CGFloat(rep.pixelsWide) / 200, y: CGFloat(rep.pixelsHigh) / 200)
        layer.render(in: render.cgContext)
        let scale = CGFloat(rep.pixelsWide) / 200
        func raw(_ x: CGFloat, _ y: CGFloat) -> NSColor? {
            rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
        }
        // 화면 밖 렌더(render(in:))가 뒤집힌 문맥 규칙을 따르는지는 환경마다 다를 수 있다.
        // 그래서 절대 방향 대신 "그림의 위쪽(빨강)이 있는 쪽"을 기준으로 커서가 같은 좌표계에 놓였는지 본다.
        let topRaw = try #require(raw(100, 10))
        let mirrored = topRaw.blueComponent > 0.8
        print("[BrowserFrameLayerTests] 뷰 레이어 geometryFlipped=\(layer.isGeometryFlipped) 렌더 상하 반전=\(mirrored)")
        /// 그림 기준 좌표(좌상단 원점)의 색.
        func color(_ x: CGFloat, _ y: CGFloat) -> NSColor? { raw(x, mirrored ? 200 - y : y) }
        let top = try #require(color(100, 10))
        let bottom = try #require(color(100, 190))
        #expect(top.redComponent > 0.8 && top.blueComponent < 0.2)
        #expect(bottom.blueComponent > 0.8 && bottom.redComponent < 0.2)
        // 커서 끝점(20,20)에서 오른쪽 아래 안쪽은 호박색이다.
        let cursor = try #require(color(22, 28))
        #expect(cursor.redComponent > 0.8 && cursor.greenComponent > 0.5 && cursor.blueComponent < 0.3)
        // 끝점 위쪽은 커서가 아니다(빨강 그림).
        let above = try #require(color(22, 12))
        #expect(above.redComponent > 0.8 && above.greenComponent < 0.3)
    }

    // MARK: 시간 기록(합격선 없음)

    @Test("시간 기록: 800x600 JPEG 120장 디코딩과 submit→표시")
    func timingRecord() async throws {
        let frames = try (0..<120).map { try encoded(width: 800, height: 600, index: $0) }
        var decodeNanos: [UInt64] = []
        for data in frames {
            let start = DispatchTime.now().uptimeNanoseconds
            let image = BrowserFramePipeline.decodeImage(data)
            decodeNanos.append(DispatchTime.now().uptimeNanoseconds - start)
            #expect(image?.width == 800)
        }
        // 한 장씩 표시를 기다리며 넣어 대기 칸 버림 없이 장마다 수신→표시를 잰다.
        let pipeline = BrowserFramePipeline()
        let view = BrowserFrameNSView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        view.attach(pipeline)
        for (seq, data) in frames.enumerated() {
            pipeline.submit(data, seq: seq)
            await settle(pipeline) { pipeline.stats.displayed == seq + 1 }
        }
        let stats = pipeline.stats
        #expect(stats.displayed == 120)
        let ms = { (nanos: UInt64) in Double(nanos) / 1_000_000 }
        let direct = decodeNanos.reduce(0, +) / UInt64(decodeNanos.count)
        print(String(format: "[BrowserFrameLayerTests 시간] 디코딩 단독 평균 %.3fms 최대 %.3fms (120장, 800x600 JPEG)",
                     ms(direct), ms(decodeNanos.max() ?? 0)))
        print(String(format: "[BrowserFrameLayerTests 시간] 파이프라인 디코딩 평균 %.3fms 최대 %.3fms, submit→present 평균 %.3fms 최대 %.3fms",
                     ms(stats.decodeNanosTotal / UInt64(max(1, stats.decoded))), ms(stats.decodeNanosMax),
                     ms(stats.latencyNanosTotal / UInt64(max(1, stats.displayed))), ms(stats.latencyNanosMax)))
    }
}
