import AppKit
import Combine
import HejoCore
import SwiftUI

/// 화면을 닫은 뒤에도 사용자가 허용한 하나의 Mail 모니터와 예약만 유지한다.
@MainActor
final class RecallSchedule: ObservableObject {
    static let shared = RecallSchedule(monitor: .shared)
    private let monitor: RecallMailMonitor
    private var changes: AnyCancellable?
    private var expiry: Task<Void, Never>?
    private var revision = 0
    @Published private(set) var scheduled = false
    @Published private(set) var sources: [RecallSource] = []
    @Published private(set) var bridge: RecallCronBridge?
    @Published private(set) var message: String?
    @Published private(set) var operation: Task<Void, Never>?

    init(monitor: RecallMailMonitor, center: NotificationCenter = .default) {
        self.monitor = monitor
        changes = center.publisher(for: .recallSessionChanged)
            .merge(with: center.publisher(for: .recallPermissionChanged))
            .merge(with: center.publisher(for: NSApplication.willTerminateNotification))
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
    }

    func select(_ value: Bool) {
        guard scheduled != value else { return }
        stop()
        scheduled = value
    }

    func dismiss() {
        if !monitor.background || monitor.operation == nil { stop() }
    }

    func stop() {
        monitor.stop()
        reset()
    }

    private func reset() {
        operation?.cancel()
        operation = nil
        expiry?.cancel()
        expiry = nil
        bridge?.cancel()
        bridge = nil
        sources = []
        revision = 0
        message = nil
    }

    func load(using call: @escaping RecallCall) {
        guard scheduled, bridge == nil, operation == nil else { return }
        reset()
        operation = Task {
            do {
                let status = try await call(RecallRequest(op: "status"))
                try Task.checkCancellation()
                guard status.storage == "ready", status.revision > 0 else {
                    throw CocoaError(.fileReadNoPermission)
                }
                sources = status.sources.filter {
                    $0.kind == "claude_app" && $0.model && ["waiting", "pending", "ready"].contains($0.state)
                }
                revision = status.revision
                if sources.isEmpty { message = "먼저 Claude 앱 출처를 등록하고 모델 사용을 허용하세요." }
            } catch {
                guard !Task.isCancelled else { return }
                message = "서버 연결과 대화 기억 SSD 설정을 확인하세요."
            }
            operation = nil
        }
    }

    func authorize(_ source: RecallSource, folder: URL, using call: @escaping RecallCall,
                   make: @escaping @MainActor (URL, RecallSource, Int) throws -> RecallCronBridge = {
                       try RecallCronBridge(folder: $0, source: $1, revision: $2)
                   }) {
        guard scheduled, bridge == nil, operation == nil, sources.contains(source) else { return }
        message = nil
        operation = Task {
            do {
                let status = try await call(RecallRequest(op: "status"))
                try Task.checkCancellation()
                guard status.storage == "ready", status.revision == revision, status.sources.contains(source)
                else { throw CocoaError(.fileReadNoPermission) }
                let connection = try make(folder, source, revision)
                bridge = connection
                sources = [source]
                monitor.onStop = { [weak self] in self?.reset() }
                expiry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(max(0, connection.expires.timeIntervalSinceNow))) }
                    catch { return }
                    self?.stop()
                    self?.message = "24시간이 지나 예약을 해제했어요."
                }
            } catch {
                guard !Task.isCancelled else { return }
                sources = []
                message = "출처 승인, 서버 SSD의 recall 폴더와 기존 예약을 확인한 뒤 다시 시도하세요."
            }
            operation = nil
        }
    }

    func due(_ current: RecallCronBridge, using call: RecallCall) async throws -> Bool {
        guard scheduled, bridge === current, current.pulse(), let source = sources.first else { return false }
        let status = try await call(RecallRequest(op: "status"))
        try Task.checkCancellation()
        guard bridge === current, status.storage == "ready", status.revision == revision,
              current.expires > Date(), status.sources.contains(where: {
                  $0.id == source.id && $0.kind == "claude_app" && $0.device == source.device &&
                  $0.model && $0.state != "blocked"
              })
        else { throw CocoaError(.fileReadNoPermission) }
        message = "최근 예약 신호 확인 · " + Date().formatted()
        return true
    }

    func record(_ state: String, digest: String, sent: Date) {
        do { try bridge?.record(state, digest: digest, sent: sent) }
        catch {
            stop()
            message = "메일 감지 결과를 기록하지 못해 예약을 해제했어요. 서버 SSD를 확인하세요."
        }
    }
}

struct RecallScheduleView: View {
    @ObservedObject var model: ControlRoomSettingsModel
    @ObservedObject private var schedule = RecallSchedule.shared
    @Local private var selected = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("메일 감지 방식", selection: Binding(get: { schedule.scheduled }, set: schedule.select)) {
                Text("이 Mac에서 직접 확인").tag(false)
                Text("서버 Mac의 Hermes Cron").tag(true)
            }
            .pickerStyle(.segmented)
            Text("서비스의 자동 다운로드 허용 여부가 확인될 때까지 Claude에서 직접 내려받아 가져오세요.")
            if schedule.scheduled {
                Text("서버 Mac에서 10분 간격의 Hermes Cron 작업을 별도로 설치해야 합니다. 예약은 최대 24시간 유지됩니다.")
                if let bridge = schedule.bridge {
                    Text("예약 대기 · \(schedule.sources.first?.id ?? "") · \(bridge.expires.formatted())까지")
                    Button("예약 해제", action: schedule.stop)
                    RecallMailView(cronPulse: { try await schedule.due(bridge, using: model.recall) },
                                   onEvent: schedule.record)
                } else {
                    Button("승인된 Claude 앱 출처 확인") {
                        selected = ""
                        schedule.load(using: model.recall)
                    }.disabled(schedule.operation != nil)
                    if schedule.operation != nil { ProgressView().controlSize(.small) }
                    if !schedule.sources.isEmpty {
                        Picker("출처", selection: $selected) {
                            Text("선택하세요").tag("")
                            ForEach(schedule.sources) { Text("\($0.id) · \($0.device)").tag($0.id) }
                        }
                        Text("서버 Mac 외장 SSD의 recall 폴더에 예약 신호와 출처·기기·권한 버전, 감지 상태, 메시지 ID 해시와 발신 시각을 기록합니다.")
                        Button("동의하고 recall 폴더 선택…", action: choose)
                            .disabled(selected.isEmpty || schedule.operation != nil)
                    }
                }
                if let message = schedule.message { Text(message) }
            } else {
                RecallMailView()
            }
        }
        .font(.caption)
        .privacySensitive()
        .onDisappear { selected = ""; schedule.dismiss() }
        .onChange(of: schedule.sources) { _, _ in selected = "" }
    }

    private func choose() {
        guard let source = schedule.sources.first(where: { $0.id == selected }) else { return }
        RecallMailMonitor.shared.stop()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.message = "서버 Mac 외장 SSD의 hejo_app 아래 recall 폴더를 선택하세요."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        schedule.authorize(source, folder: folder, using: model.recall)
    }
}
