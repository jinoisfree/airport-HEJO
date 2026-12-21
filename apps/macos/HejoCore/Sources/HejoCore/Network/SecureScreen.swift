import Foundation
import ImageIO

/// 한 기기에서 하나의 화면 요청을 조작하는 동안에만 보유한다.
public struct SecureScreenControl: Sendable, CustomStringConvertible, CustomReflectable {
    private let id: String
    private let proof: String

    public init(id: String) {
        self.id = id
        proof = Self.makeProof()
    }

    static func makeProof() -> String {
        var random = SystemRandomNumberGenerator()
        return (0..<32).map { _ in
            String(format: "%02x", UInt8.random(in: .min ... .max, using: &random))
        }.joined()
    }

    public var description: String { "SecureScreenControl" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    func header(for requestID: String) throws -> String {
        guard id.utf8.elementsEqual(requestID.utf8), SecureScreenFrame.validID(id), id != ".", id != ".." else {
            throw HejoError.invalidRequest(ServerMessage(message: "보안 입력 식별자 형식 오류"))
        }
        return proof
    }
}

/// 현재 탭의 화면을 받거나, 출처 변경 시 화면과 입력을 잠그고 확인을 기다린다.
public enum SecureScreenState: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    case waiting
    case preview(SecureScreenPreview)
    case confirm(origin: String, confirmationID: String)
    case frame(SecureScreenFrame)

    public var description: String { "SecureScreenState" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    /// 출처만 허용한다. DNS 및 실제 연결 대상 검사는 중계기가 맡는다.
    private static func isValidOrigin(_ origin: String) -> Bool {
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

    // 모르는 필드도 allKeys에 포함해 확인 응답과 화면 응답이 섞이면 거부한다.
    private struct Key: CodingKey, ExpressibleByStringLiteral {
        let stringValue: String
        var intValue: Int? { nil }
        init?(intValue: Int) { return nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init(stringLiteral value: String) { self.stringValue = value }
    }

    private struct Response: Decodable {
        let state: SecureScreenState

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            let invalid = HejoError.decoding("전용 인증 화면 형식 오류")
            let kind = fields.contains("state") ? try fields.decode(String.self, forKey: "state") : nil
            if kind == "waiting" {
                guard fields.allKeys.count == 1 else { throw invalid }
                state = .waiting
                return
            }
            let origin = try fields.decode(String.self, forKey: "origin")
            guard validDocumentOrigin(origin) else { throw invalid }
            if kind == "confirm" {
                guard fields.allKeys.count == 3 else { throw invalid }
                let id = try fields.decode(String.self, forKey: "confirmation_id")
                guard SecureScreenFrame.validID(id) else { throw invalid }
                state = .confirm(origin: origin, confirmationID: id)
                return
            }
            let scroll = try ScreenScroll.decode(decoder)
            guard fields.allKeys.count == (scroll == nil ? 5 : 7),
                  kind == nil || (kind == "preview" && scroll == nil) else { throw invalid }
            let id: String?
            if kind == nil {
                let frameID = try fields.decode(String.self, forKey: "frame_id")
                guard SecureScreenFrame.validID(frameID) else { throw invalid }
                id = frameID
            } else {
                id = nil
            }
            let width = try fields.decode(Double.self, forKey: "width")
            let height = try fields.decode(Double.self, forKey: "height")
            let png = try fields.decode(Data.self, forKey: "png")
            guard let preview = SecureScreenPreview.decode(png, width: width, height: height, origin: origin)
            else { throw invalid }
            if let id {
                state = .frame(SecureScreenFrame(frameID: id, preview: preview, scroll: scroll))
            } else {
                state = .preview(preview)
            }
        }
    }

    fileprivate static let maxBytes = 32 * 1024 * 1024

    fileprivate static func decode(_ body: Data, allowsScroll: Bool) throws -> Self {
        guard body.count <= maxBytes, let response = try? JSONDecoder().decode(Response.self, from: body) else {
            throw HejoError.decoding("전용 인증 화면 형식 오류")
        }
        if !allowsScroll, case .frame(let frame) = response.state, frame.scrollID != nil {
            throw HejoError.decoding("스크롤이 허용되지 않은 화면")
        }
        return response.state
    }
}

/// 전용 인증 화면 한 장. 식별자와 그림은 메모리에서만 다룬다.
public struct SecureScreenFrame: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public let frameID: String
    public let preview: SecureScreenPreview
    let scroll: ScreenScroll?
    public var scrollID: String? { scroll?.id }
    public var scrollSeq: Int? { scroll?.seq }
    public var png: Data { preview.png }
    public var width: Int { preview.width }
    public var height: Int { preview.height }
    public var origin: String { preview.origin }

    public var description: String { "SecureScreenFrame" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && SecureInputRequest.isPrintable(id)
            && !id.unicodeScalars.contains(where: { $0.properties.isWhitespace })
    }
}

/// 입력 권한 없이 표시할 수 있는 검증된 인증 화면. 메모리에서만 다룬다.
public struct SecureScreenPreview: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public let png: Data
    public let width: Int
    public let height: Int
    public let origin: String

    public var description: String { "SecureScreenPreview" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    // 디코딩 전에 앱이 다룰 이미지와 픽셀 메모리에 상한을 둔다.
    private static let maxPixels = 8192 * 4320

    fileprivate static func decode(_ png: Data, width: Double, height: Double, origin: String) -> Self? {
        guard let size = SecureInputPNG.size(png),
              size.width <= maxPixels / size.height,
              width == Double(size.width), height == Double(size.height),
              png.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]),
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              image.width == size.width, image.height == size.height else { return nil }
        return Self(png: png, width: size.width, height: size.height, origin: origin)
    }
}

