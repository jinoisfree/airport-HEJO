// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import Testing
@testable import HejoApp

/// 이벤트 스트림이 끊겼을 때 다시 구독하는 판단(HejoCore는 자동 재연결을 하지 않는다).
@Suite struct EventResubscribePolicyTests {
    // 규칙: 연결 실패나 서버의 정상 종료는 마지막 id로 다시 구독하되 대기 시간이 단계적으로 늘고 30초에서 멈춘다.
    @Test func connectionFailuresRetryWithBackoff() {
        let refused = HejoError.connectionFailed(.refused)
        #expect(EventResubscribePolicy.decide(error: refused, attempt: 0) == .retry(after: 1))
        #expect(EventResubscribePolicy.decide(error: refused, attempt: 1) == .retry(after: 2))
        #expect(EventResubscribePolicy.decide(error: refused, attempt: 5) == .retry(after: 30))
        #expect(EventResubscribePolicy.decide(error: refused, attempt: 99) == .retry(after: 30))
        #expect(EventResubscribePolicy.decide(error: nil, attempt: 0) == .retry(after: 1))
        #expect(EventResubscribePolicy.decide(error: .connectionFailed(.timeout), attempt: -4) == .retry(after: 1))
    }

    // 규칙: since가 만료되거나 무효면 목록을 다시 불러오고 since 없이 구독한다.
    @Test func expiredCursorResetsAndReloads() {
        #expect(EventResubscribePolicy.decide(error: .cursorExpired(reason: .retention, ServerMessage()), attempt: 3) == .resetAndRetry(after: 0))
        #expect(EventResubscribePolicy.decide(error: .invalidCursor(ServerMessage()), attempt: 0) == .resetAndRetry(after: 0))
    }

    // 규칙: 자격·권한·플러그인 문제는 다시 시도해도 소용없으므로 멈추고 연결 상태로 보여 준다(조용한 재시도 금지).
    @Test func authAndPermissionProblemsStopRetrying() {
        #expect(EventResubscribePolicy.decide(error: .unauthorized(ServerMessage()), attempt: 0) == .stop(.unauthorized))
        #expect(EventResubscribePolicy.decide(error: .forbidden(ServerMessage()), attempt: 0) == .stop(.forbidden))
        #expect(EventResubscribePolicy.decide(error: .pluginNotEnabled, attempt: 0) == .stop(.pluginNotEnabled))
    }
}
