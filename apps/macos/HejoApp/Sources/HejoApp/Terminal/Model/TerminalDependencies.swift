// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 터미널 화면이 연결을 얻는 방법. 앱 진입점이 `HejoConnector`로 만들거나(`init(connector:)`),
/// 이미 연결해 둔 결과를 돌려주는 클로저를 직접 넘길 수 있다(펫과 연결을 나눠 쓸 때).
struct TerminalDependencies: Sendable {
    /// 연결을 한 번 시도한다(감지 → 인증 확인 → 플러그인 확인). 실패는 `ConnectionResult.state`에 담긴다.
    var connect: @Sendable () async -> ConnectionResult
    /// 게이트 모드 비밀번호 로그인. 잘못된 자격이면 `HejoError.unauthorized`를 던진다.
    var login: @Sendable (_ provider: String, _ username: String, _ password: String) async throws -> ConnectionResult

    init(
        connect: @escaping @Sendable () async -> ConnectionResult,
        login: @escaping @Sendable (_ provider: String, _ username: String, _ password: String) async throws -> ConnectionResult
    ) {
        self.connect = connect
        self.login = login
    }

    init(connector: HejoConnector) {
        self.init(
            connect: { await connector.connect() },
            login: { provider, username, password in
                try await connector.login(provider: provider, username: username, password: password)
            })
    }
}
