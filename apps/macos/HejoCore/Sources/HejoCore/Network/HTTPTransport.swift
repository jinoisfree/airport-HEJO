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
/// 구현은 HTTP 응답이 없는 실패를 `HejoError.connectionFailed`(또는 `URLError`)로 던지고, 리디렉션을 따르지 않는다.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
    /// 비밀 값이나 개인 자료를 본문에 싣는 요청. `send`와 같지만 실패를 바꾸지 않고 그대로 던진다(금고는 시간 초과를 따로 알린다).
    func sendVault(_ request: URLRequest) async throws -> HTTPResponse
    func openStream(_ request: URLRequest) async throws -> HTTPStream
    /// 본문을 메모리에 모으지 않고 `file`에 조각으로 쓴다(앱 압축 파일 내려받기). 2xx일 때만 파일을 만들고,
    /// 2xx가 아니면 파일을 만들지 않고 오류 본문을 `HTTPResponse.body`로 돌려준다.
    /// 본문이 `maxBytes`를 넘거나 `Content-Length`가 `maxBytes`보다 크면 받기를 멈추고 `DownloadLimitExceeded`를 던진다.
    /// `progress`는 지금까지 쓴 바이트 수로 불린다(어느 스레드에서든).
    func download(
        _ request: URLRequest, to file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> HTTPResponse
}

/// 내려받는 본문이 허용한 크기를 넘었다(받던 것은 멈췄다).
public struct DownloadLimitExceeded: Error, Sendable, Equatable {
    public let limit: Int64
    public init(limit: Int64) { self.limit = limit }
}

extension HTTPTransport {
    public func sendVault(_ request: URLRequest) async throws -> HTTPResponse { try await send(request) }

    /// 기본 구현: `openStream`의 조각을 파일에 쓴다(시험용 전송이 따로 구현하지 않아도 된다).
    public func download(
        _ request: URLRequest, to file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> HTTPResponse {
        let stream = try await openStream(request)
        guard (200..<300).contains(stream.status) else {
            var body = Data()
            for try await chunk in stream.chunks { body.append(chunk) }
            return HTTPResponse(status: stream.status, headers: stream.headers, body: body)
        }
        let announced = HTTPResponse(status: stream.status, headers: stream.headers).header("Content-Length").flatMap { Int64($0) }
        if let announced, announced > maxBytes { throw DownloadLimitExceeded(limit: maxBytes) }
        let writer = try DownloadFileWriter(file: file, maxBytes: maxBytes)
        do {
            for try await chunk in stream.chunks {
                try writer.append(chunk)
                progress(writer.written)
            }
        } catch {
            writer.discard()
            throw HejoError.fromTransport(error)
        }
        writer.close()
        return HTTPResponse(status: stream.status, headers: stream.headers)
    }
}

/// `URLSession` 기반 전송. 쿠키·캐시를 쓰지 않는다(인증은 요청마다 우리가 명시한 헤더만 쓴다).
public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    /// 모든 요청이 쓴다. `URLSession`은 리디렉션을 따를 때 우리가 실은 `Cookie`와 본문을 다른 주소에도 보낸다.
    private class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// 화면은 큰 그림 레코드가 계속 오므로 바이트 단위로 순회하지 않는다.
    /// 세션 하나에 작업 하나만 두며 chunks는 기본 직렬 대리자 큐에서만 읽고 쓴다.
    private final class ScreenDelegate: NoRedirect, URLSessionDataDelegate, @unchecked Sendable {
        let response: AsyncThrowingStream<HTTPStream, Error>.Continuation
        private var chunks: AsyncThrowingStream<Data, Error>.Continuation?

        init(response: AsyncThrowingStream<HTTPStream, Error>.Continuation) {
            self.response = response
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse, chunks == nil else {
                self.response.finish(throwing: HejoError.decoding("HTTP 응답 형식 오류"))
                completionHandler(.cancel)
                return
            }
            let (stream, output) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(512))
            output.onTermination = { [weak dataTask] _ in dataTask?.cancel() }
            chunks = output
            self.response.yield(HTTPStream(status: http.statusCode, headers: URLSessionTransport.headers(of: http),
                                           chunks: stream))
            self.response.finish()
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard let chunks else { return }
            // 수신 대기열은 최대 2 MiB. 일부만 버리고 다음 그림과 합치지 않는다.
            var rest = data
            while !rest.isEmpty {
                let part = rest.prefix(4096)
                guard case .enqueued = chunks.yield(Data(part)) else {
                    chunks.finish(throwing: URLError(.dataLengthExceedsMaximum))
                    dataTask.cancel()
                    return
                }
                rest = rest.dropFirst(part.count)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let chunks {
                chunks.finish(throwing: error)
            } else {
                response.finish(throwing: error ?? URLError(.badServerResponse))
            }
        }
    }

    private func openScreenStream(_ request: URLRequest) async throws -> HTTPStream {
        try Task.checkCancellation()
        let (stream, output) = AsyncThrowingStream<HTTPStream, Error>.makeStream()
        let configuration = session.configuration
        configuration.urlCache = nil
        let screen = URLSession(configuration: configuration, delegate: ScreenDelegate(response: output), delegateQueue: nil)
        let task = screen.dataTask(with: request)
        defer { screen.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            task.resume()
            var iterator = stream.makeAsyncIterator()
            let response = try await iterator.next()
            try Task.checkCancellation()
            guard let response else { throw URLError(.badServerResponse) }
            return response
        } onCancel: {
            task.cancel()
        }
    }

    public func sendVault(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return HTTPResponse(status: http.statusCode, headers: Self.headers(of: http), body: data)
    }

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
            return try await sendVault(request)
        } catch {
            throw HejoError.fromTransport(error)
        }
    }

    public func openStream(_ request: URLRequest) async throws -> HTTPStream {
        do {
            if request.value(forHTTPHeaderField: "Accept") == ScreenRecordParser.mediaType {
                return try await openScreenStream(request)
            }
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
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
                                // 일부 바이트를 버린 채 다음 그림과 합치지 않는다.
                                switch continuation.yield(buffer) {
                                case .enqueued: break
                                case .terminated: return
                                default: throw URLError(.dataLengthExceedsMaximum)
                                }
                                buffer.removeAll(keepingCapacity: true)
                            }
                        }
                        if !buffer.isEmpty, case .dropped = continuation.yield(buffer) {
                            throw URLError(.dataLengthExceedsMaximum)
                        }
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

    /// 내려받기는 이 전송의 설정(시험의 `URLProtocol` 대역 포함)을 복사한 전용 세션으로 한다. 대리자가 조각을 파일에 바로 쓴다.
    public func download(
        _ request: URLRequest, to file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> HTTPResponse {
        let configuration = session.configuration
        configuration.timeoutIntervalForResource = HTTPCore.downloadResourceTimeout
        let delegate = FileDownloadDelegate(file: file, maxBytes: maxBytes, progress: progress)
        let downloadSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { downloadSession.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await delegate.run(session: downloadSession, request: request)
        } onCancel: {
            delegate.cancel()
        }
    }

    static func headers(of response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let k = key as? String, let v = value as? String { result[k] = v }
        }
        return result
    }
}

extension FileDownloadDelegate {
    /// 내려받기도 리디렉션을 따르지 않는다.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
