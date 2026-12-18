import AppKit
import HejoCore

/// One connection generation per authenticated app. The app never accepts inbound sockets.
@MainActor
final class DeviceCoordinator {
    private let ui: DeviceActivityModel
    private var binding: DeviceBinding?
    private var client: PluginClient?
    private var policy: DeviceAccessPolicy?
    private var channel: String?
    private var watch: Task<Void, Never>?
    private var lease: Task<Void, Never>?
    private var sleeping: NSObjectProtocol?
    private var work: Task<Void, Never>?
    private var executor: (any DeviceExecutor)?
    private var deadline: Task<Void, Never>?
    private var consumed: [String: Double] = [:]
    private var windows = IsolatedGUIWorkspace()
    private var negotiated = false
    private var busyUntil = Date.distantPast
    private var provider: (() -> PluginClient?)?
    private var needsRecovery = true
    private let policyFactory: (String) -> DeviceAccessPolicy

    init(ui: DeviceActivityModel, policyFactory: @escaping (String) -> DeviceAccessPolicy = { DeviceAccessPolicy(server: $0) }) {
        self.policyFactory = policyFactory
        self.ui = ui
        ui.onDecision = { [weak self] in self?.decide($0, $1) }
        ui.onStop = { [weak self] in self?.stop() }
        ui.onReset = { [weak self] in self?.disconnect() }
    }

