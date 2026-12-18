import Foundation
import HejoCore
import Observation

@MainActor @Observable
final class DeviceActivityModel: PreviewSource {
    static let shared = DeviceActivityModel()
    private(set) var profiles: [String] = []
    private(set) var workspace = "auto"
    private(set) var request: DeviceRequest?
    private(set) var state = DeviceRunState.idle
    private(set) var preview: DevicePreview?
    private(set) var frameData: Data?
    @ObservationIgnored private var viewers = Set<UUID>()
    @ObservationIgnored private var subscription = 0
    @ObservationIgnored private var stream: Task<Void, Never>?
    @ObservationIgnored private var source: (PluginClient, String, String)?
    private(set) var connected = false
    private(set) var notice: String?
    private(set) var revision = 0
    private(set) var folder: URL?
    private(set) var replacesExistingFile = false
    @ObservationIgnored private var policy: (any AccessPolicy)?
    @ObservationIgnored var onDecision: ((DeviceRequest, DeviceDecision) -> Void)?
    @ObservationIgnored var onStop: (() -> Void)?
    @ObservationIgnored var onReset: (() -> Void)?

    func connect(_ store: (any AccessPolicy)?) {
        policy?.endSession()
        policy = store
        folder = nil
        profiles = store?.profiles ?? []
        connected = store != nil
        workspace = "auto"
        notice = nil
        clear()
    }

    func setEnabled(_ enabled: Bool, profile: String) {
        guard let policy else { return }
        policy.setEnabled(enabled, profile: profile)
        profiles = policy.profiles
        notice = policy.enabled(profile) == enabled ? nil : "접근 설정을 저장하지 못했어요."
        reset()
    }

    func setWorkspace(_ value: String) {
        guard ["auto", "isolated", "desktop"].contains(value) else { return }
        workspace = value
        reset()
    }

    func revoke(_ profile: String) {
        policy?.revoke(profile)
        profiles = policy?.profiles ?? []
        reset()
    }

    func grantCount(_ profile: String) -> Int {
        _ = revision
        return (policy as? DeviceAccessPolicy)?.grantCount(profile) ?? 0
    }

    private func reset() {
        if (policy as? DeviceAccessPolicy)?.failed == true {
            notice = "키체인 변경 실패로 접근을 차단했어요. 재시작 전에 저장된 허락을 확인하세요."
        }
        revision += 1
        policy?.endSession()
        onReset?()
    }

    func selectFolder(_ url: URL) {
        for profile in profiles { policy?.revoke(profile) }
        folder = url.resolvingSymlinksInPath()
        reset()
    }

    func report(_ message: String) { notice = message }

    func present(_ item: DeviceRequest, replaces: Bool = false) {
        endPreview()
        preview = nil
        replacesExistingFile = replaces
        request = item
        state = .pending
        notice = nil
    }

    func decide(_ decision: DeviceDecision) {
        guard let request, state == .pending else { return }
        onDecision?(request, decision)
        revision += 1
    }

    func running(_ item: DeviceRequest) {
        if request?.id != item.id { endPreview() }
        request = item
        state = .running
        preview = DevicePreview(request: item, text: item.payload["path"] ?? item.payload["name"] ?? item.payload["app"] ?? "")
    }

    func stop() {
        guard state != .idle else { return }
        endPreview()
        state = .stopping
        preview = nil
        onStop?()
    }

    func clear() {
        endPreview()
        request = nil
        preview = nil
        state = .idle
    }

    // Only the coordinator can attach a session confirmed by an authenticated poll.
    func attachPreview(client: PluginClient, channel: String, id: String) {
        guard state == .running, request?.location == "isolated", request?.id == id else { return }
        if source?.1 != channel || source?.2 != id {
            stopFrames()
            source = (client, channel, id)
        }
        startFrames()
    }

    func setViewing(_ viewer: UUID, visible: Bool) {
        if visible {
            viewers.insert(viewer)
            startFrames()
        } else {
            viewers.remove(viewer)
            if viewers.isEmpty { stopFrames() }
        }
    }

    private func startFrames() {
        guard !viewers.isEmpty, stream == nil, let (client, channel, id) = source else { return }
        subscription += 1
        let ticket = subscription
        stream = Task { [weak self] in
            var last = 0
            while !Task.isCancelled {
                let frame = try? await client.deviceFrame(channel: channel, id: id, subscription: ticket)
                guard !Task.isCancelled, let self, self.subscription == ticket,
                      self.request?.id == id, self.state == .running else { return }
                if let frame, frame.sequence > last {
                    last = frame.sequence
                    self.frameData = frame.jpeg
                } else {
                    self.frameData = nil
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func stopFrames() {
        frameData = nil
        guard let stream, let (client, channel, id) = source else { return }
        stream.cancel()
        self.stream = nil
        let ticket = subscription
        subscription += 1
        Task { _ = try? await client.unsubscribeDevice(channel: channel, id: id, subscription: ticket) }
    }

    private func endPreview() {
        stopFrames()
        viewers.removeAll()
        source = nil
    }
}
