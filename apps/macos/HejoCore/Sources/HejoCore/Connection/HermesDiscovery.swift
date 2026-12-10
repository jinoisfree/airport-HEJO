import Foundation

/// Hermes 주소 감지 결과.
public enum DiscoveryResult: Sendable, Equatable {
    /// 연결 가능: 응답했고 로그인 없이 토큰만 있으면 되는 루프백 모드(`auth_required: false`).
    case connectable(HermesStatus)
    /// 인증 필요: 게이트 모드(`auth_required: true`)이거나 상태 점검 자체가 401.
    case authRequired(HermesStatus?)
    /// 연결 실패: 거부·시간 초과·그 밖의 오류. 이유는 `HejoError`로 구별된다(예: `.connectionFailed(.refused)`).
    case failed(HejoError)
}

/// `127.0.0.1:9119`의 Hermes를 `GET /api/status`(공개)로 감지한다.
public struct HermesDiscovery: Sendable {
    public static let defaultHost = "127.0.0.1"
    public static let defaultPort = 9119
    public static let defaultBaseURL = URL(string: "http://\(defaultHost):\(defaultPort)")!

    public let baseURL: URL
    private let transport: any HTTPTransport

    public init(baseURL: URL = HermesDiscovery.defaultBaseURL, transport: any HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.transport = transport
    }

    public func probe() async -> DiscoveryResult {
        let client = HermesClient(baseURL: baseURL, credential: nil, transport: transport)
        do {
            let status = try await client.status()
            return status.authRequired ? .authRequired(status) : .connectable(status)
        } catch let error as HejoError {
            if case .unauthorized = error { return .authRequired(nil) }
            return .failed(error)
        } catch {
            return .failed(.unexpected(String(describing: type(of: error))))
        }
    }
}
