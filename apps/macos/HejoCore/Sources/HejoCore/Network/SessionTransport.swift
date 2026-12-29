import Foundation

/// 연결 하나의 로그인 쿠키를 맡는 전송(계약 1.8절). 모든 요청에 지금 쿠키를 싣고, 응답이 준 새 쿠키를 저장한 뒤 다음 요청부터 쓴다.
/// 쿠키 값은 저장소와 요청 헤더에만 쓰고 로그나 오류 글에 남기지 않는다.
actor SessionTransport: HTTPTransport {
    private let base: any HTTPTransport
    private let server: URL
    private let store: any CredentialStore
    private var current: HermesCredential

    /// `credential`은 `store`에서 방금 읽은 값이다.
    init(base: any HTTPTransport, server: URL, credential: HermesCredential, store: any CredentialStore) {
        self.base = base
        self.server = server
        self.current = credential
        self.store = store
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let sent = current
        let response = try await base.send(sent.signing(request))
        renew(sent, with: response.headers)
        return response
    }

    func sendVault(_ request: URLRequest) async throws -> HTTPResponse {
        let sent = current
        let response = try await base.sendVault(sent.signing(request))
        renew(sent, with: response.headers)
        return response
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        let sent = current
        let stream = try await base.openStream(sent.signing(request))
        renew(sent, with: stream.headers)
        return stream
    }

    func download(
        _ request: URLRequest, to file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> HTTPResponse {
        let sent = current
        let response = try await base.download(sent.signing(request), to: file, maxBytes: maxBytes, progress: progress)
        renew(sent, with: response.headers)
        return response
    }

    /// 보낸 쿠키가 지금 쿠키이면서 저장된 쿠키일 때만 바꾼다. 늦게 온 응답이 로그아웃이나 새 로그인을 되돌리지 않는다.
    /// 저장소를 읽거나 쓰지 못하면 바꾸지 않는다. 옛 쿠키를 받은 서버가 다음 응답에 다시 준다.
    private func renew(_ sent: HermesCredential, with headers: [String: String]) {
        let fresh = sent.replacingValues(with: HermesCredential.cookies(in: headers, from: server))
        guard fresh != sent, sent == current, (try? store.load()) == sent, (try? store.save(fresh)) != nil else { return }
        current = fresh
    }
}

extension HermesCredential {
    /// 응답 헤더가 준 쿠키. 지우라는 쿠키(빈 값이나 지난 만료)는 뺀다. Hermes는 빈 값을 `""`로 보낸다.
    static func cookies(in headers: [String: String], from server: URL) -> [HTTPCookie] {
        let header = HTTPResponse(status: 200, headers: headers).header("Set-Cookie") ?? ""
        return HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: server).filter { cookie in
            !["", "\"\""].contains(cookie.value) && cookie.expiresDate.map { $0 > Date() } ?? true
        }
    }

    fileprivate func signing(_ request: URLRequest) -> URLRequest {
        var request = request
        apply(to: &request)
        return request
    }

    /// 이미 가진 이름의 값만 바꾼다. 처음 보는 이름은 더하지 않는다.
    fileprivate func replacingValues(with cookies: [HTTPCookie]) -> HermesCredential {
        guard case .sessionCookie(let header) = self else { return self }
        let values = Dictionary(cookies.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
        return .sessionCookie(header.components(separatedBy: "; ").map { pair in
            let name = String(pair.prefix { $0 != "=" })
            return values[name].map { "\(name)=\($0)" } ?? pair
        }.joined(separator: "; "))
    }
}
