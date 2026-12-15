import CoreGraphics
import Foundation
import HejoCore
import ImageIO
import Observation

/// 직원 사진을 읽어 오는 곳(연결된 서버의 플러그인). 시험은 가짜를 넣는다.
protocol AgentAvatarSource: Sendable {
    func agents() async throws -> [AgentSummary]
    func agentAvatar(profile: String) async throws -> AgentAvatar
}

extension PluginClient: AgentAvatarSource {}

/// 직원 사진의 유일한 출처. `(프로필, avatar_version)`마다 한 번만 읽고, 풀어 줄인 그림을 **메모리에만** 둔다(디스크·UserDefaults에 쓰지 않는다).
/// 판 표시는 `GET /agents` 목록에서 온다(처음 필요할 때 한 번 읽고, 앱이 그 목록을 다시 읽을 때마다 `update`로 바뀐다).
/// 실패·사진 없음도 그 판에 대해 기억해 화면이 그릴 때마다 다시 묻지 않는다. 연결이 바뀌거나 끊기면 모두 버린다.
@MainActor
@Observable
final class AgentAvatarStore {
    struct Key: Hashable, Sendable {
        let profile: String
        let version: String
    }

    /// 화면의 `.task(id:)` 값. 연결이 바뀌거나 판이 바뀌면 달라져 다시 읽는다.
    struct LoadID: Hashable {
        let generation: Int
        let profile: String
        let version: String?
    }

    /// 받아들이는 사진 바이트 상한(계약의 1 MiB).
    nonisolated static let maxBytes = ContractConstants.avatarMaxBytes
    /// 풀기 전에 보는 원본 한 변 상한(이보다 크면 풀지 않는다).
    nonisolated static let maxSourcePixels = 8192
    /// 간직하는 그림 한 변(화소). 가장 큰 아바타를 2배 화면에 그리는 크기다.
    nonisolated static let maxPixelSide = Int((AvatarPalette.largestSize * 2).rounded(.up))

    /// 연결이 바뀔 때마다 올라간다. 그 전에 시작한 읽기의 결과는 버린다.
    private(set) var generation = 0
    private var versions: [String: String] = [:]
    private var pictures: [Key: CGImage] = [:]

    @ObservationIgnored private var source: (any AgentAvatarSource)?
    @ObservationIgnored private var versionsKnown = false
    @ObservationIgnored private var versionsTask: Task<Void, Never>?
    @ObservationIgnored private var loading: [Key: Task<Void, Never>] = [:]
    @ObservationIgnored private var failed: Set<Key> = []

    // MARK: 연결

    /// 새 연결의 서버에서 읽기 시작한다(앞의 것은 모두 버린다).
    func connect(_ source: any AgentAvatarSource) {
        reset()
        self.source = source
    }

    /// 연결이 끊기거나 바뀌었다: 판 표시·그림·실패 기억·진행 중인 읽기를 모두 버린다.
    func reset() {
        generation += 1
        source = nil
        versionsTask?.cancel()
        versionsTask = nil
        for task in loading.values { task.cancel() }
        loading = [:]
        versions = [:]
        versionsKnown = false
        pictures = [:]
        failed = []
    }

    /// 새로 읽은 직원 목록의 판 표시를 반영한다. 판이 바뀐 직원의 예전 그림은 버린다(다음 읽기가 새 그림으로 바꾼다).
    func update(_ agents: [AgentSummary]) {
        var next: [String: String] = [:]
        for agent in agents { if let version = agent.avatarVersion { next[agent.profile] = version } }
        versionsKnown = true
        if next != versions { versions = next }
        let stale = pictures.keys.filter { next[$0.profile] != $0.version }
        for key in stale { pictures[key] = nil }
        failed = failed.filter { next[$0.profile] == $0.version }
    }

    // MARK: 화면이 읽는 값

    /// 그 직원의 지금 판 사진(없거나 아직 못 읽었거나 실패면 `nil`).
    func image(for profile: String) -> CGImage? {
        guard let version = versions[profile] else { return nil }
        return pictures[Key(profile: profile, version: version)]
    }

    func loadID(for profile: String) -> LoadID {
        LoadID(generation: generation, profile: profile, version: versions[profile])
    }

    // MARK: 읽기

    /// 그 직원의 지금 판 사진을 읽는다. 같은 판을 이미 읽는 중이면 그 읽기를 기다리고, 이미 있거나 실패를 기억하면 묻지 않는다.
    func load(_ profile: String) async {
        let started = generation
        if !versionsKnown { await loadVersions() }
        guard started == generation, let source, let version = versions[profile] else { return }
        let key = Key(profile: profile, version: version)
        if pictures[key] != nil || failed.contains(key) { return }
        if let running = loading[key] {
            await running.value
            return
        }
        let task = Task { [weak self] in
            let image = await Self.fetch(source, profile: profile)
            self?.finish(key, image, generation: started)
        }
        loading[key] = task
        await task.value
    }

    private func loadVersions() async {
        if let running = versionsTask {
            await running.value
            return
        }
        guard let source else { return }
        let started = generation
        let task = Task { [weak self] in
            let agents = try? await source.agents()
            guard let self, started == self.generation else { return }
            self.versionsTask = nil
            if let agents { self.update(agents) } else { self.versionsKnown = true }
        }
        versionsTask = task
        await task.value
    }

    private func finish(_ key: Key, _ image: CGImage?, generation started: Int) {
        guard started == generation else { return }
        loading[key] = nil
        guard versions[key.profile] == key.version else { return }
        if let image { pictures[key] = image } else { failed.insert(key) }
    }

    nonisolated private static func fetch(_ source: any AgentAvatarSource, profile: String) async -> CGImage? {
        guard case .png(let data)? = try? await source.agentAvatar(profile: profile) else { return nil }
        return decode(data)
    }

    // MARK: 풀기

    /// PNG 바이트를 풀어 한 변 `maxPixelSide` 이하로 줄인다. 1 MiB를 넘거나, PNG가 아니거나, 원본이 너무 크거나, 풀리지 않으면 `nil`.
    nonisolated static func decode(_ data: Data) -> CGImage? {
        guard !data.isEmpty, data.count <= maxBytes else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let image = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(image) > 0,
              (CGImageSourceGetType(image) as String?) == "public.png",
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, sourceOptions) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxSourcePixels, height <= maxSourcePixels
        else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSide,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(image, 0, thumbnailOptions)
    }
}
