// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import Testing
@testable import HejoApp

/// 위쪽 막대 연결 상태 문구: 연결·인증 필요·연결 안 됨을 구별해 보여 준다(조용한 빈 화면 금지).
@Suite struct ConnectionStatusTextTests {
    // 규칙: 정상 연결 문구는 시안과 같다.
    @Test func connectedMatchesMockup() {
        let text = ConnectionStatusText.make(phase: .connected(hermesVersion: "0.0.0"))
        #expect(text == ConnectionStatusText(label: "Hermes 연결됨", tone: .ok))
    }

    // 규칙: 401 계열(로그인 필요·인증 거부)은 연결 실패와 다른 문구다.
    @Test func authProblemsAreDistinctFromConnectionFailures() {
        #expect(ConnectionStatusText.make(phase: .authRequired(.noCredential)) == ConnectionStatusText(label: "로그인 필요", tone: .warning))
        #expect(ConnectionStatusText.make(phase: .authRequired(.credentialRejected)) == ConnectionStatusText(label: "인증 거부됨 · 다시 로그인", tone: .error))
        #expect(ConnectionStatusText.make(phase: .disconnected(.unauthorized(ServerMessage()))).label == "인증 거부됨 (401)")
    }

    // 규칙: 연결 거부·시간 초과·403·플러그인 꺼짐은 서로 다른 문구다.
    @Test func disconnectedReasonsAreDistinct() {
        #expect(ConnectionStatusText.make(phase: .disconnected(.connectionFailed(.refused))).label == "Hermes 연결 안 됨 (연결 거부)")
        #expect(ConnectionStatusText.make(phase: .disconnected(.connectionFailed(.timeout))).label == "Hermes 응답 없음 (시간 초과)")
        #expect(ConnectionStatusText.make(phase: .disconnected(.connectionFailed(.other(code: -1009)))).label == "Hermes 연결 안 됨 (네트워크 오류)")
        #expect(ConnectionStatusText.make(phase: .disconnected(.forbidden(ServerMessage()))).label == "접근 권한 없음 (403)")
        #expect(ConnectionStatusText.make(phase: .disconnected(.pluginNotEnabled)).label == "hejo_app 플러그인이 꺼져 있음")
        #expect(ConnectionStatusText.make(phase: .disconnected(.connectionFailed(.refused))).tone == .error)
    }

    // 규칙: 연결된 뒤 이벤트 스트림만 끊겨도 보인다(다시 연결 중은 경고, 멈춤은 오류).
    @Test func streamTroubleShowsEvenWhenConnected() {
        let phase = TerminalConnectionPhase.connected(hermesVersion: "0.0.0")
        #expect(ConnectionStatusText.make(phase: phase, stream: .reconnecting(attempt: 2)) == ConnectionStatusText(label: "Hermes 연결됨 · 실시간 다시 연결 중", tone: .warning))
        #expect(ConnectionStatusText.make(phase: phase, stream: .stopped) == ConnectionStatusText(label: "실시간 끊김", tone: .error))
        #expect(ConnectionStatusText.make(phase: phase, stream: .live).tone == .ok)
    }

    @Test func connectingIsNeutral() {
        #expect(ConnectionStatusText.make(phase: .connecting) == ConnectionStatusText(label: "연결 중…", tone: .neutral))
    }
}
