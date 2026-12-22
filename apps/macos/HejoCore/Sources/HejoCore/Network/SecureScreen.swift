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

    /// 그림 검사 전의 응답. 레코드 헤더(`kind`·`image`)와 단건 JSON(`png`)을 함께 읽는다.
    private struct Response: Decodable {
        enum Parsed {
            case skip
            case state(SecureScreenState)
            case picture(frameID: String?, width: Double, height: Double, origin: String,
                         png: Data?, image: ScreenImageFormat?, scroll: ScreenScroll?)
        }

        let kind: String?
        let parsed: Parsed

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            let invalid = HejoError.decoding("전용 인증 화면 형식 오류")
            kind = fields.contains("kind") ? try fields.decode(String.self, forKey: "kind") : nil
            if kind == "pointer" || (kind != nil && !["state", "display", "verified"].contains(kind)) {
                // 도움 화면에는 포인터를 싣지 않는다. 모르는 종류도 버린다.
                parsed = .skip
                return
            }
            // 레코드의 kind는 세지 않고 image는 단건의 png 자리를 대신한다.
            let count = fields.allKeys.count - (kind == nil ? 0 : 1)
            let state = fields.contains("state") ? try fields.decode(String.self, forKey: "state") : nil
            if kind == "state" && count == 0 {
                // 내용 없는 연결 확인.
                parsed = .skip
                return
            }
            guard kind == nil || (kind == "state") == (state == "waiting" || state == "confirm") else { throw invalid }
            if state == "waiting" {
                guard count == 1 else { throw invalid }
                parsed = .state(.waiting)
                return
            }
            let origin = try fields.decode(String.self, forKey: "origin")
            guard validDocumentOrigin(origin) else { throw invalid }
            if state == "confirm" {
                guard count == 3 else { throw invalid }
                let id = try fields.decode(String.self, forKey: "confirmation_id")
                guard SecureScreenFrame.validID(id) else { throw invalid }
                parsed = .state(.confirm(origin: origin, confirmationID: id))
                return
            }
            let scroll = try ScreenScroll.decode(decoder)
            // 단건 표시 전용 화면은 스크롤 쌍을 받지 않는다. 레코드의 display는 state 없이 와도 받는다.
            let preview = state == "preview" || (kind == "display" && state == nil)
            guard state == nil || state == "preview",
                  count == (scroll == nil ? 5 : 7) - (kind == "display" && state == nil ? 1 : 0),
                  kind == nil ? (!preview || scroll == nil) : (kind == "display") == preview
            else { throw invalid }
            let id: String?
            if preview {
                id = nil
            } else {
                let frameID = try fields.decode(String.self, forKey: "frame_id")
                guard SecureScreenFrame.validID(frameID) else { throw invalid }
                id = frameID
            }
            let width = try fields.decode(Double.self, forKey: "width")
            let height = try fields.decode(Double.self, forKey: "height")
            if kind == nil {
                parsed = .picture(frameID: id, width: width, height: height, origin: origin,
                                  png: try fields.decode(Data.self, forKey: "png"), image: .png, scroll: scroll)
            } else {
                guard let image = ScreenImageFormat(rawValue: try fields.decode(String.self, forKey: "image"))
                else { throw invalid }
                parsed = .picture(frameID: id, width: width, height: height, origin: origin,
                                  png: nil, image: image, scroll: scroll)
            }
        }
    }

    static let maxBytes = 32 * 1024 * 1024

    /// 단건 조회의 JSON을 읽는다.
    fileprivate static func decode(_ body: Data, allowsScroll: Bool) throws -> Self {
        guard body.count <= maxBytes, case .ready(let state, _) = try item(body, nil, allowsScroll: allowsScroll) else {
            throw HejoError.decoding("전용 인증 화면 형식 오류")
        }
        return state
    }

    /// 레코드 하나(또는 구 서버의 JSON 단건)를 해석한다. 표시 전용 그림은 꺼낼 때 그림을 검사한다.
    static func item(_ header: Data, _ body: Data?, allowsScroll: Bool) throws -> ScreenItem<Self> {
        let invalid = HejoError.decoding("전용 인증 화면 형식 오류")
        guard let response = try? JSONDecoder().decode(Response.self, from: header) else { throw invalid }
        let picture = response.kind == "display" || response.kind == "verified"
        // 단건은 본문이 없고(nil), 레코드는 그림 종류에만 비지 않은 본문이 있다.
        if response.kind == nil {
            guard body == nil else { throw invalid }
        } else {
            guard let body, picture == !body.isEmpty else { throw invalid }
        }
        switch response.parsed {
        case .skip:
            return .skip
        case .state(let state):
            return .ready(state, .state)
        case let .picture(frameID, width, height, origin, png, image, scroll):
            if !allowsScroll, scroll != nil { throw HejoError.decoding("스크롤이 허용되지 않은 화면") }
            guard let data = body ?? png, let image else { throw invalid }
            guard let frameID else {
                let make: @Sendable () throws -> Self = {
                    guard let preview = SecureScreenPreview.decode(data, format: image, width: width, height: height,
                                                                   origin: origin, scroll: scroll)
                    else { throw invalid }
                    return .preview(preview)
                }
                return response.kind == nil ? .ready(try make(), .display) : .display(make)
            }
            guard let preview = SecureScreenPreview.decode(data, format: image, width: width, height: height,
                                                           origin: origin, scroll: nil)
            else { throw invalid }
            return .ready(.frame(SecureScreenFrame(frameID: frameID, preview: preview, scroll: scroll)), .verified)
        }
    }
}