    func start(_ provider: @escaping () -> PluginClient?) {
        self.provider = provider
        sleeping = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.disconnect() }
        }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                await self?.update(provider())
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func shutdown() {
        if let sleeping { NSWorkspace.shared.notificationCenter.removeObserver(sleeping) }
        sleeping = nil
        watch?.cancel()
        watch = nil
        disconnect()
        ui.connect(nil)
        policy = nil
        client = nil
    }

    private func disconnect() {
        lease?.cancel()
        lease = nil
        if let binding, let client, let channel {
            DeviceChannel.set(nil, for: binding.server)
            Task { try? await client.closeDevice(channel: channel) }
        }
        binding = nil
        channel = nil
        consumed.removeAll()
        windows = IsolatedGUIWorkspace()
        negotiated = false
        policy?.endSession()
        cancel()
    }

    private func update(_ next: PluginClient?) async {
        guard let next, let key = next.deviceServerKey else {
            if client != nil {
                disconnect()
                client = nil
                policy = nil
                ui.connect(nil)
            }
            return
        }
        if key != client?.deviceServerKey {
            disconnect()
            client = next
            policy = policyFactory(key)
            ui.connect(policy)
        }
        guard !ui.profiles.isEmpty, Date() >= busyUntil else { return }
        if needsRecovery {
            guard DeviceCleanup.recover() == 0 else {
                ui.report("임시 자료의 소유권과 정리 상태를 확인할 수 없어 기기 작업을 보류했어요.")
                busyUntil = Date().addingTimeInterval(30)
                return
            }
            needsRecovery = false
        }
        if channel == nil {
            binding = DeviceBinding(server: key, generation: UUID())
            channel = DeviceChannel.token()
            DeviceChannel.set(channel, for: key)
        }
        guard let channel else { return }
        do {
            let response = try await next.pollDevice(channel: channel, profiles: ui.profiles, workspace: ui.workspace)
            guard channel == self.channel else { return }
            guard provider?()?.deviceServerKey == key else { disconnect(); return }
            lease?.cancel()
            lease = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, self?.channel == channel else { return }
                self?.disconnect()
            }
            if negotiated && response.deviceVersion != 2 {
                disconnect()
                return
            }
            negotiated = response.deviceVersion == 2
            // A short call can finish before its approval response reaches this client.
            // Keep the pending approval alive, but never subscribe without its acknowledgement.
            if let item = ui.request, item.location == "isolated", ui.state == .running,
               !response.activeIDs.contains(item.id), response.sessions.contains(item), let work {
                await work.value
                guard self.channel == channel else { return }
            }
            let sessions = windows.reconcile(sessions: response.sessions, active: response.activeIDs)
            if let item = ui.request, !response.activeIDs.contains(item.id), !sessions.contains(item) {
                cancel()
            }
            let now = Date().timeIntervalSince1970
            consumed = consumed.filter { $0.value > now }
            if let item = response.request, response.activeIDs.contains(item.id), consumed[item.id] == nil {
                consumed[item.id] = now + 65
                if let current = ui.request, sessions.contains(current), !response.activeIDs.contains(current.id) {
                    cancel()
                }
                if ui.request == nil { receive(item) }
                else { reply(item, error: "unavailable") }
            }
            if ui.request == nil, let session = sessions.first { ui.running(session) }
            if let item = ui.request, sessions.contains(item) {
                deadline?.cancel()
                ui.attachPreview(client: next, channel: channel, id: item.id)
            }
        } catch {
            guard channel == self.channel else { return }
            disconnect()
            busyUntil = Date().addingTimeInterval(10)
            ui.report("기기 연결을 확인할 수 없어 작업을 중단했어요.")
        }
    }

    private func receive(_ item: DeviceRequest) {
        let remaining = item.expiresAt - Date().timeIntervalSince1970
        guard remaining > 0, remaining <= 65, ui.profiles.contains(item.profile),
              let policy else {
            reply(item, error: "denied")
            return
        }
        var replaces = false
        do {
            switch (item.location, item.op) {
            case ("desktop", "observe"), ("desktop", "type"), ("desktop", "click"):
                guard negotiated, ui.workspace == "desktop" else {
                    reply(item, error: "denied")
                    return
                }
                executor = ScreenDeviceExecutor()
            case ("isolated", "observe"), ("isolated", "type"), ("isolated", "click"):
                guard negotiated, ["auto", "isolated"].contains(ui.workspace) else {
                    reply(item, error: "denied")
                    return
                }
            case ("local", "read"), ("local", "write"), ("local", "command"):
                guard ui.workspace != "isolated" else {
                    reply(item, error: "denied")
                    return
                }
                guard item.op == "command" || ui.folder != nil else {
                    ui.report("기기 설정에서 작업 폴더를 먼저 선택하세요.")
                    reply(item, error: "unavailable")
                    return
                }
                let local = try LocalDeviceExecutor(root: ui.folder ?? URL(fileURLWithPath: "/"), request: item)
                executor = local
                replaces = local.replacesExistingFile
            default:
                reply(item, error: "unavailable")
                return
            }
        } catch {
            reply(item, error: "denied")
            return
        }
        ui.present(item, replaces: replaces)
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(min(60, remaining)))
            guard !Task.isCancelled, self?.ui.request == item else { return }
            self?.stop(error: "timeout")
        }
        let saved = policy.allows(item)
        if saved && !replaces && item.location == "local" { decide(item, .once) }
    }

    private func decide(_ item: DeviceRequest, _ decision: DeviceDecision) {
        guard ui.request == item, ui.state == .pending else { return }
        guard let policy, let binding,
              provider?()?.deviceServerKey == binding.server,
              policy.authorize(item, decision: decision), decision != .deny else {
            stop(error: "denied")
            return
        }
        ui.running(item)
        if item.location == "isolated" {
            work = action("approve", item)
            return
        }
        guard let executor else { stop(error: "unavailable"); return }
        work = Task { [weak self] in
            guard let self else { return }
            do {
                while item.location == "local" && DeviceResources.busy {
                    try await Task.sleep(for: .seconds(1))
                }
                try Task.checkCancellation()
                guard binding == self.binding, self.provider?()?.deviceServerKey == binding.server,
                      policy.enabled(item.profile), item.expiresAt > Date().timeIntervalSince1970 else {
                    throw CancellationError()
                }
                let text = try await executor.execute(item)
                guard !Task.isCancelled, binding == self.binding, self.ui.request == item else { return }
                self.reply(item, output: text)
            } catch {
                guard !Task.isCancelled, binding == self.binding, self.ui.request == item else { return }
                self.needsRecovery = true
                self.reply(item, error: "failed")
            }
            self.cancel()
        }
    }

    @discardableResult
    private func action(_ action: String, _ item: DeviceRequest) -> Task<Void, Never>? {
        guard let client, let channel else { return nil }
        return Task { [weak self] in
            guard let self, self.channel == channel, !Task.isCancelled else { return }
            if action == "approve" {
                guard self.provider?()?.deviceServerKey == client.deviceServerKey,
                      self.policy?.enabled(item.profile) == true,
                      item.expiresAt > Date().timeIntervalSince1970 else {
                    self.stop(error: "denied")
                    return
                }
            }
            let accepted = try? await client.deviceAction(action, channel: channel, id: item.id)
            guard self.channel == channel, !Task.isCancelled else { return }
            guard accepted == true else {
                if accepted == nil || action == "stop" { self.disconnect() }
                else if self.ui.request == item { self.cancel() }
                self.ui.report("전용 창 작업을 확인하지 못했어요. 자동으로 다시 실행하지 않아요.")
                return
            }
            if action == "approve" {
                self.windows.approve(item)
                self.work = nil
            }
        }
    }

    private func reply(_ request: DeviceRequest, output: String = "", error: String = "") {
        if request.location == "isolated" {
            action("deny", request)
            return
        }
        guard let client, let channel else { return }
        Task { [weak self] in
            let accepted = try? await client.deviceResult(channel: channel, id: request.id,
                ok: error.isEmpty, output: output, error: error)
            if accepted != true, self?.channel == channel {
                self?.ui.report("작업 결과 전달을 확인하지 못했어요. 자동으로 다시 실행하지 않아요.")
            }
        }
    }

    private func stop(error: String = "cancelled") {
        if let item = ui.request {
            if item.location == "isolated" && error == "cancelled" {
                windows.stop(item)
                action("stop", item)
            } else {
                reply(item, error: error)
            }
        }
        cancel()
    }

    private func cancel() {
        if ui.request?.op == "write" { needsRecovery = true }
        work?.cancel()
        deadline?.cancel()
        executor = nil
        work = nil
        deadline = nil
        ui.clear()
    }
}
