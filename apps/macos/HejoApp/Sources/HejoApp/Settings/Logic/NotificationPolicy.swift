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
    /// 이벤트 → 알림. 알림거리가 아니면 `nil`.
    static func notice(for event: HejoEvent) -> NotificationNotice? {
        switch event {
        case .approvalRequested(let data):
            let pending = data.pending
            guard pending.state == .pending else { return nil }
            return NotificationNotice(
                id: "approval:" + pending.id, kind: .approval, title: "\(pending.profile) · 허락이 필요해요",
                body: pending.flightCode, topicID: pending.topicID)
        case .questionRequested(let data):
            let pending = data.pending
            guard pending.state == .pending else { return nil }
            return NotificationNotice(
                id: "question:" + pending.id, kind: .question, title: "\(pending.profile) · 질문이 있어요",
                body: pending.flightCode, topicID: pending.topicID)
        case .messageCompleted(let data):
            guard !SilentReply.isSilent(data.message) else { return nil }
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
        default:
            return nil
        }
    }
}

/// 이벤트가 오면 설정대로 알림을 게시한다. 같은 알림(`id`)은 한 번만 다룬다.
@MainActor
final class NotificationDispatcher {
    private let store: SettingsStore
    private let notifications: any NotificationControlling
    private let activity: any AppActivityProviding
    private let showInApp: @MainActor (NotificationNotice, NotificationRoute) -> Void
    private var handled: [String] = []
    private static let memory = 200

    /// - Parameter showInApp: 말풍선·앱 안 표시로 보낼 때 불린다(`App/`가 펫 말풍선에 잇는다).
    init(
        store: SettingsStore, notifications: any NotificationControlling, activity: any AppActivityProviding,
        showInApp: @escaping @MainActor (NotificationNotice, NotificationRoute) -> Void
    ) {
        self.store = store
        self.notifications = notifications
        self.activity = activity
        self.showInApp = showInApp
        Self.current = self
    }

    /// 앱이 만든 알림 경로(설정 창 문맥). 이벤트 스트림 밖의 알림(개발실 attention)이 같은 설정·경로를 쓰게 한다.
    private(set) static weak var current: NotificationDispatcher?

    /// 이벤트 하나를 처리하고 어디로 보냈는지 돌려준다(알림거리가 아니거나 이미 다룬 것이면 `nil`).
    @discardableResult
    func handle(_ event: HejoEvent) async -> NotificationRoute? {
        guard let notice = NotificationEventMapper.notice(for: event) else { return nil }
        return await deliver(notice)
    }

    /// 이미 만든 알림 하나를 사용자 설정(종류 켜기·표시 방식·소리)에 따라 보낸다. 같은 id는 한 번만.
    @discardableResult
    func deliver(_ notice: NotificationNotice) async -> NotificationRoute? {
        guard !handled.contains(notice.id) else { return nil }
        handled.append(notice.id)
        if handled.count > Self.memory { handled.removeFirst(handled.count - Self.memory) }
        let preferences = store.notificationPreferences
        let authorization = preferences.display == .system ? await notifications.authorizationStatus() : .notDetermined
        let route = NotificationPolicy.route(
            kind: notice.kind, preferences: preferences, appIsActive: activity.isActive, authorization: authorization)
        switch route {
        case .none: break
        case .inApp, .petBubble: showInApp(notice, route)
        case .system(let sound): await notifications.post(notice.systemNotice(sound: sound))
        }
        return route
    }
}
