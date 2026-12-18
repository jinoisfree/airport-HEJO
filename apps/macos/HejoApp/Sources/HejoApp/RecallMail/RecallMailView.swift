import Combine
import SwiftUI

struct RecallMailView: View {
    @ObservedObject private var monitor = RecallMailMonitor.shared
    private let cronPulse: (@MainActor () async throws -> Bool)?
    private let onEvent: @MainActor (String, String, Date) -> Void

    init(cronPulse: (@MainActor () async throws -> Bool)? = nil,
         onEvent: @escaping @MainActor (String, String, Date) -> Void = { _, _, _ in }) {
        self.cronPulse = cronPulse
        self.onEvent = onEvent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Claude 내보내기 메일").font(.headline)
            Text("내보내기를 요청하기 전에 감지를 시작하세요. HEJO는 시작 메일과 준비 메일이 같은 요청인지 확인할 수 없습니다.")
            Text(cronPulse == nil
                ? "동의하면 Mail 계정 이름을 표시합니다. 시작 후 새로 받은 메일을 1분마다 최대 24시간 확인합니다."
                : "동의하면 Mail 계정 이름을 표시합니다. 시작 후 새로 받은 메일을 예약 시각에만 최대 24시간 확인합니다.")
            Text("선택한 메일함에서 지정된 한국어·영어 제목과 발신 도메인에 맞는 메일의 발신자·제목·메시지 ID·시각만 이 Mac에서 확인합니다. 본문과 링크는 열지 않습니다.")
            if monitor.operation == nil {
                if monitor.accounts.isEmpty {
                    Button("동의하고 Mail 계정 목록 보기", action: monitor.load)
                } else {
                    Picker("계정", selection: $monitor.selected) {
                        Text("선택하세요").tag("")
                        ForEach(monitor.accounts) { Text($0.name).tag($0.id) }
                    }
                    TextField("메일함 이름", text: $monitor.mailbox)
                    Text("기본 받은 편지함은 INBOX입니다. 별도 분류했다면 Mail에 표시된 이름(예: 서비스 소식)을 입력하세요.")
                    Toggle("화면을 닫아도 앱 실행 중 계속 확인", isOn: $monitor.background)
                    Button("선택한 메일함 확인 및 알림 시작") {
                        monitor.start(cronPulse: cronPulse, onEvent: onEvent)
                    }
                        .disabled(monitor.selected.isEmpty || RecallMailReader.mailboxLiteral(monitor.mailbox) == nil)
                }
            }
            if monitor.operation != nil || !monitor.accounts.isEmpty {
                Button("중지하고 동의 철회", action: monitor.stop)
            }
            if !monitor.status.isEmpty { Text(monitor.status) }
        }
        .font(.caption)
        .onChange(of: cronPulse != nil, initial: true) { _, scheduled in
            monitor.checkMode(scheduled: scheduled)
        }
        .onDisappear(perform: monitor.dismiss)
    }
}

@MainActor
final class RecallMailMonitor: ObservableObject {
    static let shared = RecallMailMonitor()
    private let reader: any RecallMailReading
    private let notifications: any NotificationControlling
    @Published private(set) var accounts: [RecallMailAccount] = []
    @Published var selected = ""
    @Published var mailbox = "INBOX"
    @Published var background = false
    @Published private(set) var status = ""
    @Published private(set) var operation: Task<Void, Never>?
    private var changes: AnyCancellable?
    private var scheduledMode: Bool?

    init(center: NotificationCenter = .default, reader: any RecallMailReading = RecallMailReader(),
         notifications: any NotificationControlling = SystemNotifications()) {
        self.reader = reader
        self.notifications = notifications
        changes = center.publisher(for: .recallSessionChanged)
            .merge(with: center.publisher(for: .recallPermissionChanged))
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
    }

    func dismiss() {
        if !background || operation == nil { stop() }
    }

    func checkMode(scheduled: Bool) {
        if let scheduledMode, scheduledMode != scheduled {
            stop()
            status = "확인 방식이 바뀌어 중지했어요. 다시 시작하세요."
        }
    }

    var onStop: (@MainActor () -> Void)?

    func stop() {
        let action = onStop
        onStop = nil
        action?()
        operation?.cancel()
        operation = nil
        scheduledMode = nil
        accounts = []
        selected = ""
        mailbox = "INBOX"
        background = false
        status = ""
    }

    func load() {
        guard operation == nil else { return }
        status = "Mail 계정 확인 중…"
        operation = Task {
            do {
                let result = try await reader.accounts()
                try Task.checkCancellation()
                accounts = result
                status = result.isEmpty ? "선택할 수 있는 Mail 계정이 없어요." : ""
                operation = nil
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                status = "Mail 계정 목록을 읽지 못했어요. 시스템 설정에서 자동화 권한을 확인하세요."
            }
        }
    }

    func start(cronPulse: (@MainActor () async throws -> Bool)? = nil,
               onEvent: @escaping @MainActor (String, String, Date) -> Void = { _, _, _ in }) {
        guard operation == nil, accounts.contains(where: { $0.id == selected }),
              RecallMailReader.mailboxLiteral(mailbox) != nil else { return }
        let account = selected
        let box = mailbox
        let since = Date()
        scheduledMode = cronPulse != nil
        status = "알림 권한 확인 중…"
        operation = Task {
            guard !Task.isCancelled else { return }
            let authorized = await notifications.requestAuthorization() == .authorized
            var watch = RecallMailWatch(account: account, since: since)
            let deadline = watch.deadline
            do {
                while Date() < deadline {
                    try Task.checkCancellation()
                    let batch: [RecallMailCandidate]
                    if try await cronPulse?() ?? true {
                        try Task.checkCancellation()
                        guard Date() < deadline else { break }
                        batch = try await reader.candidates(account: account, mailbox: box, since: since)
                    } else {
                        batch = []
                    }
                    try Task.checkCancellation()
                    let now = Date()
                    guard now < deadline else { break }
                    let notice = watch.update(batch, now: now)
                    status = (watch.latest?.kind.message ?? "새 메일을 기다리고 있어요.")
                        + (authorized ? "" : " 시스템 알림이 꺼져 있어 이 화면에만 표시해요.")
                    if let notice, let item = watch.latest {
                        onEvent(notice == .start ? "started" : "ready", item.digestHex, item.sent)
                        try Task.checkCancellation()
                        if authorized {
                            await notifications.post(SystemNotice(id: UUID().uuidString,
                                title: "Claude 내보내기 · 미확인", body: notice.message, sound: false,
                                topicID: nil, kind: .question))
                        }
                    }
                    let interval: TimeInterval = cronPulse == nil ? 60 : 15
                    try await Task.sleep(for: .seconds(max(0, min(interval, deadline.timeIntervalSinceNow))))
                }
                try Task.checkCancellation()
                stop()
                status = "24시간이 지나 확인을 중지했어요."
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                status = "확인을 중지했어요. Mail의 받은 편지함과 자동화 권한을 확인하세요."
            }
        }
    }
}
