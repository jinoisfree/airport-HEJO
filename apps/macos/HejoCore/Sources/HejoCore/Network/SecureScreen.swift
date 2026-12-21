import Foundation
import ImageIO

/// 시작과 출처 확인 단계에는 화면이나 입력 권한이 없다.
public enum SecureScreenState: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    case start
    case confirm(origin: String, confirmationID: String)
    case frame(SecureScreenFrame)

    public var description: String { "SecureScreenState" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    /// 출처만 허용한다. DNS 및 실제 연결 대상 검사는 중계기가 맡는다.
    public static func isValidOrigin(_ origin: String) -> Bool {
        let scheme = "https://"
        guard origin.hasPrefix(scheme), origin.utf8.count <= scheme.utf8.count + 253 else { return false }
        let labels = origin.dropFirst(scheme.count).split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let suffix = labels.last?.lowercased(),
              !suffix.allSatisfy(\.isNumber), !(suffix.hasPrefix("0x") && suffix.dropFirst(2).allSatisfy(\.isHexDigit)),
              !["localhost", "local", "internal", "lan", "home", "arpa", "onion"].contains(suffix)
        else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
            label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private static func validDocumentOrigin(_ origin: String) -> Bool {
        if isValidOrigin(origin) { return true }
        guard let colon = origin.lastIndex(of: ":"), isValidOrigin(String(origin[..<colon])) else { return false }
        let raw = origin[origin.index(after: colon)...]
        guard let port = UInt16(raw), port != 0, port != 443 else { return false }
        return String(port) == raw
    }

    fileprivate static func decode(_ body: Data) -> Self? {
        guard body.count <= 32 * 1024 * 1024,
              case .object(let fields)? = try? JSONDecoder().decode(JSONValue.self, from: body) else { return nil }
        if fields == ["state": .string("start")] { return .start }
        guard case .string(let origin)? = fields["origin"], validDocumentOrigin(origin) else { return nil }
        if fields["state"] == .string("confirm"), fields.count == 3,
           case .string(let id)? = fields["confirmation_id"], SecureScreenFrame.validID(id) {
            return .confirm(origin: origin, confirmationID: id)
        }
        guard let frame = SecureScreenFrame.decode(fields, origin: origin) else { return nil }
        return .frame(frame)
    }
}

/// 전용 인증 화면 한 장. 식별자와 그림은 메모리에서만 다룬다.
public struct SecureScreenFrame: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public let frameID: String
    public let png: Data
    public let width: Int
    public let height: Int
    public let origin: String

    public var description: String { "SecureScreenFrame" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    // 디코딩 전에 앱이 다룰 이미지와 픽셀 메모리에 상한을 둔다.
    private static let maxPixels = 8192 * 4320

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && SecureInputRequest.isPrintable(id)
            && !id.unicodeScalars.contains(where: { $0.properties.isWhitespace })
    }

    fileprivate static func decode(_ fields: [String: JSONValue], origin: String) -> Self? {
        guard fields.count == 5,
              case .string(let id)? = fields["frame_id"], validID(id),
              case .string(let encoded)? = fields["png"],
              let png = Data(base64Encoded: encoded), let size = SecureInputPNG.size(png),
              size.width <= maxPixels / size.height,
              fields["width"] == .number(Double(size.width)),
              fields["height"] == .number(Double(size.height)),
              png.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]),
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              image.width == size.width, image.height == size.height else { return nil }
        return Self(frameID: id, png: png, width: size.width, height: size.height, origin: origin)
    }
}

extension PluginClient {
    public func secureInputScreen(id: String) async throws -> SecureScreenFrame {
        guard case .frame(let frame) = try await secureInputScreenState(id: id) else {
            throw HejoError.decoding("전용 인증 화면이 준비되지 않았다")
        }
        return frame
    }

    public func secureInputScreenState(id: String) async throws -> SecureScreenState {
        let body = try await sendScreen(id: id, body: nil)
        guard let state = SecureScreenState.decode(body) else {
            throw HejoError.decoding("전용 인증 화면 형식 오류")
        }
        return state
    }

