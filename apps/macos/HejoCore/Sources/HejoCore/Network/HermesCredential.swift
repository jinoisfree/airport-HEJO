import Foundation

/// Hermes 웹앱에 보내는 인증. 값은 비밀이므로 `description`·로그에 노출하지 않는다.
public enum HermesCredential: Sendable, Equatable, Codable {
    /// 비밀번호 로그인(게이트 모드) 응답의 쿠키를 `이름=값; 이름=값` 형태로 이은 `Cookie` 헤더 값.
    case sessionCookie(String)

    /// 요청에 인증 헤더를 붙인다.
    func apply(to request: inout URLRequest) {
        switch self {
        case .sessionCookie(let cookie):
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
    }
}

extension HermesCredential: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .sessionCookie: return "HermesCredential.sessionCookie(<redacted>)"
        }
    }
    public var debugDescription: String { description }
}
