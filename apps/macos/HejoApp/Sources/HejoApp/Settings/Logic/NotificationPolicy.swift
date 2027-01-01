// HEJO v1 7단계 신규(갈래 S). 알림(S10–S12)의 순수 판단: 어떤 이벤트가 어떤 알림 종류인지, 설정에 따라 어디로 보낼지.
import Foundation
import HejoCore

struct NotificationPreferences: Equatable, Sendable {
    var enabledKinds: Set<NotificationKind>
    var display: NotificationDisplay
    var sound: Bool
}

/// 알림을 어디로 보낼지.
enum NotificationRoute: Equatable, Sendable {
    /// 보내지 않는다(그 종류를 껐다).
    case none
    /// 앱이 앞에 있어 시스템 알림 대신 앱 안에서 보여 준다.
    case inApp
    /// 펫 말풍선으로 보인다.
    case petBubble
    /// 시스템 알림 센터로 게시한다.
    case system(sound: Bool)
}

enum NotificationPolicy {
    /// - 그 종류를 껐으면 보내지 않는다(S11).
    /// - 표시 방식이 펫 말풍선이면 말풍선(S12).
    /// - 시스템 알림이어도 앱이 앞에 있으면 앱 안 표시, 권한이 없으면(거부·미요청·번들 아님) 알림을 놓치지 않도록 말풍선으로 돌린다.
    /// - 소리는 `sound` 설정을 따른다(S12).
    static func route(
        kind: NotificationKind, preferences: NotificationPreferences, appIsActive: Bool,
        authorization: NotificationAuthorization
    ) -> NotificationRoute {
        guard preferences.enabledKinds.contains(kind) else { return .none }
        switch preferences.display {
        case .petBubble:
            return .petBubble
        case .system:
            if appIsActive { return .inApp }
            return authorization.allowsPosting ? .system(sound: preferences.sound) : .petBubble
        }
    }
}

/// 알림거리가 되는 이벤트의 요약. 본문(대화 내용)은 담지 않는다.
struct NotificationNotice: Equatable, Sendable {
    var id: String
    var kind: NotificationKind
    var title: String
    var body: String
    var topicID: String?

    func systemNotice(sound: Bool) -> SystemNotice {
        SystemNotice(id: id, title: title, body: body, sound: sound, topicID: topicID, kind: kind)
    }
}

enum NotificationEventMapper {
    private static let approvalPrefix = "approval:"
    private static let questionPrefix = "question:"

    /// 허락·질문이 풀렸다는 이벤트 → 그 요청의 알림 id. 다른 이벤트면 `nil`.
    static func resolvedNoticeID(for event: HejoEvent) -> String? {
        switch event {
        case .approvalResolved(let data): return approvalPrefix + data.pendingID
        case .questionResolved(let data): return questionPrefix + data.pendingID
        default: return nil
        }
    }

    /// 이벤트 → 알림. 알림거리가 아니면 `nil`. 허락·질문은 답할 주제(계약 5절 `origin`)를 연다.
    static func notice(for event: HejoEvent) -> NotificationNotice? {
        switch event {
        case .approvalRequested(let data):
            let pending = data.pending
            guard pending.state == .pending else { return nil }
            return NotificationNotice(
                id: approvalPrefix + pending.id, kind: .approval, title: "\(pending.profile) · 허락이 필요해요",
                body: pending.flightCode, topicID: Pending.approval(pending).answerTopicID)
        case .questionRequested(let data):
            let pending = data.pending
            guard pending.state == .pending else { return nil }
            return NotificationNotice(
                id: questionPrefix + pending.id, kind: .question, title: "\(pending.profile) · 질문이 있어요",
                body: pending.flightCode, topicID: Pending.question(pending).answerTopicID)
        case .messageCompleted(let data):
            guard !data.message.replyPart, !SilentReply.isSilent(data.message) else { return nil }
            let profile = data.message.authorProfile ?? data.delivery.recipientProfile
            switch data.message.state {
            case .completed:
                return NotificationNotice(
                    id: "completed:" + data.message.id, kind: .completed, title: "\(profile) · 답이 끝났어요",
                    body: "대화를 열어 확인하세요", topicID: data.topicID)
            case .failed:
                return NotificationNotice(
                    id: "failed:" + data.message.id, kind: .failed, title: "\(profile) · 답하지 못했어요",
                    body: "대화를 열어 확인하세요", topicID: data.topicID)
            case .streaming, .cancelled:
                return nil
            }
        case .messageCreated(let data):
            // 예약 결과는 전달 없이 들어오므로 `message.completed`가 오지 않는다(계약 5절 `Message.schedule`).
            guard let schedule = data.message.schedule else { return nil }
            if schedule.ok {
                return NotificationNotice(
                    id: "schedule:" + data.message.id, kind: .completed, title: "\(schedule.profile) · 예약 결과가 왔어요",
                    body: "대화를 열어 확인하세요", topicID: data.topicID)
            }
            return NotificationNotice(
                id: "schedule:" + data.message.id, kind: .failed, title: "\(schedule.profile) · 예약을 마치지 못했어요",
                body: "대화를 열어 확인하세요", topicID: data.topicID)
        default:
            return nil
        }
    }
}

