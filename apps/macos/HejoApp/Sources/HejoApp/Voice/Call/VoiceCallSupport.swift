// 통화 모델이 쓰는 작은 부품: 시계, 화면 잠금·잠자기 알림, 열린 허락·질문 세기, 음성 주제 이름.
import AppKit
import Foundation
import HejoCore

/// 통화가 쓰는 시계. 시험은 가짜를 넣는다.
struct VoiceCallClock: Sendable {
    /// 화면에 보일 시각과 주제 날짜.
    var date: @Sendable () -> Date
    /// 길이를 재는 시계(초). 시각을 바꿔도 뛰지 않는다.
    var uptime: @Sendable () -> TimeInterval
    var sleep: @Sendable (TimeInterval) async throws -> Void

    static let system = VoiceCallClock(
        date: { Date() },
        uptime: { ProcessInfo.processInfo.systemUptime },
        sleep: { try await Task.sleep(for: .seconds($0)) })
}

/// 화면 잠금과 잠자기를 듣는다. 앱이 앞에 없어도 잠금을 바로 받아야 마이크를 제때 닫는다.
@MainActor
final class VoiceSystemWatch: NSObject {
    static let screenLocked = Notification.Name("com.apple.screenIsLocked")

    private let onEnd: (VoiceEndReason) -> Void

    init(workspace: NotificationCenter, lock: NotificationCenter, onEnd: @escaping (VoiceEndReason) -> Void) {
        self.onEnd = onEnd
        super.init()
        workspace.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        if let distributed = lock as? DistributedNotificationCenter {
            distributed.addObserver(
                self, selector: #selector(locked), name: Self.screenLocked, object: nil,
                suspensionBehavior: .deliverImmediately)
        } else {
            lock.addObserver(self, selector: #selector(locked), name: Self.screenLocked, object: nil)
        }
    }

    @objc private func willSleep() { onEnd(.sleep) }
    @objc private func locked() { onEnd(.screenLocked) }
}

/// 음성 주제에서 헤드가 사용자를 기다리는 일. 허락·질문·보안 입력을 따로 센다.
struct VoiceAttention: Equatable {
    private var approvals: Set<String> = []
    private var questions: Set<String> = []
    /// 통화 전부터 열려 있거나 이벤트를 놓쳐 번호를 모르는 허락·질문이 있다.
    private var unlisted = false
    var secureInput = false
    /// 이벤트를 반영할 때마다 늘어난다. 조회하는 사이 바뀌었는지 보는 데 쓴다.
    private(set) var revision = 0

    var isOpen: Bool { !approvals.isEmpty || !questions.isEmpty || unlisted || secureInput }

    mutating func apply(_ event: HejoEvent, topicID: String, head: String) {
        switch event {
        case .approvalRequested(let data) where data.pending.topicID == topicID && data.pending.profile == head:
            approvals.insert(data.pending.id)
        case .approvalResolved(let data) where data.topicID == topicID:
            approvals.remove(data.pendingID)
        case .questionRequested(let data) where data.pending.topicID == topicID && data.pending.profile == head:
            questions.insert(data.pending.id)
        case .questionResolved(let data) where data.topicID == topicID:
            questions.remove(data.pendingID)
        case .topicUpdated(let data) where data.topic.id == topicID:
            if data.topic.pendingCount == 0 { clearPending() }
        default:
            return
        }
        revision += 1
    }

    /// 새로 조회한 주제에 맞춘다(통화 시작, 이벤트를 놓쳤을 때).
    mutating func sync(_ topic: Topic) {
        if topic.pendingCount == 0 {
            clearPending()
        } else if approvals.isEmpty && questions.isEmpty {
            unlisted = true
        }
    }

    private mutating func clearPending() {
        approvals = []
        questions = []
        unlisted = false
    }
}

/// 날마다 하나씩 쓰는 음성 주제의 날짜와 제목.
enum VoiceTopicName {
    /// 이 Mac 시간대의 양력.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    /// `yyyy-MM-dd`
    static func day(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func title(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.month, .day], from: date)
        return "음성대화 \(parts.month ?? 0)월 \(parts.day ?? 0)일"
    }
}
