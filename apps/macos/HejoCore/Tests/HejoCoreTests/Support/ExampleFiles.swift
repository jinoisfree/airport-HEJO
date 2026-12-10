import Foundation

@testable import HejoCore

/// `docs/api-examples/`를 읽는 도구. 저장소 최상위는 `#filePath`에서 계산한다(실제 홈·절대 경로에 의존하지 않는다).
enum ExampleFiles {
    /// 저장소 최상위: 이 파일 → Support → HejoCoreTests → Tests → HejoCore → macos → apps → 최상위.
    static let repositoryRoot: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<7 { url.deleteLastPathComponent() }
        return url
    }()

    static let examplesRoot = repositoryRoot.appendingPathComponent("docs/api-examples", isDirectory: true)

    /// 폴더(`hermes` 또는 `plugin`)의 실제 파일 이름들(정렬).
    static func fileNames(in folder: String) throws -> [String] {
        let url = examplesRoot.appendingPathComponent(folder, isDirectory: true)
        return try FileManager.default.contentsOfDirectory(atPath: url.path).filter { !$0.hasPrefix(".") }.sorted()
    }

    static func data(_ folder: String, _ name: String) throws -> Data {
        try Data(contentsOf: examplesRoot.appendingPathComponent(folder).appendingPathComponent(name))
    }

    static func load(_ folder: String, _ name: String) throws -> Example {
        let value = try JSONDecoder().decode(JSONValue.self, from: try data(folder, name))
        guard case .object(let object) = value else { throw ExampleError.notAnObject(name) }
        return Example(folder: folder, name: name, object: object)
    }
}

enum ExampleError: Error {
    case notAnObject(String)
}

/// HTTP 예시 파일 하나(계약 0.3절 형식).
struct Example {
    let folder: String
    let name: String
    let object: [String: JSONValue]

    var method: String { object["method"]?.stringValue ?? "" }
    var path: String { object["path"]?.stringValue ?? "" }
    var status: Int {
        if case .number(let n)? = object["status"] { return Int(n) }
        return -1
    }
    var response: JSONValue { object["response"] ?? .null }
    var request: [String: JSONValue] {
        if case .object(let r)? = object["request"] { return r }
        return [:]
    }
    var headers: [String: String] {
        guard case .object(let h)? = request["headers"] else { return [:] }
        return h.compactMapValues(\.stringValue)
    }
    var query: [String: String] {
        guard case .object(let q)? = request["query"] else { return [:] }
        return q.mapValues(\.queryString)
    }
    var body: JSONValue? { request["body"] }
    var responseHeaders: [String: JSONValue] {
        guard case .object(let h)? = object["response_headers"] else { return [:] }
        return h
    }
    var isSuccess: Bool { (200..<300).contains(status) }

    /// 요청 예시의 헤더로 만든 인증 정보(토큰 헤더 또는 쿠키).
    var credential: HermesCredential? {
        if let token = headers["X-Hermes-Session-Token"] { return .sessionToken(token) }
        if let cookie = headers["Cookie"] { return .sessionCookie(cookie) }
        return nil
    }

    /// 예시 응답을 돌려주는 모의 결과.
    func mockOutcome(streamBody: Data? = nil, chunkSize: Int? = nil) -> MockOutcome {
        var headers: [String: String] = [:]
        for (key, value) in responseHeaders {
            switch value {
            case .string(let s): headers[key] = s
            case .array(let list): headers[key] = list.compactMap(\.stringValue).joined(separator: ", ")
            default: break
            }
        }
        if let streamBody {
            headers["Content-Type"] = "text/event-stream"
            return .response(status: status, headers: headers, body: streamBody, chunkSize: chunkSize)
        }
        switch response {
        case .string(let html):
            headers["Content-Type"] = "text/html"
            return .response(status: status, headers: headers, body: Data(html.utf8))
        case .null:
            return .response(status: status, headers: headers)
        default:
            headers["Content-Type"] = "application/json"
            let body = (try? JSONEncoder().encode(response)) ?? Data()
            return .response(status: status, headers: headers, body: body)
        }
    }
}

extension JSONValue {
    /// 쿼리 문자열 값(숫자 3 → "3", true → "true").
    var queryString: String {
        switch self {
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        case .null: return ""
        default: return ""
        }
    }

    /// `other`가 이 값의 부분집합인가(객체는 `other`의 키가 모두 같은 값으로 있어야 한다. 배열은 길이가 같고 원소마다).
    func contains(subset other: JSONValue) -> Bool {
        switch (self, other) {
        case (.object(let full), .object(let sub)):
            return sub.allSatisfy { key, value in full[key]?.contains(subset: value) ?? false }
        case (.array(let full), .array(let sub)):
            return full.count == sub.count && zip(full, sub).allSatisfy { $0.contains(subset: $1) }
        default:
            return self == other
        }
    }

    /// 사람이 읽을 수 있는 짧은 JSON(실패 메시지용).
    var compactText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? "?"
    }
}

/// 오류 시험용 JSON 인코드 도우미.
func jsonObject(_ pairs: [String: JSONValue]) -> Data {
    (try? JSONEncoder().encode(JSONValue.object(pairs))) ?? Data()
}

struct AnyEncodable: Encodable, @unchecked Sendable {
    let base: any Encodable
    init(_ base: any Encodable) { self.base = base }
    func encode(to encoder: Encoder) throws { try base.encode(to: encoder) }
}

func encodedJSON(_ value: any Encodable) throws -> JSONValue {
    let data = try JSONEncoder().encode(AnyEncodable(value))
    return try JSONDecoder().decode(JSONValue.self, from: data)
}
