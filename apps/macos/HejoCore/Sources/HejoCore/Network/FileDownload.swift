import Foundation

/// 내려받는 본문을 파일 하나에 이어 쓴다. 상한을 넘는 조각은 쓰지 않고 `DownloadLimitExceeded`를 던진다.
/// 만들 때 파일을 새로 만들고(있으면 비운다), 실패하면 `discard()`가 지운다.
final class DownloadFileWriter: @unchecked Sendable {
    private let file: URL
    private let maxBytes: Int64
    private let handle: FileHandle
    private(set) var written: Int64 = 0
    private var closed = false

    init(file: URL, maxBytes: Int64) throws {
        self.file = file
        self.maxBytes = maxBytes
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw HejoError.unexpected("내려받을 파일을 만들지 못했다")
        }
        handle = try FileHandle(forWritingTo: file)
    }

    func append(_ data: Data) throws {
        guard written + Int64(data.count) <= maxBytes else { throw DownloadLimitExceeded(limit: maxBytes) }
        try handle.write(contentsOf: data)
        written += Int64(data.count)
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? handle.close()
    }

    func discard() {
        close()
        try? FileManager.default.removeItem(at: file)
    }
}

/// `URLSession` 데이터 작업의 본문을 파일에 바로 쓰는 대리자. 내려받기 하나에 하나씩 만든다.
/// 2xx가 아니면 파일을 만들지 않고 오류 본문(최대 1 MiB)을 모아 돌려준다.
final class FileDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let errorBodyLimit = 1 << 20

    private let lock = NSLock()
    private let file: URL
    private let maxBytes: Int64
    private let progress: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<HTTPResponse, Error>?
    private var task: URLSessionDataTask?
    private var cancelled = false
    private var response: HTTPURLResponse?
    private var writer: DownloadFileWriter?
    private var errorBody = Data()
    private var failure: Error?

    init(file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.file = file
        self.maxBytes = maxBytes
        self.progress = progress
    }

    func run(session: URLSession, request: URLRequest) async throws -> HTTPResponse {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            let task = session.dataTask(with: request)
            self.task = task
            lock.unlock()
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    /// 첫 실패만 남긴다.
    private func fail(_ error: Error) {
        if failure == nil { failure = error }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let http = response as? HTTPURLResponse else {
            fail(HejoError.decoding("HTTP 응답이 아니다"))
            completionHandler(.cancel)
            return
        }
        self.response = http
        if (200..<300).contains(http.statusCode) {
            if http.expectedContentLength > maxBytes {
                fail(DownloadLimitExceeded(limit: maxBytes))
                completionHandler(.cancel)
                return
            }
            do {
                writer = try DownloadFileWriter(file: file, maxBytes: maxBytes)
            } catch {
                fail(error)
                completionHandler(.cancel)
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard failure == nil else { lock.unlock(); return }
        if let writer {
            do {
                try writer.append(data)
                let written = writer.written
                lock.unlock()
                progress(written)
            } catch {
                fail(error)
                lock.unlock()
                dataTask.cancel()
            }
            return
        }
        if errorBody.count < Self.errorBodyLimit { errorBody.append(data.prefix(Self.errorBodyLimit - errorBody.count)) }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let result: Result<HTTPResponse, Error>
        if let failure {
            writer?.discard()
            result = .failure(failure)
        } else if let error {
            writer?.discard()
            result = .failure(HejoError.fromTransport(error))
        } else if let response {
            writer?.close()
            let body = writer == nil ? errorBody : Data()
            result = .success(HTTPResponse(
                status: response.statusCode, headers: URLSessionTransport.headers(of: response), body: body))
        } else {
            result = .failure(HejoError.decoding("HTTP 응답이 아니다"))
        }
        lock.unlock()
        continuation?.resume(with: result)
    }
}
