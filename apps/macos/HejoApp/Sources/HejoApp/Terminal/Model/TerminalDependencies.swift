// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 터미널 화면이 연결을 얻는 방법. 앱 진입점이 `HejoConnector`로 만들거나(`init(connector:)`),
/// 이미 연결해 둔 결과를 돌려주는 클로저를 직접 넘길 수 있다(펫과 연결을 나눠 쓸 때).
struct TerminalDependencies: Sendable {
    // 직접 주입한 연결은 실기기 키체인을 자동 조회하지 않는다.
    var approvalSigner: (any VaultSigner)?
    /// 말로 지시한 푸시의 자동 서명. 앱 진입점만 채운다. 없으면 서명 요청을 다루지 않는다.
    var pushSigning: ApprovalSigning?
    /// 직원 사진 저장소. 없으면 이 기기의 키체인을 쓰는 공용 저장소다. 시험은 메모리 저장소를 넣는다.
    var agentPhotos: AgentPhotoStore?
    /// 연결을 한 번 시도한다(감지 → 인증 확인 → 플러그인 확인). 실패는 `ConnectionResult.state`에 담긴다.
    var connect: @Sendable () async -> ConnectionResult
    /// 게이트 모드 비밀번호 로그인. 잘못된 자격이면 `HejoError.unauthorized`를 던진다.
    var login: @Sendable (_ provider: String, _ username: String, _ password: String) async throws -> ConnectionResult
    /// 지금 서버 주소(스킴 포함). 연결 화면의 입력칸 초기값.
    var currentAddress: @Sendable () -> String
    /// 서버 주소를 바꾼다. 규칙에 맞지 않으면 `HejoError.invalidAddress`를 던지고 아무것도 바꾸지 않는다. 성공하면 새 주소로 연결한 결과를 돌려준다.
    var changeAddress: @Sendable (_ address: String) async throws -> ConnectionResult

    init(
        connect: @escaping @Sendable () async -> ConnectionResult,
        login: @escaping @Sendable (_ provider: String, _ username: String, _ password: String) async throws -> ConnectionResult,
        currentAddress: @escaping @Sendable () -> String = { ConnectionTarget.default.baseURL.absoluteString },
        changeAddress: @escaping @Sendable (_ address: String) async throws -> ConnectionResult = { _ in
            throw HejoError.invalidAddress("이 구성에서는 주소를 바꿀 수 없다")
        }
    ) {
        self.connect = connect
        self.login = login
        self.currentAddress = currentAddress
        self.changeAddress = changeAddress
    }

    init(connector: HejoConnector) {
        self.init(
            connect: { await connector.connect() },
            login: { provider, username, password in
                try await connector.login(provider: provider, username: username, password: password)
            })
    }
}

extension TerminalDependencies {
    /// 사용자가 정한 서버 주소로 연결한다. 주소·커넥터는 `ConnectorProvider`가 들고 있고 로그인 뒤에도 같은 커넥터를 쓴다.
    init(connections: ConnectorProvider) {
        self.init(
            connect: { await connections.connector().connect() },
            login: { provider, username, password in
                try await connections.connector().login(provider: provider, username: username, password: password)
            },
            currentAddress: { connections.currentAddress },
            changeAddress: { address in try await connections.change(to: address).connect() })
        approvalSigner = VaultDeviceSigner()
    }
}
