// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 이벤트 스트림이 끊겼을 때 다음에 할 일. HejoCore는 자동으로 다시 연결하지 않으므로 이 판단은 화면 쪽 몫이다(계약 11.1절).
enum ResubscribeDecision: Equatable {
    /// 마지막으로 받은 `id`를 `since`로 다시 구독한다.
    case retry(after: TimeInterval)
    /// `since`가 만료·무효다. 목록을 다시 불러와 상태를 맞춘 뒤 `since` 없이 구독한다.
    case resetAndRetry(after: TimeInterval)
    /// 다시 시도해도 소용없는 문제(자격·권한·플러그인 꺼짐). 멈추고 연결 상태로 보여 준다.
    case stop(StopReason)

    enum StopReason: Equatable {
        case unauthorized
        case forbidden
        case pluginNotEnabled
    }
}

enum EventResubscribePolicy {
    /// 시도 횟수별 대기 초(마지막 값에서 멈춘다). 서버가 알려 주는 `retry: 3000`보다 짧게 시작해 천천히 늘린다.
    static let backoffSeconds: [TimeInterval] = [1, 2, 4, 8, 16, 30]

    /// `error == nil`은 서버가 스트림을 정상적으로 닫은 경우다.
    /// `attempt`는 지금까지 연속으로 실패한 횟수(처음 끊겼을 때 0).
    static func decide(error: HejoError?, attempt: Int) -> ResubscribeDecision {
        switch error {
        case .unauthorized?: return .stop(.unauthorized)
        case .forbidden?: return .stop(.forbidden)
        case .pluginNotEnabled?: return .stop(.pluginNotEnabled)
        case .cursorExpired?, .invalidCursor?: return .resetAndRetry(after: 0)
        default: return .retry(after: delay(forAttempt: attempt))
        }
    }

    static func delay(forAttempt attempt: Int) -> TimeInterval {
        backoffSeconds[min(max(0, attempt), backoffSeconds.count - 1)]
    }
}
