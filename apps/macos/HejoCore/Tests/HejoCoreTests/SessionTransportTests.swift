import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 계약 1.8절(응답이 준 새 쿠키를 저장하고 다음 요청부터 쓴다. 로그아웃이나 다시 로그인한 뒤의 늦은 응답은 버린다).

private enum Kind: CaseIterable, Sendable { case send, vault, stream, download }

/// 요청의 종류와 실린 쿠키를 적고, 다음 응답 하나에 정해 둔 `Set-Cookie`를 싣는 가짜 서버.
private final class CookieServer: HTTPTransport, @unchecked Sendable {
    struct Sent: Equatable { var kind: Kind; var cookie: String? }

    private let lock = NSLock()
    private var recorded: [Sent] = []
    private var setCookie: String?
    private var meanwhile: (@Sendable () async throws -> Void)?

    var sent: [Sent] { lock.withLock { recorded } }

    /// `meanwhile`은 요청이 나간 뒤 응답이 오기 전에 일어나는 일이다.
    func next(setCookie: String, meanwhile: (@Sendable () async throws -> Void)? = nil) {
        lock.withLock { (self.setCookie, self.meanwhile) = (setCookie, meanwhile) }
    }

    private func reply(_ kind: Kind, _ request: URLRequest) async throws -> HTTPResponse {
        let (header, meanwhile) = lock.withLock {
            recorded.append(Sent(kind: kind, cookie: request.value(forHTTPHeaderField: "Cookie")))
            defer { (self.setCookie, self.meanwhile) = (nil, nil) }
            return (self.setCookie, self.meanwhile)
        }
        try await meanwhile?()
        return HTTPResponse(status: 200, headers: header.map { ["set-cookie": $0] } ?? [:])
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse { try await reply(.send, request) }
    func sendVault(_ request: URLRequest) async throws -> HTTPResponse { try await reply(.vault, request) }
    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        let response = try await reply(.stream, request)
        return HTTPStream(status: response.status, headers: response.headers, chunks: AsyncThrowingStream { $0.finish() })
    }
    func download(
        _ request: URLRequest, to file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> HTTPResponse { try await reply(.download, request) }
}

/// 다른 서버로 넘기라고 답한다. 넘어간 요청이 오면 시험이 실패한다.
private final class ElsewhereRedirect: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard request.url?.host == "example.com" else {
            Issue.record("다른 서버로 요청을 보냈다")
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        #expect(request.value(forHTTPHeaderField: "Cookie") == "hermes_session_at=old")
        var next = request
        next.url = URL(string: "https://elsewhere.example.com/")!
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": next.url!.absoluteString])!
        client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// 저장에 실패하는 키체인.
private final class FailingStore: CredentialStore, @unchecked Sendable {
    let kept: HermesCredential
    var fails = true
    var saved: HermesCredential?

    init(_ kept: HermesCredential) { self.kept = kept }

    func load() throws -> HermesCredential? { saved ?? kept }
    func save(_ credential: HermesCredential) throws {
        if fails { throw CredentialStoreFailure() }
        saved = credential
    }
    func delete() throws {}
    struct CredentialStoreFailure: Error {}
}

@Suite("로그인 쿠키를 맡는 전송")
struct SessionTransportTests {
    private static let url = URL(string: "https://example.com")!
    private static let old = HermesCredential.sessionCookie("hermes_session_at=old")
    private let server = CookieServer()

    private func session(_ store: any CredentialStore, _ credential: HermesCredential = old) -> SessionTransport {
        SessionTransport(base: server, server: Self.url, credential: credential, store: store)
    }

    /// 앱의 클라이언트처럼 연결할 때의 쿠키를 실은 요청을 보낸다. 돌려주는 값은 응답 상태다.
    @discardableResult
    private static func call(_ kind: Kind, _ transport: any HTTPTransport) async throws -> Int {
        var request = URLRequest(url: url.appendingPathComponent("api"))
        old.apply(to: &request)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-session-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        switch kind {
        case .send: return try await transport.send(request).status
        case .vault: return try await transport.sendVault(request).status
        case .stream: return try await transport.openStream(request).status
        case .download: return try await transport.download(request, to: file, maxBytes: 1024, progress: { _ in }).status
        }
    }

    @Test("어느 요청의 응답이든 새 쿠키를 주면 저장하고, 다음 요청 넷에 싣는다", arguments: Kind.allCases)
    private func renewedCookieReachesEveryRequest(kind: Kind) async throws {
        let store = InMemoryCredentialStore(Self.old)
        let session = session(store)
        server.next(setCookie: "hermes_session_at=new; Max-Age=900; Path=/; HttpOnly; SameSite=lax")
        try await Self.call(kind, session)
        #expect(try store.load() == .sessionCookie("hermes_session_at=new"))
        for next in Kind.allCases { try await Self.call(next, session) }
        #expect(server.sent == [.init(kind: kind, cookie: "hermes_session_at=old")]
            + Kind.allCases.map { .init(kind: $0, cookie: "hermes_session_at=new") })
    }

