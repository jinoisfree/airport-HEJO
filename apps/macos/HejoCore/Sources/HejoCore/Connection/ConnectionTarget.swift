import Foundation

/// 사용자가 정한 Hermes 기준 주소(계약 1.8절). 모든 호출은 이 주소 하나로 보낸다.
///
/// 규칙: `스킴://호스트[:포트]` 형식이고 경로·쿼리·조각·사용자 정보는 없다. 스킴을 생략하면 루프백 호스트는 `http`,
/// 그 밖은 `https`로 본다. 루프백이 아닌 호스트는 `https`만 허용한다(비밀번호·세션 쿠키가 평문으로 가지 않게).
public struct ConnectionTarget: Sendable, Equatable {
    /// 루프백 호스트(Hermes의 `_LOOPBACK_HOST_VALUES`와 같다).
    public static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    /// 기본값: `http://127.0.0.1:9119`(같은 Mac의 루프백 대시보드).
    public static let `default` = ConnectionTarget(baseURL: HermesDiscovery.defaultBaseURL, isLoopback: true)

    public let baseURL: URL
    public let isLoopback: Bool

    private init(baseURL: URL, isLoopback: Bool) {
        self.baseURL = baseURL
        self.isLoopback = isLoopback
    }

    /// 입력 문자열을 규칙대로 해석한다. 규칙에 맞지 않으면 `HejoError.invalidAddress`를 던진다.
    public init(parsing input: String) throws {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw HejoError.invalidAddress("주소가 비어 있다") }

        let hasScheme = trimmed.contains("://")
        guard var components = URLComponents(string: hasScheme ? trimmed : "https://" + trimmed) else {
            throw HejoError.invalidAddress("주소 형식이 아니다")
        }
        if !hasScheme, let host = Self.bareHost(components.host), Self.loopbackHosts.contains(host) {
            components.scheme = "http"
        }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw HejoError.invalidAddress("http 또는 https 주소여야 한다")
        }
        guard let host = Self.bareHost(components.host), !host.isEmpty else { throw HejoError.invalidAddress("호스트가 없다") }
        guard components.user == nil, components.password == nil else {
            throw HejoError.invalidAddress("주소에 사용자 정보를 넣을 수 없다")
        }
        guard components.path.isEmpty || components.path == "/", components.query == nil, components.fragment == nil else {
            throw HejoError.invalidAddress("경로·쿼리·조각 없이 호스트와 포트만 쓴다")
        }
        if let port = components.port, !(1...65535).contains(port) {
            throw HejoError.invalidAddress("포트는 1–65535여야 한다")
        }
        let loopback = Self.loopbackHosts.contains(host)
        if scheme == "http", !loopback {
            throw HejoError.invalidAddress("루프백이 아닌 주소는 https만 쓸 수 있다")
        }

        var normalized = URLComponents()
        normalized.scheme = scheme
        normalized.host = host.contains(":") ? "[\(host)]" : host
        normalized.port = components.port
        guard let url = normalized.url else { throw HejoError.invalidAddress("주소를 만들 수 없다") }
        self.init(baseURL: url, isLoopback: loopback)
    }

    /// `URLComponents.host`는 IPv6에서 대괄호를 포함할 수 있어 벗기고 소문자로 맞춘다.
    private static func bareHost(_ host: String?) -> String? {
        guard var value = host?.lowercased() else { return nil }
        if value.hasPrefix("["), value.hasSuffix("]") { value = String(value.dropFirst().dropLast()) }
        return value
    }

    /// 화면에 보여 줄 `호스트[:포트]`(스킴 제외).
    public var displayAddress: String {
        let host = baseURL.host ?? ""
        let shown = host.contains(":") ? "[\(host)]" : host
        return baseURL.port.map { "\(shown):\($0)" } ?? shown
    }
}
