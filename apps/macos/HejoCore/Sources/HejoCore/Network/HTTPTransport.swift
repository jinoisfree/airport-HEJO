import Foundation

/// 완성된 HTTP 응답.
public struct HTTPResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// 본문이 조각으로 이어지는 HTTP 응답(SSE용). `chunks`는 연결이 끝나면 정상 종료, 끊기면 오류로 끝난다.
public struct HTTPStream: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let chunks: AsyncThrowingStream<Data, Error>

    public init(status: Int, headers: [String: String] = [:], chunks: AsyncThrowingStream<Data, Error>) {
        self.status = status
        self.headers = headers
        self.chunks = chunks
    }
}

/// 네트워크 전송 추상. 실제 구현은 `URLSessionTransport`, 시험은 `URLProtocol` 대역이나 이 프로토콜의 가짜를 주입한다.
/// 구현은 HTTP 응답이 없는 실패를 `HejoError.connectionFailed`(또는 `URLError`)로 던진다.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
    func openStream(_ request: URLRequest) async throws -> HTTPStream
}

/// `URLSession` 기반 전송. 쿠키·캐시를 쓰지 않는다(인증은 요청마다 우리가 명시한 헤더만 쓴다).
public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw HejoError.decoding("HTTP 응답이 아니다")
            }
            return HTTPResponse(status: http.statusCode, headers: Self.headers(of: http), body: data)
        } catch {
            throw HejoError.fromTransport(error)
        }
    }

    public func openStream(_ request: URLRequest) async throws -> HTTPStream {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw HejoError.decoding("HTTP 응답이 아니다")
            }
            let chunks = AsyncThrowingStream<Data, Error> { continuation in
                let task = Task {
                    do {
                        var buffer = Data()
                        for try await byte in bytes {
                            buffer.append(byte)
                            // 바이트마다 yield하면 비싸다. 줄 끝이나 일정 크기마다 넘긴다.
                            if byte == 0x0A || buffer.count >= 4096 {
                                continuation.yield(buffer)
                                buffer.removeAll(keepingCapacity: true)
                            }
                        }
                        if !buffer.isEmpty { continuation.yield(buffer) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: HejoError.fromTransport(error))
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            return HTTPStream(status: http.statusCode, headers: Self.headers(of: http), chunks: chunks)
        } catch {
            throw HejoError.fromTransport(error)
        }
    }

    private static func headers(of response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let k = key as? String, let v = value as? String { result[k] = v }
        }
        return result
    }
}