/// 이벤트가 오면 설정대로 알림을 게시한다. 같은 알림(`id`)은 한 번만 다룬다.
/// 허락·질문은 잠깐 기다렸다가 아직 풀리지 않은 것만 알리고(자동 허용은 바로 풀린다), 풀리면 알림을 지운다.
@MainActor
final class NotificationDispatcher {
    private let store: SettingsStore
    private let notifications: any NotificationControlling
    private let activity: any AppActivityProviding
    private let wait: @MainActor () async -> Void
    private let showInApp: @MainActor (NotificationNotice, NotificationRoute) -> Void
    private var handled: [String] = []
    /// 풀리지 않은 허락·질문의 알림 id(기다리는 중이거나 알린 것). `turn`은 풀렸다가 다시 열린 같은 id를 구별한다.
    private var open: [(id: String, turn: UUID)] = []
    private var connection: UUID?
    private static let memory = 200

    /// - Parameters:
    ///   - wait: 허락·질문을 알리기 전의 기다림(시험은 직접 푸는 기다림을 넣는다).
    ///   - showInApp: 말풍선·앱 안 표시로 보낼 때 불린다(`App/`가 펫 말풍선에 잇는다).
    init(
        store: SettingsStore, notifications: any NotificationControlling, activity: any AppActivityProviding,
        wait: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(1)) },
        showInApp: @escaping @MainActor (NotificationNotice, NotificationRoute) -> Void
    ) {
        self.store = store
        self.notifications = notifications
        self.activity = activity
        self.wait = wait
        self.showInApp = showInApp
        Self.current = self
    }

    /// 앱이 만든 알림 경로(설정 창 문맥). 이벤트 스트림 밖의 알림(개발실 attention)이 같은 설정·경로를 쓰게 한다.
    private(set) static weak var current: NotificationDispatcher?

    /// 이벤트 하나를 처리하고 어디로 보냈는지 돌려준다(알림거리가 아니거나 이미 다룬 것, 기다리는 사이 풀린 것이면 `nil`).
    @discardableResult
    func handle(_ event: HejoEvent) async -> NotificationRoute? {
        if let id = NotificationEventMapper.resolvedNoticeID(for: event) {
            settle(id)
            return nil
        }
        guard let notice = NotificationEventMapper.notice(for: event) else { return nil }
        switch notice.kind {
        case .approval, .question: return await deliverUnanswered(notice)
        case .completed, .failed: return await deliver(notice)
        }
    }

    /// 이벤트를 받는 연결을 알린다(연결되어 있지 않으면 `nil`). 바뀌면 이전 연결의 허락·질문에는 답할 수 없고 해결도 오지 않으므로
    /// 기다리던 것은 버리고 알린 것은 지운다.
    func connectionChanged(to connection: UUID?) {
        guard connection != self.connection else { return }
        self.connection = connection
        for item in open { notifications.withdraw(id: item.id) }
        open = []
    }

    private func deliverUnanswered(_ notice: NotificationNotice) async -> NotificationRoute? {
        guard !open.contains(where: { $0.id == notice.id }) else { return nil }
        let turn = UUID()
        open.append((notice.id, turn))
        if open.count > Self.memory { open.removeFirst(open.count - Self.memory) }
        await wait()
        return await send(notice) { self.open.contains { $0.turn == turn } }
    }

    private func settle(_ id: String) {
        // 앱을 다시 켜기 전에 알린 것도 있으므로 요청을 본 적이 없어도 지운다.
        notifications.withdraw(id: id)
        open.removeAll { $0.id == id }
    }

    /// 이미 만든 알림 하나를 사용자 설정(종류 켜기·표시 방식·소리)에 따라 보낸다. 같은 id는 한 번만.
    @discardableResult
    func deliver(_ notice: NotificationNotice) async -> NotificationRoute? {
        guard !handled.contains(notice.id) else { return nil }
        handled.append(notice.id)
        if handled.count > Self.memory { handled.removeFirst(handled.count - Self.memory) }
        return await send(notice) { true }
    }

    /// - Parameter needed: 아직 알릴 것인가. 보내는 사이에도 풀릴 수 있어 권한을 확인한 뒤와 게시한 뒤에 다시 본다.
    private func send(_ notice: NotificationNotice, needed: () -> Bool) async -> NotificationRoute? {
        guard needed() else { return nil }
        let preferences = store.notificationPreferences
        let authorization = preferences.display == .system ? await notifications.authorizationStatus() : .notDetermined
        guard needed() else { return nil }
        let route = NotificationPolicy.route(
            kind: notice.kind, preferences: preferences, appIsActive: activity.isActive, authorization: authorization)
        switch route {
        case .none: break
        case .inApp, .petBubble: showInApp(notice, route)
        case .system(let sound):
            await notifications.post(notice.systemNotice(sound: sound))
            if !needed() { notifications.withdraw(id: notice.id) }
        }
        return route
    }
}
