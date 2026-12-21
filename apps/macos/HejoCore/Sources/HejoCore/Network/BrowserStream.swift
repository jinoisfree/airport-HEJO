import Foundation

extension PluginClient {
    /// 한 번의 GET만 담당한다. 재연결 시점과 제어권의 수명은 화면 쪽에서 정한다.
    func screenStream<Frame: Sendable>(
        path: String, proof: String?, maxBytes: Int,
        decode: @escaping @Sendable (Data) throws -> Frame
    ) async throws -> AsyncThrowingStream<Frame, Error> {
        let ndjson = "application/x-ndjson"
        var request = try core.makeRequest(method: "GET", path: path, accept: ndjson)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(proof, forHTTPHeaderField: "X-Hejo-Control")
        try Task.checkCancellation()
        let response: HTTPStream
        do {
            response = try await core.transport.openStream(request)
            try Task.checkCancellation()
            if response.status != 200 {
                // 오류 본문은 계약 코드 확인에만 쓰고 반사된 내용이 앱에 전달되지 않게 한다.
                var body = Data()
                let errorLimit = 64 * 1024
                for try await chunk in response.chunks {
                    body.append(chunk.prefix(errorLimit - body.count))
                    if body.count == errorLimit { break }
                }
                try Task.checkCancellation()
                try Self.checkScreenStatus(HTTPResponse(status: response.status, body: body))
            }
        } catch {
            throw HejoError.fromTransport(error)
        }
        let headers = HTTPResponse(status: response.status, headers: response.headers)
        try Self.requireScreenNoStore(headers)
        let type = headers.header("Content-Type")?.split(separator: ";", omittingEmptySubsequences: false)
            .first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard type == ndjson || type == "application/json" else {
            throw HejoError.decoding("화면 응답 종류 오류")
        }
        let single = type == "application/json"
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let reader = Task {
                do {
                    var line = Data()
                    for try await chunk in response.chunks {
                        var rest = chunk
                        while !rest.isEmpty {
                            try Task.checkCancellation()
                            let end = single ? rest.endIndex : rest.firstIndex(of: 0x0A) ?? rest.endIndex
                            guard end - rest.startIndex <= maxBytes - line.count else {
                                throw HejoError.decoding("화면 응답 크기 초과")
                            }
                            line.append(rest[..<end])
                            guard end != rest.endIndex else { break }
                            continuation.yield(try decode(line))
                            line.removeAll(keepingCapacity: true)
                            rest = rest[(end + 1)...]
                        }
                    }
                    try Task.checkCancellation()
                    if single {
                        // 이전 서버의 JSON은 줄바꿈을 포함할 수 있어 EOF에서 한 번만 읽는다.
                        continuation.yield(try decode(line))
                    } else if !line.isEmpty {
                        throw HejoError.decoding("화면 응답이 도중에 끊겼다")
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: HejoError.fromTransport(error))
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }
}