extension PluginClient {
    public func secureInputScreen(id: String, control: SecureScreenControl) async throws -> SecureScreenFrame {
        guard case .frame(let frame) = try await secureInputScreenState(id: id, control: control) else {
            throw HejoError.decoding("전용 인증 화면이 준비되지 않았다")
        }
        return frame
    }

    public func secureInputScreenState(id: String, control: SecureScreenControl) async throws -> SecureScreenState {
        let body = try await sendScreen(id: id, body: nil, control: control)
        try Task.checkCancellation()
        return try SecureScreenState.decode(body, allowsScroll: false)
    }

    public func secureScreenStream(
        id: String, control: SecureScreenControl
    ) async throws -> AsyncThrowingStream<SecureScreenState, Error> {
        try await screenStream(path: screenPath(id), proof: control.header(for: id),
                               maxBytes: SecureScreenState.maxBytes, decode: SecureScreenState.decode)
    }

    public func approveSecureScreen(id: String, confirmationID: String, control: SecureScreenControl) async throws {
        guard SecureScreenFrame.validID(confirmationID) else {
            throw HejoError.invalidRequest(ServerMessage(message: "출처 확인 식별자 형식 오류"))
        }
        try await postScreen(id: id, payload: ["confirmation_id": .string(confirmationID)], control: control)
    }

    public func submitSecureScreen(
        id: String, scrollID: String, scrollSeq: Int, scroll: Int, x: Double, y: Double, control: SecureScreenControl
    ) async throws {
        let payload = try ScreenScroll.payload(id: scrollID, seq: scrollSeq, scroll: scroll, x: x, y: y)
        try await postScreen(id: id, payload: payload, control: control)
    }

    public func submitSecureScreen(id: String, frameID: String, scroll: Int, control: SecureScreenControl) async throws {
        try await applyScreen(id: id, frameID: frameID, fields: ["scroll": BrowserPreviewInput.scrollValue(scroll)], control: control)
    }

    public func submitSecureScreen(
        id: String, frameID: String, scroll: Int, x: Double, y: Double, control: SecureScreenControl
    ) async throws {
        try await applyScreen(id: id, frameID: frameID,
                              fields: BrowserPreviewInput.scroll(scroll, x: x, y: y).fields(), control: control)
    }

    public func submitSecureScreen(id: String, frameID: String, x: Double, y: Double, control: SecureScreenControl) async throws {
        try await applyScreen(id: id, frameID: frameID, fields: BrowserPreviewInput.position(x: x, y: y), control: control)
    }

    public func submitSecureScreen(id: String, frameID: String, text: String, control: SecureScreenControl) async throws {
        try await applyScreen(id: id, frameID: frameID, fields: BrowserPreviewInput.text(text).fields(), control: control)
    }

    public func submitSecureScreen(id: String, frameID: String, key: String, control: SecureScreenControl) async throws {
        try await applyScreen(id: id, frameID: frameID, fields: BrowserPreviewInput.key(key).fields(), control: control)
    }

    private func applyScreen(id: String, frameID: String, fields: [String: JSONValue], control: SecureScreenControl) async throws {
        guard SecureScreenFrame.validID(frameID) else {
            throw HejoError.invalidRequest(ServerMessage(message: "화면 식별자 형식 오류"))
        }
        var payload = fields
        payload["frame_id"] = .string(frameID)
        try await postScreen(id: id, payload: payload, control: control)
    }

    private func postScreen(id: String, payload: [String: JSONValue], control: SecureScreenControl) async throws {
        let body = try await sendScreen(id: id, body: HTTPCore.encodeBody(payload), control: control)
        try Self.requireInputApplied(body)
    }

    static func requireInputApplied(_ body: Data) throws {
        guard (try? JSONDecoder().decode([String: Bool].self, from: body)) == ["applied": true] else {
            throw HejoError.decoding("화면 입력 응답 형식 오류")
        }
    }

    private func screenPath(_ id: String) -> String {
        "/secure-inputs/\(pathSegment(id))/screen"
    }

    private func sendScreen(id: String, body: Data?, control: SecureScreenControl) async throws -> Data {
        let response = try await sendSecureInput(
            method: body == nil ? "GET" : "POST", path: screenPath(id), body: body,
            proof: control.header(for: id))
        try Self.requireScreenNoStore(response)
        return response.body
    }

    static func requireScreenNoStore(_ response: HTTPResponse) throws {
        guard response.header("Cache-Control")?.lowercased().split(separator: ",").contains(where: {
            $0.trimmingCharacters(in: .whitespaces) == "no-store"
        }) == true else { throw HejoError.decoding("화면 캐시 정책 오류") }
    }

    static func checkScreenStatus(_ response: HTTPResponse) throws {
        guard response.status == 200 else {
            // 서버가 본문을 오류 메시지나 상세에 반사해도 앱 오류에는 계약 코드만 남긴다.
            let code = HejoError.parseMessage(from: response.body).code
            switch (response.status, code) {
            case (400, "invalid_request"):
                throw HejoError.invalidRequest(ServerMessage(code: code))
            case (409, "secure_input_stale"), (409, "secure_input_unconfirmed"),
                 (409, "preview_stale"), (409, "keypad_not_found"):
                throw HejoError.conflict(.other, ServerMessage(code: code))
            case (404, "secure_input_not_found"):
                throw HejoError.http(status: 404, ServerMessage(code: "secure_input_not_found"))
            default:
                throw HejoError.classify(status: response.status, body: Data())
            }
        }
    }
}
