import Foundation

/// Hermes 웹앱에 보내는 인증. 값은 비밀이므로 `description`·로그에 노출하지 않는다.
public enum HermesCredential: Sendable, Equatable, Codable {
    /// 루프백 모드: 페이지 HTML에서 읽은 세션 토큰(`X-Hermes-Session-Token`).
    case sessionToken(String)
    /// 게이트 모드: 로그인 응답의 쿠키를 `이름=값; 이름=값` 형태로 이은 `Cookie` 헤더 값.
    case sessionCookie(String)

    /// 요청에 인증 헤더를 붙인다.
    func apply(to request: inout URLRequest) {
        switch self {
        case .sessionToken(let token):
            request.setValue(token, forHTTPHeaderField: "X-Hermes-Session-Token")
        case .sessionCookie(let cookie):
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
    }
}

extension HermesCredential: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .sessionToken: return "HermesCredential.sessionToken(<redacted>)"
        case .sessionCookie: return "HermesCredential.sessionCookie(<redacted>)"
        }
    }
    public var debugDescription: String { description }
}
