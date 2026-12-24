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
/// - 실패 중 서버가 "없음·사진 아님"이라고 답했거나 풀 수 없는 사진은 그대로 기억해 다시 묻지 않는다.
///   그 밖의 실패(시간 초과·연결 끊김 등)는 잠시 실패로 보이고, 그 사진이 다시 보이거나 눌리면 다시 읽는다.
/// - 개수 상한(`capacity`)과 그림 바이트 합 상한(`byteBudget`)을 넘으면 가장 오래 안 쓴 것부터 버린다.
///   버린 사진이 화면에 있으면 `loadID`가 바뀌어 다시 읽는다.
/// - 연결이 바뀌거나 끊기면 모두 버리고, 그 전에 시작한 읽기의 결과도 버린다.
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

    /// 화면의 `.task(id:)` 값. 연결이 바뀌거나, 그 사진이 버려지거나, 다시 읽기를 청하면 달라져 다시 읽는다.
    struct LoadID: Hashable {
        let generation: Int
        let key: Key
        let present: Bool
        let attempt: Int
    }

    /// 받아들이는 사진 바이트 상한(계약의 첨부 상한 16 MiB).
    nonisolated static let maxBytes = ContractConstants.attachmentMaxBytes
    /// 풀기 전에 보는 원본 한 변 상한(이보다 크면 풀지 않는다). 풀 때 잠깐 쓰는 메모리를 이 안으로 묶는다.
    nonisolated static let maxSourcePixels = 8192
    /// 간직하는 그림의 긴 변(화소).
    nonisolated static let maxPixelSide = 1280
    /// 기본 개수 상한.
    nonisolated static let defaultCapacity = 64
    /// 기본 그림 바이트 합 상한(풀어 둔 화소 × 4바이트 기준, 64 MiB).
    nonisolated static let defaultByteBudget = 64 * 1024 * 1024

    let capacity: Int
    let byteBudget: Int

    /// 연결이 바뀔 때마다 올라간다. 그 전에 시작한 읽기의 결과는 버린다.
    private(set) var generation = 0
    /// 크게 보는 중인 사진(없으면 `nil`). 팝오버가 이 값에 묶인다.
    private(set) var enlarged: Key?
    private var results: [Key: State] = [:]
    /// 다시 읽기를 청한 횟수(잠시 실패한 사진만).
    private var attempts: [Key: Int] = [:]

    /// 마지막으로 보인 타일의 높이. 사진을 버리거나 행을 새로 만들어도 같은 자리를 지키게 한다.
    @ObservationIgnored var tileHeights: [Key: CGFloat] = [:]
    @ObservationIgnored private var source: (any AttachmentPhotoSource)?
    /// 쓴 차례(가장 오래 안 쓴 것이 앞).
    @ObservationIgnored private var order: [Key] = []
    @ObservationIgnored private var costs: [Key: Int] = [:]
    @ObservationIgnored private var retryable: Set<Key> = []
    @ObservationIgnored private var loading: [Key: Task<Void, Never>] = [:]
    @ObservationIgnored private var deletedTopics = Set<String>()

    init(capacity: Int = AttachmentPhotoStore.defaultCapacity, byteBudget: Int = AttachmentPhotoStore.defaultByteBudget) {
        self.capacity = max(1, capacity)
        self.byteBudget = max(1, byteBudget)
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
        deletedTopics.removeAll()
        results = [:]
        tileHeights = [:]
        attempts = [:]
        order = []
        costs = [:]
        retryable = []
        enlarged = nil
    }

    /// 주제가 삭제되면 해당 주제의 사진과 진행 중인 읽기만 버린다.
    func remove(topicID: String) {
        deletedTopics.insert(topicID)
        for key in loading.keys where key.topicID == topicID {
            loading.removeValue(forKey: key)?.cancel()
        }
        for key in order where key.topicID == topicID {
            results[key] = nil
            costs[key] = nil
            retryable.remove(key)
        }
        order.removeAll { $0.topicID == topicID }
        // 상한 때문에 먼저 버린 사진에도 재시도 횟수가 남아 있을 수 있다.
        attempts = attempts.filter { $0.key.topicID != topicID }
        tileHeights = tileHeights.filter { $0.key.topicID != topicID }
        if enlarged?.topicID == topicID { enlarged = nil }
    }

    // MARK: 화면이 읽는 값

    /// 아직 결과가 없으면 `.loading`.
    func state(for key: Key) -> State { results[key] ?? .loading }

    func image(for key: Key) -> CGImage? {
        if case .loaded(let image)? = results[key] { return image }
        return nil
    }

    func loadID(for key: Key) -> LoadID {
        LoadID(generation: generation, key: key, present: results[key] != nil, attempt: attempts[key] ?? 0)
    }

    /// 기억하고 있는 사진 수(그림과 실패 모두).
    var count: Int { results.count }

    /// 지금 간직한 그림 바이트 합.
    var totalCost: Int { costs.values.reduce(0, +) }

    // MARK: 크게 보기·다시 읽기

    /// 그 사진을 크게 본다. 풀어 둔 그림이 없으면 아무 일도 하지 않는다.
    func enlarge(_ key: Key) {
        guard image(for: key) != nil else { return }
        touch(key)
        enlarged = key
    }

    func dismiss() { enlarged = nil }

    /// 잠시 실패한 사진을 다시 읽게 한다(화면의 `.task(id:)`가 다시 돈다). 다시 묻지 않는 실패면 아무 일도 하지 않는다.
    func retry(_ key: Key) {
        guard retryable.contains(key), loading[key] == nil else { return }
        attempts[key, default: 0] += 1
    }

    // MARK: 읽기

    /// 그 사진을 읽는다. 이미 그림이나 다시 묻지 않는 실패가 있으면 묻지 않고, 같은 사진을 읽는 중이면 그 읽기를 기다린다.
    /// 잠시 실패한 사진은 다시 읽는다.
    func load(_ key: Key) async {
        guard !deletedTopics.contains(key.topicID) else { return }
        if results[key] != nil, !retryable.contains(key) {
            touch(key)
            return
        }
        if let running = loading[key] {
            await running.value
            return
        }
        guard let source else { return }
        let started = generation
        let task = Task { [weak self] in
            let outcome = await Self.fetch(source, key: key)
            self?.finish(key, outcome, generation: started)
        }
        loading[key] = task
        await task.value
    }

    private func finish(_ key: Key, _ outcome: Outcome, generation started: Int) {
        guard started == generation, !Task.isCancelled else { return }
        loading[key] = nil
        switch outcome {
        case .image(let image):
            retryable.remove(key)
            store(key, .loaded(image), cost: image.width * image.height * 4)
        case .gone:
            retryable.remove(key)
            store(key, .failed, cost: 0)
        case .transient:
            retryable.insert(key)
            store(key, .failed, cost: 0)
        }
    }

    private func touch(_ key: Key) {
        guard let index = order.firstIndex(of: key) else { return }
        order.remove(at: index)
        order.append(key)
    }

    private func store(_ key: Key, _ state: State, cost: Int) {
        if results[key] == nil { order.append(key) } else { touch(key) }
        results[key] = state
        costs[key] = cost
        // 방금 넣은 것 하나는 남긴다(상한보다 큰 그림 한 장도 보일 수 있게).
        while order.count > 1, order.count > capacity || totalCost > byteBudget {
            let oldest = order.removeFirst()
            results[oldest] = nil
            costs[oldest] = nil
            retryable.remove(oldest)
            if enlarged == oldest { enlarged = nil }
        }
    }

    enum Outcome {
        case image(CGImage)
        /// 서버가 없음·사진 아님이라고 답했거나 풀 수 없다. 다시 물어도 같다.
        case gone
        /// 시간 초과·연결 끊김 등. 다시 물으면 될 수 있다.
        case transient
    }

    nonisolated private static func fetch(_ source: any AttachmentPhotoSource, key: Key) async -> Outcome {
        let photo: AttachmentImage
        do {
            photo = try await source.attachmentImage(topicID: key.topicID, attachmentID: key.attachmentID)
        } catch {
            return isPermanent(error) ? .gone : .transient
        }
        return decode(photo.data).map(Outcome.image) ?? .gone
    }

    /// 다시 물어도 같은 답이 오는 실패: 없음(404)·사진 아님(400)·응답을 풀 수 없음.
    nonisolated static func isPermanent(_ error: Error) -> Bool {
        switch error as? HejoError {
        case .notFound?, .invalidRequest?, .decoding?: return true
        default: return false
        }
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