/// 전용 인증 화면 한 장. 식별자와 그림은 메모리에서만 다룬다.
public struct SecureScreenFrame: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public let frameID: String
    public let preview: SecureScreenPreview
    let scroll: ScreenScroll?
    public var scrollID: String? { scroll?.id }
    public var scrollSeq: Int? { scroll?.seq }
    /// 그림 바이트. 이름은 호환을 위해 유지하며 형식은 `imageFormat`이다.
    public var png: Data { preview.image }
    public var image: Data { preview.image }
    public var imageFormat: ScreenImageFormat { preview.imageFormat }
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
/// 연속 전송의 표시 전용 그림은 JPEG일 수 있고 스크롤 순번을 가질 수 있다(입력 권한은 주지 않는다).
public struct SecureScreenPreview: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    /// 그림 바이트(PNG 또는 JPEG, `imageFormat`).
    public let image: Data
    public let imageFormat: ScreenImageFormat
    public let width: Int
    public let height: Int
    public let origin: String
    let scroll: ScreenScroll?
    /// 그림 바이트. 이름은 호환을 위해 유지하며 연속 전송에서는 JPEG가 담길 수 있다(`imageFormat`).
    public var png: Data { image }
    public var scrollID: String? { scroll?.id }
    public var scrollSeq: Int? { scroll?.seq }

    public var description: String { "SecureScreenPreview" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    // 디코딩 전에 앱이 다룰 이미지와 픽셀 메모리에 상한을 둔다.
    private static let maxPixels = 8192 * 4320

    fileprivate static func decode(
        _ data: Data, format: ScreenImageFormat, width: Double, height: Double, origin: String, scroll: ScreenScroll?
    ) -> Self? {
        let size: (width: Int, height: Int)
        let type: String
        switch format {
        case .png:
            guard let found = SecureInputPNG.size(data),
                  data.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]) else { return nil }
            size = found
            type = "public.png"
        case .jpeg:
            guard data.starts(with: [0xff, 0xd8, 0xff]), data.suffix(2).elementsEqual([0xff, 0xd9]),
                  let header = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(header, 0, nil) as? [CFString: Any],
                  let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
                  let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int,
                  pixelWidth > 0, pixelHeight > 0 else { return nil }
            size = (pixelWidth, pixelHeight)
            type = "public.jpeg"
        }
        // 표시 전용 JPEG의 헤더 크기는 CSS 보이는 영역이라 화면 배율에 따라 픽셀 크기와 다를 수 있다.
        // 그림 배치와 입력 좌표는 그림 자체의 픽셀 크기와 비율로 계산하므로 JPEG는 그림의 크기를 쓴다.
        guard size.width <= maxPixels / size.height,
              format == .jpeg || (width == Double(size.width) && height == Double(size.height)),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1, (CGImageSourceGetType(source) as String?) == type,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              image.width == size.width, image.height == size.height else { return nil }
        return Self(image: data, imageFormat: format, width: size.width, height: size.height, origin: origin, scroll: scroll)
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

    /// 화면 연속 전송. 표시 전용 그림은 `.preview`, 확인된 그림은 `.frame`, 상태는 기존 해석 그대로다.
    /// 느린 수신자에게는 표시 전용 그림을 최신 한 장만 남긴다. 포인터와 내용 없는 연결 확인은 전달하지 않는다.
    public func secureScreenStream(
        id: String, control: SecureScreenControl
    ) async throws -> AsyncThrowingStream<SecureScreenState, Error> {
        try await screenStream(path: screenPath(id), proof: control.header(for: id),
                               maxBytes: SecureScreenState.maxBytes, maxBody: SecureScreenState.maxBytes,
                               decode: SecureScreenState.item)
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
