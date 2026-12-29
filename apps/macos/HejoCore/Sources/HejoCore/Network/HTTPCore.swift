import Foundation

/// 요청 만들기·전송·오류 분류를 한곳에 모은 내부 계층. `HermesClient`와 `PluginClient`가 쓴다.
struct HTTPCore: Sendable {
    /// 일반 요청 제한 시간(초).
    static let requestTimeout: TimeInterval = 15
    /// SSE 유휴 제한 시간(초). 서버가 `SSE_KEEPALIVE_SECONDS`(15초)마다 주석 줄을 보내므로 그 몇 배로 둔다.
    static let streamIdleTimeout: TimeInterval = 75
    /// 내려받기 유휴 제한 시간(초): 이 시간 동안 바이트가 하나도 오지 않으면 실패한다.
    static let downloadIdleTimeout: TimeInterval = 60
    /// 내려받기 전체 제한 시간(초). 200 MiB를 느린 연결로 받아도 넉넉한 1시간.
    static let downloadResourceTimeout: TimeInterval = 3600

    let baseURL: URL
    /// 경로 앞에 붙는 마운트 접두(플러그인은 `/api/plugins/hejo_app`, Hermes 표준 API는 빈 문자열).
    let mountPath: String
    /// 연결할 때의 인증. 연결된 뒤 바뀐 쿠키는 `SessionTransport`가 요청에 다시 싣는다.
    let credential: HermesCredential?
    let transport: any HTTPTransport

    typealias Query = [(name: String, value: String?)]

    func makeRequest(
        method: String, path: String, query: Query = [], body: Data? = nil,
        accept: String = "application/json", timeout: TimeInterval = HTTPCore.requestTimeout
    ) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw HejoError.unexpected("잘못된 기본 주소")
        }
        components.percentEncodedPath = (components.percentEncodedPath.trimmingSuffix("/")) + mountPath + path
        let items = query.compactMap { item in item.value.map { URLQueryItem(name: item.name, value: $0) } }
        components.queryItems = items.isEmpty ? nil : items
        // `URLComponents`는 쿼리 값의 `+`를 그대로 두는데 서버(폼 디코딩)는 그것을 공백으로 읽는다(`since=...+09:00` 등). `%2B`로 보낸다.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw HejoError.unexpected("잘못된 요청 주소") }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        credential?.apply(to: &request)
        return request
    }

    /// 요청을 보내고 상태와 상관없이 응답을 그대로 돌려준다. HTTP 응답이 없는 실패만 `HejoError.fromTransport`로 바꿔 던진다.
    func sendRaw(
        method: String, path: String, query: Query = [], body: Data? = nil,
        accept: String = "application/json", timeout: TimeInterval = HTTPCore.requestTimeout
    ) async throws -> HTTPResponse {
        let request = try makeRequest(method: method, path: path, query: query, body: body, accept: accept, timeout: timeout)
        do {
            return try await transport.send(request)
        } catch {
            throw HejoError.fromTransport(error)
        }
    }

    /// 요청을 보내고 2xx가 아니면 계약대로 분류한 `HejoError`를 던진다.
    func execute(
        method: String, path: String, query: Query = [], body: Data? = nil,
        accept: String = "application/json", timeout: TimeInterval = HTTPCore.requestTimeout
    ) async throws -> HTTPResponse {
        let response = try await sendRaw(method: method, path: path, query: query, body: body, accept: accept, timeout: timeout)
        guard (200..<300).contains(response.status) else {
            throw HejoError.classify(status: response.status, body: response.body)
        }
        return response
    }

    func decode<T: Decodable>(_ type: T.Type, from response: HTTPResponse) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: response.body)
        } catch {
            throw HejoError.decoding("\(T.self): \(String(describing: error))")
        }
    }

    func getJSON<T: Decodable>(
        _ type: T.Type, path: String, query: Query = [], timeout: TimeInterval = HTTPCore.requestTimeout
    ) async throws -> T {
        try decode(type, from: try await execute(method: "GET", path: path, query: query, timeout: timeout))
    }

    func sendJSON<T: Decodable, B: Encodable>(
        _ type: T.Type, method: String, path: String, query: Query = [], body: B?,
        timeout: TimeInterval = HTTPCore.requestTimeout
    ) async throws -> T {
        var data: Data?
        if let body { data = try Self.encodeBody(body) }
        return try decode(type, from: try await execute(method: method, path: path, query: query, body: data, timeout: timeout))
    }

    /// 본문 없는 변경 요청(DELETE, 본문 없는 POST).
    func sendJSON<T: Decodable>(_ type: T.Type, method: String, path: String, query: Query = []) async throws -> T {
        try decode(type, from: try await execute(method: method, path: path, query: query))
    }

    static func encodeBody<B: Encodable>(_ body: B) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(body)
        } catch {
            throw HejoError.unexpected("요청 본문을 만들지 못했다")
        }
    }

    /// 스트림을 열고, 2xx가 아니면 본문을 모아 분류한 오류를 던진다.
    func openStream(method: String, path: String, query: Query = []) async throws -> HTTPStream {
        let request = try makeRequest(
            method: method, path: path, query: query, accept: "text/event-stream",
            timeout: HTTPCore.streamIdleTimeout)
        let stream: HTTPStream
        do {
            stream = try await transport.openStream(request)
        } catch {
            throw HejoError.fromTransport(error)
        }
        guard (200..<300).contains(stream.status) else {
            var body = Data()
            do {
                for try await chunk in stream.chunks { body.append(chunk) }
            } catch {
                throw HejoError.fromTransport(error)
            }
            throw HejoError.classify(status: stream.status, body: body)
        }
        return stream
    }
}

extension HTTPCore {
    /// 본문을 `file`에 쓰는 GET. 2xx가 아니면 계약대로 분류한 `HejoError`를 던지고 파일은 남지 않는다. 쓴 바이트 수를 돌려준다.
    func download(
        path: String, query: Query = [], accept: String, to file: URL, maxBytes: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> Int64 {
        let request = try makeRequest(method: "GET", path: path, query: query, accept: accept, timeout: HTTPCore.downloadIdleTimeout)
        let response: HTTPResponse
        do {
            response = try await transport.download(request, to: file, maxBytes: maxBytes, progress: progress)
        } catch {
            throw HejoError.fromTransport(error)
        }
        guard (200..<300).contains(response.status) else {
            throw HejoError.classify(status: response.status, body: response.body)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

extension String {
    fileprivate func trimmingSuffix(_ suffix: Character) -> String {
        var s = self
        while s.last == suffix { s.removeLast() }
        return s
    }
}

/// 경로 조각(id·프로필 이름)을 URL 경로에 넣을 수 있게 퍼센트 인코딩한다. `/`도 인코딩한다.
func pathSegment(_ value: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
}
