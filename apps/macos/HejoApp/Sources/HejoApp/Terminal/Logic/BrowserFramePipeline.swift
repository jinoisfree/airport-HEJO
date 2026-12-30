import CoreGraphics
import Foundation
import ImageIO

/// AI 포인터 표시 한 건. 좌표는 보이는 그림 기준 0 이상 1 미만 비율.
/// 좌표는 표시에만 쓰고 디스크·로그에 남기지 않는다.
struct BrowserPointerMark: Equatable, Sendable {
    enum Kind: Sendable { case move, click }
    let kind: Kind
    let x: Double
    let y: Double
}

/// 파이프라인의 그림을 받아 그리는 대상(레이어 뷰). 파이프라인은 약한 참조로만 들고 있다.
@MainActor
protocol BrowserFrameSink: AnyObject {
    func present(_ image: CGImage)
    func setPointer(_ mark: BrowserPointerMark?)
    func clear()
}

/// 원격 화면 그림의 수신 → 백그라운드 직렬 디코딩 → 표시 대상 교체(계획 5.6).
/// 그림은 SwiftUI 관측 밖에 둔다(`@Observable`을 쓰지 않는다). 그림 유무·크기가 바뀔 때만 콜백으로 알린다.
/// 디코딩 대기는 한 칸이고 순번이 뒤진 결과는 버린다. 새 그림이 준비될 때까지 이전 그림을 유지한다.
@MainActor
final class BrowserFramePipeline {
    /// 측정용 기록(메모리만). 시간은 나노초.
    struct Stats: Equatable, Sendable {
        var submitted = 0
        var decoded = 0
        var decodeFailed = 0
        var displayed = 0
        /// 대기 칸에서 덮어써졌거나, 받는 순간·디코딩 뒤에 이미 더 최신 그림이 있어 버린 수.
        var droppedStale = 0
        /// 대기 칸에 동시에 있었던 최대 장수(한 칸 원칙이면 1 이하).
        var maxPending = 0
        var decodeNanosTotal: UInt64 = 0
        var decodeNanosMax: UInt64 = 0
        /// submit 시각부터 표시 대상 교체가 끝난 시각까지.
        var latencyNanosTotal: UInt64 = 0
        var latencyNanosMax: UInt64 = 0
    }

    private struct Pending {
        let data: Data
        let seq: Int
        let receivedAt: UInt64
    }

    /// 디코딩 결과를 메인으로 넘기는 상자. CGImage는 만든 뒤 바뀌지 않는다.
    private struct Decoded: @unchecked Sendable {
        let image: CGImage?
        let nanos: UInt64
    }

    private struct WeakSink {
        weak var sink: (any BrowserFrameSink)?
    }

    private let decode: @Sendable (Data) -> CGImage?
    private let clock: @Sendable () -> UInt64
    private var pending: Pending?
    private var decodeTask: Task<Void, Never>?
    /// reset마다 올린다. 이전 세대의 디코딩 결과는 버린다.
    private var generation = 0
    private var displayedSeq: Int?
    private var sinks: [WeakSink] = []
    private(set) var image: CGImage?
    private(set) var pointer: BrowserPointerMark?
    private(set) var stats = Stats()

    /// 그림이 없다가 처음 생겼을 때만 부른다.
    var onFirstImage: (@MainActor () -> Void)?
    /// 그림 크기(그림 없음 포함)가 바뀔 때만 부른다. 같은 크기의 연속 프레임에는 부르지 않는다.
    var onImageSizeChange: (@MainActor () -> Void)?

    var imageSize: CGSize? {
        image.map { CGSize(width: $0.width, height: $0.height) }
    }

    init(decode: @escaping @Sendable (Data) -> CGImage? = BrowserFramePipeline.decodeImage,
         clock: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.decode = decode
        self.clock = clock
    }

    deinit {
        decodeTask?.cancel()
    }

    // MARK: 표시 대상

    /// 표시 대상을 등록하고 현재 그림·포인터를 바로 그린다. 그림이 없으면 대상을 건드리지 않는다.
    /// 클릭은 다시 재생하지 않고 위치만 보인다.
    func addSink(_ sink: any BrowserFrameSink) {
        sinks.removeAll { $0.sink == nil || $0.sink === sink }
        sinks.append(WeakSink(sink: sink))
        if let image { sink.present(image) }
        sink.setPointer(pointer.map { BrowserPointerMark(kind: .move, x: $0.x, y: $0.y) })
    }

    func removeSink(_ sink: any BrowserFrameSink) {
        sinks.removeAll { $0.sink == nil || $0.sink === sink }
    }

    var sinkCount: Int {
        sinks.removeAll { $0.sink == nil }
        return sinks.count
    }

