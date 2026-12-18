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
        guard ["auto", "desktop"].contains(value) else { return }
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
        request = item
        state = .running
        preview = DevicePreview(request: item, text: item.payload["path"] ?? item.payload["name"] ?? item.payload["app"] ?? "")
    }

    func stop() {
        guard state != .idle else { return }
        state = .stopping
        preview = nil
        onStop?()
    }

    func clear() {
        request = nil
        preview = nil
        state = .idle
    }
}