    @Test("이미 가진 이름의 값만 바꾼다. 처음 보는 이름은 더하지 않고, 응답에 없는 이름은 그대로 둔다")
    func replacesOnlyKnownNames() async throws {
        let credential = HermesCredential.sessionCookie(
            "__Host-hermes_session_at=old; __Host-hermes_session_rt=rt_1; __Host-hermes_session_provider=basic")
        let store = InMemoryCredentialStore(credential)
        server.next(setCookie: "__Host-hermes_session_rt=rt_2; Expires=Fri, 31 Dec 2100 23:59:59 GMT; Path=/; Secure, "
            + "__Host-hermes_session_at=new==; Max-Age=900; Path=/; Secure, other=x; Path=/, hermes_session_at=bare; Path=/")
        try await Self.call(.send, session(store, credential))
        #expect(try store.load() == .sessionCookie(
            "__Host-hermes_session_at=new==; __Host-hermes_session_rt=rt_2; __Host-hermes_session_provider=basic"))
    }

    @Test("지우라는 쿠키로는 바꾸지 않는다", arguments: [
        #"hermes_session_at=""; Max-Age=0; Path=/; HttpOnly"#,
        #"hermes_session_at=""; Path=/"#,
        "hermes_session_at=; Path=/",
        "hermes_session_at=gone; Max-Age=0; Path=/",
        "hermes_session_at=gone; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/",
        #"hermes_session_at=new; Path=/, hermes_session_at=""; Max-Age=0; Path=/app"#,
    ])
    func ignoresDeletedCookies(header: String) async throws {
        let store = InMemoryCredentialStore(Self.old)
        let session = session(store)
        server.next(setCookie: header)
        try await Self.call(.send, session)
        let expected = header.contains("=new") ? "hermes_session_at=new" : "hermes_session_at=old"
        #expect(try store.load() == .sessionCookie(expected))
        try await Self.call(.send, session)
        #expect(server.sent.last?.cookie == expected)
    }

    @Test("로그아웃한 뒤에 온 응답은 지운 로그인을 되살리지 않는다", arguments: Kind.allCases)
    private func lateResponseAfterLogout(kind: Kind) async throws {
        let store = InMemoryCredentialStore(Self.old)
        let session = session(store)
        server.next(setCookie: "hermes_session_at=late; Path=/") { try store.delete() }
        try await Self.call(kind, session)
        #expect(try store.load() == nil)
        try await Self.call(.send, session)
        #expect(server.sent.last?.cookie == "hermes_session_at=old")
    }

    @Test("다시 로그인한 뒤에 온 응답은 새 로그인을 덮지 않는다", arguments: Kind.allCases)
    private func lateResponseAfterLogin(kind: Kind) async throws {
        let store = InMemoryCredentialStore(Self.old)
        let login = HermesCredential.sessionCookie("hermes_session_at=login")
        let session = session(store)
        server.next(setCookie: "hermes_session_at=late; Path=/") { try store.save(login) }
        try await Self.call(kind, session)
        #expect(try store.load() == login)
    }

    @Test("먼저 바뀐 쿠키를 옛 쿠키로 보낸 요청의 응답이 덮지 않는다")
    func lateResponseOfOlderCookie() async throws {
        let store = InMemoryCredentialStore(Self.old)
        let session = session(store)
        let server = server
        server.next(setCookie: "hermes_session_at=late; Path=/") {
            server.next(setCookie: "hermes_session_at=new; Path=/")
            try await Self.call(.send, session)
        }
        try await Self.call(.stream, session)
        #expect(try store.load() == .sessionCookie("hermes_session_at=new"))
        try await Self.call(.send, session)
        #expect(server.sent.map(\.cookie) == ["hermes_session_at=old", "hermes_session_at=old", "hermes_session_at=new"])
    }

    @Test("저장하지 못한 새 쿠키는 쓰지 않는다. 다음 응답에서 저장되면 그때 바뀐다")
    func keepsCurrentCookieWhenSaveFails() async throws {
        let store = FailingStore(Self.old)
        let session = session(store)
        server.next(setCookie: "hermes_session_at=new; Path=/")
        try await Self.call(.send, session)
        store.fails = false
        server.next(setCookie: "hermes_session_at=newer; Path=/")
        try await Self.call(.send, session)
        #expect(store.saved == .sessionCookie("hermes_session_at=newer"))
        try await Self.call(.send, session)
        #expect(server.sent.map(\.cookie) == ["hermes_session_at=old", "hermes_session_at=old", "hermes_session_at=newer"])
    }

    @Test("다른 서버로 넘기는 응답을 따라가지 않아 쿠키가 새지 않는다", arguments: Kind.allCases)
    private func redirectIsNotFollowed(kind: Kind) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ElsewhereRedirect.self]
        let urlSession = URLSession(configuration: configuration)
        defer { urlSession.invalidateAndCancel() }
        let transport = SessionTransport(
            base: URLSessionTransport(session: urlSession), server: Self.url, credential: Self.old,
            store: InMemoryCredentialStore(Self.old))
        #expect(try await Self.call(kind, transport) == 307)
    }
}