    private func eachSink(_ body: (any BrowserFrameSink) -> Void) {
        sinks.removeAll { $0.sink == nil }
        for entry in sinks { if let sink = entry.sink { body(sink) } }
    }

    // MARK: 입력

    /// 최신 한 장만 디코딩 대기에 둔다. seq가 이미 표시된 것보다 작거나 같으면 버린다.
    func submit(_ data: Data, seq: Int) {
        let now = clock()
        stats.submitted += 1
        if let displayedSeq, seq <= displayedSeq {
            stats.droppedStale += 1
            return
        }
        if let old = pending {
            if seq <= old.seq {
                stats.droppedStale += 1
                return
            }
            // 대기 칸은 한 칸이다. 아직 디코딩하지 않은 그림은 새 그림으로 덮어쓴다.
            stats.droppedStale += 1
        }
        pending = Pending(data: data, seq: seq, receivedAt: now)
        stats.maxPending = max(stats.maxPending, 1)
        pump()
    }

    /// 이미 디코딩된 그림을 바로 표시한다(도움 화면의 기존 디코딩 결과 재사용용).
    func show(_ image: CGImage, seq: Int) {
        if let displayedSeq, seq <= displayedSeq {
            stats.droppedStale += 1
            return
        }
        if let old = pending, old.seq <= seq {
            pending = nil
            stats.droppedStale += 1
        }
        display(image, seq: seq, receivedAt: clock())
    }

    /// nil이면 커서와 진행 중인 클릭 표시를 즉시 숨긴다.
    func setPointer(_ mark: BrowserPointerMark?) {
        pointer = mark
        eachSink { $0.setPointer(mark) }
    }

    /// 스트림 종료·권한 변경. 대기 중인 그림과 진행 중인 디코딩 결과, 포인터는 버린다.
    /// keepImage면 마지막 그림을 유지하고, 아니면 표시 대상을 비운다. 다음 스트림은 순번을 새로 시작할 수 있다.
    func reset(keepImage: Bool) {
        generation &+= 1
        pending = nil
        decodeTask?.cancel()
        decodeTask = nil
        displayedSeq = nil
        setPointer(nil)
        guard !keepImage, image != nil else { return }
        image = nil
        eachSink { $0.clear() }
        onImageSizeChange?()
    }

    // MARK: 디코딩

    /// 진행 중인 디코딩이 없을 때만 대기 칸의 그림 한 장을 꺼내 메인 밖에서 푼다(직렬 실행).
    private func pump() {
        guard decodeTask == nil, let job = pending else { return }
        pending = nil
        let decode = self.decode
        let clock = self.clock
        let generation = self.generation
        decodeTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Decoded in
                let start = clock()
                let image = decode(job.data)
                let end = clock()
                return Decoded(image: image, nanos: end >= start ? end - start : 0)
            }.value
            self?.finish(result, job: job, generation: generation)
        }
    }

    private func finish(_ result: Decoded, job: Pending, generation: Int) {
        guard generation == self.generation else { return }
        decodeTask = nil
        if let image = result.image {
            stats.decoded += 1
            stats.decodeNanosTotal += result.nanos
            stats.decodeNanosMax = max(stats.decodeNanosMax, result.nanos)
            if let displayedSeq, job.seq <= displayedSeq {
                stats.droppedStale += 1
            } else {
                display(image, seq: job.seq, receivedAt: job.receivedAt)
            }
        } else {
            // 불량 데이터는 버리고 이전 그림을 그대로 둔다.
            stats.decodeFailed += 1
        }
        pump()
    }

    private func display(_ newImage: CGImage, seq: Int, receivedAt: UInt64) {
        let oldSize = imageSize
        let wasEmpty = image == nil
        image = newImage
        displayedSeq = seq
        eachSink { $0.present(newImage) }
        let now = clock()
        let latency = now >= receivedAt ? now - receivedAt : 0
        stats.displayed += 1
        stats.latencyNanosTotal += latency
        stats.latencyNanosMax = max(stats.latencyNanosMax, latency)
        if wasEmpty { onFirstImage?() }
        if oldSize != imageSize { onImageSizeChange?() }
    }

    /// 가로·세로 각 상한(픽셀).
    nonisolated static let maxPixelSide = 8192

    /// 원본 크기 그대로 푼다(축소본을 만들지 않는다). 그림 1장, 가로·세로 각 8192 이하만 받는다.
    nonisolated static func decodeImage(_ data: Data) -> CGImage? {
        decodeImage(data, limit: maxPixelSide)
    }

    nonisolated static func decodeImage(_ data: Data, limit: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0, width <= limit, height <= limit else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary),
              image.width <= limit, image.height <= limit else { return nil }
        return image
    }
}
