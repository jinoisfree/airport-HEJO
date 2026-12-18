import CoreGraphics
import Foundation
import HejoCore
import ImageIO
import Observation

/// 보낸 사진을 읽어 오는 곳(연결된 서버의 플러그인). 시험은 가짜를 넣는다.
protocol AttachmentPhotoSource: Sendable {
    func attachmentImage(topicID: String, attachmentID: String) async throws -> AttachmentImage
}

extension PluginClient: AttachmentPhotoSource {}

/// 말풍선에 그리는 보낸 사진의 유일한 출처. `(주제, 첨부)`마다 한 번만 읽고(진행 중인 같은 읽기는 합친다),
/// 풀어 긴 변 `maxPixelSide` 이하로 줄인 그림만 **메모리에** 둔다. 받은 원본 바이트는 간직하지 않는다.
/// 상한을 넘거나 풀 수 없거나 읽지 못한 사진은 실패로 기억해 화면이 그릴 때마다 다시 묻지 않는다.
/// 개수 상한을 넘으면 먼저 들어온 것부터 버린다. 연결이 바뀌거나 끊기면 모두 버리고, 그 전에 시작한 읽기의 결과도 버린다.
@MainActor
@Observable
final class AttachmentPhotoStore {
    struct Key: Hashable, Sendable {
        let topicID: String
        let attachmentID: String
    }

    enum State: Equatable {
        case loading
        case loaded(CGImage)
        case failed
    }

    /// 화면의 `.task(id:)` 값. 연결이 바뀌면 달라져 다시 읽는다.
    struct LoadID: Hashable {
        let generation: Int
        let key: Key
    }

    /// 받아들이는 사진 바이트 상한(계약의 첨부 상한 16 MiB).
    nonisolated static let maxBytes = ContractConstants.attachmentMaxBytes
    /// 풀기 전에 보는 원본 한 변 상한(이보다 크면 풀지 않는다).
    nonisolated static let maxSourcePixels = 16_384
    /// 간직하는 그림의 긴 변(화소).
    nonisolated static let maxPixelSide = 1280
    /// 기본 개수 상한.
    nonisolated static let defaultCapacity = 64

    let capacity: Int

    /// 연결이 바뀔 때마다 올라간다. 그 전에 시작한 읽기의 결과는 버린다.
    private(set) var generation = 0
    /// 크게 보는 중인 사진(없으면 `nil`). 팝오버가 이 값에 묶인다.
    private(set) var enlarged: Key?
    private var results: [Key: State] = [:]

    @ObservationIgnored private var source: (any AttachmentPhotoSource)?
    /// 결과가 들어온 차례(오래된 것이 앞).
    @ObservationIgnored private var order: [Key] = []
    @ObservationIgnored private var loading: [Key: Task<Void, Never>] = [:]

    init(capacity: Int = AttachmentPhotoStore.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    // MARK: 연결

    /// 새 연결의 서버에서 읽기 시작한다(앞의 것은 모두 버린다).
    func connect(_ source: any AttachmentPhotoSource) {
        reset()
        self.source = source
    }

    /// 연결이 끊기거나 바뀌었다: 그림·실패 기억·진행 중인 읽기·확대 상태를 모두 버린다.
    func reset() {
        generation += 1
        source = nil
        for task in loading.values { task.cancel() }
        loading = [:]
        results = [:]
        order = []
        enlarged = nil
    }

    // MARK: 화면이 읽는 값

    /// 아직 결과가 없으면 `.loading`.
    func state(for key: Key) -> State { results[key] ?? .loading }

    func image(for key: Key) -> CGImage? {
        if case .loaded(let image)? = results[key] { return image }
        return nil
    }

    func loadID(for key: Key) -> LoadID { LoadID(generation: generation, key: key) }

    /// 기억하고 있는 사진 수(그림과 실패 모두).
    var count: Int { results.count }

    // MARK: 크게 보기

    /// 그 사진을 크게 본다. 풀어 둔 그림이 없으면 아무 일도 하지 않는다.
    func enlarge(_ key: Key) {
        guard image(for: key) != nil else { return }
        enlarged = key
    }

    func dismiss() { enlarged = nil }

    // MARK: 읽기

    /// 그 사진을 읽는다. 이미 결과가 있으면 묻지 않고, 같은 사진을 읽는 중이면 그 읽기를 기다린다.
    func load(_ key: Key) async {
        if results[key] != nil { return }
        if let running = loading[key] {
            await running.value
            return
        }
        guard let source else { return }
        let started = generation
        let task = Task { [weak self] in
            let image = await Self.fetch(source, key: key)
            self?.finish(key, image, generation: started)
        }
        loading[key] = task
        await task.value
    }

    private func finish(_ key: Key, _ image: CGImage?, generation started: Int) {
        guard started == generation else { return }
        loading[key] = nil
        store(key, image.map(State.loaded) ?? .failed)
    }

    private func store(_ key: Key, _ state: State) {
        if results[key] == nil { order.append(key) }
        results[key] = state
        while order.count > capacity {
            let oldest = order.removeFirst()
            results[oldest] = nil
            if enlarged == oldest { enlarged = nil }
        }
    }

    nonisolated private static func fetch(_ source: any AttachmentPhotoSource, key: Key) async -> CGImage? {
        guard let photo = try? await source.attachmentImage(topicID: key.topicID, attachmentID: key.attachmentID) else {
            return nil
        }
        return decode(photo.data)
    }

    // MARK: 풀기

    /// 사진 바이트를 풀어 긴 변 `maxPixelSide` 이하로 줄인다. 16 MiB를 넘거나, 원본이 너무 크거나, 풀리지 않으면 `nil`.
    nonisolated static func decode(_ data: Data) -> CGImage? {
        guard !data.isEmpty, data.count <= maxBytes else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let image = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(image) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, sourceOptions) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxSourcePixels, height <= maxSourcePixels
        else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSide,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(image, 0, thumbnailOptions)
    }
}