    public func startSecureScreen(id: String, origin: String) async throws {
        guard SecureScreenState.isValidOrigin(origin) else {
            throw HejoError.invalidRequest(ServerMessage(message: "공개 HTTPS 출처가 필요하다"))
        }
        try await postScreen(id: id, payload: ["start": .string(origin)])
    }

    public func approveSecureScreen(id: String, confirmationID: String) async throws {
        guard SecureScreenFrame.validID(confirmationID) else {
            throw HejoError.invalidRequest(ServerMessage(message: "출처 확인 식별자 형식 오류"))
        }
        try await postScreen(id: id, payload: ["confirmation_id": .string(confirmationID)])
    }

    public func submitSecureScreen(id: String, frameID: String, scroll: Int) async throws {
        guard (-800...800).contains(scroll), scroll != 0 else {
            throw HejoError.invalidRequest(ServerMessage(message: "스크롤 거리가 범위를 벗어났다"))
        }
        try await applyScreen(id: id, frameID: frameID, fields: ["scroll": .number(Double(scroll))])
    }

    public func submitSecureScreen(id: String, frameID: String, x: Double, y: Double) async throws {
        guard (0..<1).contains(x), (0..<1).contains(y) else {
            throw HejoError.invalidRequest(ServerMessage(message: "화면 좌표가 범위를 벗어났다"))
        }
        try await applyScreen(id: id, frameID: frameID, fields: ["x": .number(x), "y": .number(y)])
    }

    public func submitSecureScreen(id: String, frameID: String, text: String) async throws {
        guard SecureInputRequest.isValidValue(text, mode: .text) else {
            throw HejoError.invalidRequest(ServerMessage(message: "제어 문자 없는 1~64자만 입력할 수 있다"))
        }
        try await applyScreen(id: id, frameID: frameID, fields: ["text": .string(text)])
    }

    private func applyScreen(id: String, frameID: String, fields: [String: JSONValue]) async throws {
        guard SecureScreenFrame.validID(frameID) else {
            throw HejoError.invalidRequest(ServerMessage(message: "화면 식별자 형식 오류"))
        }
        var payload = fields
        payload["frame_id"] = .string(frameID)
        try await postScreen(id: id, payload: payload)
    }

    private func postScreen(id: String, payload: [String: JSONValue]) async throws {
        let body = try await sendScreen(id: id, body: HTTPCore.encodeBody(payload))
        guard (try? JSONDecoder().decode([String: Bool].self, from: body)) == ["applied": true] else {
            throw HejoError.decoding("전용 인증 화면 입력 응답 형식 오류")
        }
    }

    private func sendScreen(id: String, body: Data?) async throws -> Data {
        guard SecureScreenFrame.validID(id), id != ".", id != ".." else {
            throw HejoError.invalidRequest(ServerMessage(message: "보안 입력 식별자 형식 오류"))
        }
        let response = try await sendSecureInput(
            method: body == nil ? "GET" : "POST", path: "/secure-inputs/\(pathSegment(id))/screen", body: body)
        guard response.status == 200 else {
            // 서버가 본문을 오류 메시지나 상세에 반사해도 앱 오류에는 계약 코드만 남긴다.
            let code = HejoError.parseMessage(from: response.body).code
            switch (response.status, code) {
            case (400, "invalid_request"):
                throw HejoError.invalidRequest(ServerMessage(code: code))
            case (409, "secure_input_stale"), (409, "secure_input_unconfirmed"):
                throw HejoError.conflict(.other, ServerMessage(code: code))
            case (404, "secure_input_not_found"):
                throw HejoError.http(status: 404, ServerMessage(code: "secure_input_not_found"))
            default:
                throw HejoError.classify(status: response.status, body: Data())
            }
        }
        guard response.header("Cache-Control")?.lowercased().split(separator: ",").contains(where: {
            $0.trimmingCharacters(in: .whitespaces) == "no-store"
        }) == true else { throw HejoError.decoding("전용 인증 화면 캐시 정책 오류") }
        return response.body
    }
}
