// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 화면이 보는 연결 단계. HejoCore `ConnectionState`를 값 타입으로 옮긴 것이다(HejoCore의 `ConnectionInfo`·`AuthRequirement`는
/// 바깥에서 만들 수 없어 시험하기 어렵다).
enum TerminalConnectionPhase: Equatable {
    case connecting
    case connected(hermesVersion: String)
    /// 로그인이 필요하다(401 계열). 연결 실패와 다르게 보여 준다.
    case authRequired(AuthReason)
    /// 연결하지 못했다(거부·시간 초과·403·플러그인 꺼짐 등). 이유는 `HejoError`로 구별한다.
    case disconnected(HejoError)

    enum AuthReason: Equatable {
        /// 저장된 인증 정보가 없다.
        case noCredential
        /// 서버가 인증 정보를 거부했다(만료·변경).
        case credentialRejected
    }

    init(_ state: ConnectionState) {
        switch state {
        case .connected(let info): self = .connected(hermesVersion: info.hermesVersion)
        case .authRequired(let requirement):
            self = .authRequired(requirement.reason == .noCredential ? .noCredential : .credentialRejected)
        case .disconnected(let error): self = .disconnected(error)
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// 실시간 이벤트 스트림 상태. 연결된 뒤에도 따로 끊길 수 있다.
enum EventStreamStatus: Equatable {
    case idle
    case live
    case reconnecting(attempt: Int)
    /// 다시 연결하지 않고 멈췄다(인증·권한 문제).
    case stopped
}

/// 위쪽 막대 연결 상태 문구와 색 의미.
struct ConnectionStatusText: Equatable {
    enum Tone: Equatable { case ok, neutral, warning, error }

    let label: String
    let tone: Tone

    static func make(phase: TerminalConnectionPhase, stream: EventStreamStatus = .idle) -> ConnectionStatusText {
        switch phase {
        case .connecting:
            return ConnectionStatusText(label: "연결 중…", tone: .neutral)
        case .connected:
            switch stream {
            case .idle, .live: return ConnectionStatusText(label: "Hermes 연결됨", tone: .ok)
            case .reconnecting: return ConnectionStatusText(label: "Hermes 연결됨 · 실시간 다시 연결 중", tone: .warning)
            case .stopped: return ConnectionStatusText(label: "실시간 끊김", tone: .error)
            }
        case .authRequired(.noCredential):
            return ConnectionStatusText(label: "로그인 필요", tone: .warning)
        case .authRequired(.credentialRejected):
            return ConnectionStatusText(label: "인증 거부됨 · 다시 로그인", tone: .error)
        case .disconnected(let error):
            return ConnectionStatusText(label: disconnectedLabel(error), tone: .error)
        }
    }

    private static func disconnectedLabel(_ error: HejoError) -> String {
        switch error {
        case .connectionFailed(.refused): return "Hermes 연결 안 됨 (연결 거부)"
        case .connectionFailed(.timeout): return "Hermes 응답 없음 (시간 초과)"
        case .connectionFailed(.other): return "Hermes 연결 안 됨 (네트워크 오류)"
        case .forbidden: return "접근 권한 없음 (403)"
        case .unauthorized: return "인증 거부됨 (401)"
        case .pluginNotEnabled: return "hejo_app 플러그인이 꺼져 있음"
        case .frontendNotBuilt, .sessionTokenNotFound: return "세션 토큰을 읽지 못함"
        case .noAuthProviders: return "로그인 제공자 없음"
        default: return "연결 실패"
        }
    }
}
