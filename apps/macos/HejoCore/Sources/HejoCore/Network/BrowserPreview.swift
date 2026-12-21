import Foundation

/// 미리보기 제어권을 가져올 때마다 새로 만들고 반환할 때까지 같은 전달에만 쓴다.
public struct BrowserPreviewControl: Sendable, CustomStringConvertible, CustomReflectable {
    private let topicID: String
    private let deliveryID: String
    private let proof = SecureScreenControl.makeProof()

    public init(topicID: String, deliveryID: String) {
        self.topicID = topicID
        self.deliveryID = deliveryID
    }

    public var description: String { "BrowserPreviewControl" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    fileprivate func header(topicID: String, deliveryID: String) throws -> String {
        guard self.topicID.utf8.elementsEqual(topicID.utf8), self.deliveryID.utf8.elementsEqual(deliveryID.utf8),
              [topicID, deliveryID].allSatisfy({ SecureScreenFrame.validID($0) && $0 != "." && $0 != ".." }) else {
            throw HejoError.invalidRequest(ServerMessage(message: "미리보기 제어 대상 오류"))
        }
        return proof
    }
}

/// 브라우저 미리보기 한 장. `profile`은 화면의 주인(헤드 또는 위임받은 직원)이며 서버가 생략하면 nil이다.
/// `frameID`·`width`·`height`(73차)는 누르기·숫자 입력에 쓰며 셋이 모두 올바를 때만 채워진다(구 서버면 모두 nil).
public struct BrowserPreviewFrame: Sendable, Equatable {
    public let jpeg: Data
    public let profile: String?
    /// 이 화면 한 장의 불투명 식별자(누르기 요청에 그대로 보낸다).
    public let frameID: String?
    /// 그 페이지의 보이는 영역 크기(CSS 픽셀).
    public let width: Int?
    public let height: Int?
    private let scroll: ScreenScroll?
    public var scrollID: String? { scroll?.id }
    public var scrollSeq: Int? { scroll?.seq }

    public init(jpeg: Data, profile: String? = nil, frameID: String? = nil, width: Int? = nil, height: Int? = nil,
                scrollID: String? = nil, scrollSeq: Int? = nil) {
        self.jpeg = jpeg
        self.profile = profile
        // 셋 중 하나라도 없거나 틀리면 누르기를 쓰지 않는다(계약: 셋은 함께 붙는다).
        if let frameID, let width, let height, width > 0, height > 0 {
            self.frameID = frameID
            self.width = width
            self.height = height
            self.scroll = scrollID.flatMap { id in scrollSeq.flatMap { ScreenScroll(id: id, seq: $0) } }
        } else {
            self.frameID = nil
            self.width = nil
            self.height = nil
            self.scroll = nil
        }
    }

    /// 화면 직접 누르기·숫자 입력을 쓸 수 있는 화면인가(73차 필드가 모두 있음).
    public var isInteractive: Bool { frameID != nil }
}

/// 확대 화면에서 사용자가 한 번 보낸 입력. 보안 화면과 같은 제약을 적용한다.
public enum BrowserPreviewInput: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    case key(String)
    case text(String)
    case scroll(Int, x: Double, y: Double)

    public var description: String { "BrowserPreviewInput" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    func fields() throws -> [String: JSONValue] {
        switch self {
        case .key(let key):
            switch key {
            case "Enter", "Backspace", "Delete", "Tab", "Escape", "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown":
                return ["key": .string(key)]
            default:
                throw HejoError.invalidRequest(ServerMessage(message: "지원하지 않는 특수키입니다"))
            }
        case .text(let text):
            guard SecureInputRequest.isValidValue(text, mode: .text) else {
                throw HejoError.invalidRequest(ServerMessage(message: "제어 문자 없는 1~64자만 입력할 수 있다"))
            }
            return ["text": .string(text)]
        case let .scroll(distance, x, y):
            var fields = try Self.position(x: x, y: y)
            fields["scroll"] = try Self.scrollValue(distance)
            return fields
        }
    }

    static func position(x: Double, y: Double) throws -> [String: JSONValue] {
        guard (0..<1).contains(x), (0..<1).contains(y) else {
            throw HejoError.invalidRequest(ServerMessage(message: "화면 좌표가 범위를 벗어났다"))
        }
        return ["x": .number(x), "y": .number(y)]
    }

    static func scrollValue(_ distance: Int) throws -> JSONValue {
        guard (-800...800).contains(distance), distance != 0 else {
            throw HejoError.invalidRequest(ServerMessage(message: "스크롤 거리가 범위를 벗어났다"))
        }
        return .number(Double(distance))
    }
}

/// 미리보기 조작의 409 이유(계약 12절 `preview_stale`·`keypad_not_found`).
public enum BrowserPreviewActionFailure: Sendable, Equatable {
    /// 보낸 `frame_id`가 마지막 화면이 아니거나 30초가 지났거나 화면 주인·대상 페이지가 바뀌었다. 미리보기를 새로 읽는다.
    case stale
    /// 숫자 버튼을 숫자마다 정확히 하나씩 찾지 못했다(아무것도 누르지 않음). 화면 직접 누르기를 쓴다.
    case keypadNotFound
}

extension HejoError {
    /// 미리보기 누르기·숫자 입력의 409 이유. 그 밖의 오류는 nil.
    public var browserPreviewFailure: BrowserPreviewActionFailure? {
        guard case .conflict(_, let message) = self else { return nil }
        switch message.code {
        case "preview_stale": return .stale
        case "keypad_not_found": return .keypadNotFound
        default: return nil
        }
    }
}

extension PluginClient {
    public func takeBrowserPreviewControl(
        topicID: String, deliveryID: String, frameID: String, control: BrowserPreviewControl
    ) async throws {
        guard SecureScreenFrame.validID(frameID) else {
            throw HejoError.invalidRequest(ServerMessage(message: "화면 식별자 형식 오류"))
        }
        let response = try await sendPreview(topicID: topicID, deliveryID: deliveryID, control: control,
            suffix: "/control", body: HTTPCore.encodeBody(["action": "take", "frame_id": frameID]))
        guard (try? JSONDecoder().decode([String: String].self, from: response)) == ["owner": "user"] else {
            throw HejoError.decoding("미리보기 제어권 획득 응답 오류")
        }
    }

    public func releaseBrowserPreviewControl(
        topicID: String, deliveryID: String, control: BrowserPreviewControl
    ) async throws {
        let response = try await sendPreview(topicID: topicID, deliveryID: deliveryID, control: control,
            suffix: "/control", body: HTTPCore.encodeBody(["action": "release"]))
        guard (try? JSONDecoder().decode([String: String].self, from: response)) == ["owner": "ai"] else {
            throw HejoError.decoding("미리보기 제어권 반환 응답 오류")
        }
    }

    /// 수행 중인 헤드 전달의 현재 화면만 읽는다. 화면이 없으면 nil을 반환한다.
    public func browserPreview(topicID: String, deliveryID: String, control: BrowserPreviewControl? = nil) async throws -> Data? {
        try await browserPreviewFrame(topicID: topicID, deliveryID: deliveryID, control: control)?.jpeg
    }

    /// 화면과 화면 주인 프로필을 함께 읽는다. 헤드 전달 또는 그 전달이 넘긴 위임의 직원 전달이 수행 중일 때만 화면이 있다.
    public func browserPreviewFrame(
        topicID: String, deliveryID: String, control: BrowserPreviewControl? = nil
    ) async throws -> BrowserPreviewFrame? {
        let response = try await sendPreview(topicID: topicID, deliveryID: deliveryID, control: control)
        return try Self.decodeBrowserPreview(response, allowsScroll: false)
    }

    public func browserPreviewStream(
        topicID: String, deliveryID: String, control: BrowserPreviewControl? = nil
    ) async throws -> AsyncThrowingStream<BrowserPreviewFrame?, Error> {
        try await screenStream(path: previewPath(topicID, deliveryID),
                               proof: control?.header(topicID: topicID, deliveryID: deliveryID),
                               maxBytes: 1024 * 1024, decode: Self.decodeBrowserPreview)
    }

    private static func decodeBrowserPreview(_ response: Data, allowsScroll: Bool) throws -> BrowserPreviewFrame? {
        struct Preview: Decodable {
            let frame: String?
            var profile: String?
            var frameID: String?
            var width: Int?
            var height: Int?
            let scroll: ScreenScroll?
            enum CodingKeys: String, CodingKey {
                case frame, profile, width, height
                case frameID = "frame_id"
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                frame = try c.decode(String?.self, forKey: .frame)
                scroll = try ScreenScroll.decode(decoder)
                guard frame != nil else { return }
                // 선택 필드는 형식이 틀려도 화면 표시를 막지 않는다. 주인 표시·누르기만 생략한다.
                profile = try? c.decodeIfPresent(String.self, forKey: .profile)
                frameID = try? c.decodeIfPresent(String.self, forKey: .frameID)
                width = try? c.decodeIfPresent(Int.self, forKey: .width)
                height = try? c.decodeIfPresent(Int.self, forKey: .height)
            }
        }
        try Task.checkCancellation()
        guard let preview = try? JSONDecoder().decode(Preview.self, from: response) else {
            throw HejoError.decoding("미리보기 응답 형식 오류")
        }
        guard preview.scroll == nil || (allowsScroll && preview.frame != nil) else {
            throw HejoError.decoding("스크롤이 허용되지 않은 화면")
        }
        guard let frame = preview.frame else { return nil }
        try Task.checkCancellation()

        // 마지막 base64 묶음의 패딩에 따라 실제 크기가 달라지므로 디코딩 뒤에도 검사한다.
        let limit = 512 * 1024
        guard frame.utf8.count <= ((limit + 2) / 3) * 4,
              let jpeg = Data(base64Encoded: frame), jpeg.count <= limit,
              jpeg.starts(with: [0xff, 0xd8, 0xff]), jpeg.suffix(2).elementsEqual([0xff, 0xd9])
        else { throw HejoError.decoding("브라우저 미리보기 JPEG 형식 또는 크기 오류") }
        let owner = preview.profile.flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 128, Self.isPrintable(trimmed) else { return nil }
            return trimmed
        }
        let frameID = preview.frameID.flatMap { value -> String? in
            guard !value.isEmpty, value.utf8.count <= 256, Self.isPrintable(value) else { return nil }
            return value
        }
        // 보이는 영역 크기는 상식적인 범위만 받는다(틀리면 누르기만 숨긴다).
        let size = 1...100_000
        let width = preview.width.flatMap { size.contains($0) ? $0 : nil }
        let height = preview.height.flatMap { size.contains($0) ? $0 : nil }
        return BrowserPreviewFrame(jpeg: jpeg, profile: owner, frameID: frameID, width: width, height: height,
                                   scrollID: preview.scroll?.id, scrollSeq: preview.scroll?.seq)
    }

    /// 미리보기 화면의 한 자리를 누른다(73차). `x`·`y`는 화면 왼쪽 위 기준 0 이상 1 이하의 비율.
    /// 409 `preview_stale`은 `HejoError.browserPreviewFailure == .stale`로 구별한다.
    public func clickBrowserPreview(
        topicID: String, deliveryID: String, frameID: String, x: Double, y: Double, control: BrowserPreviewControl? = nil
    ) async throws {
        struct Body: Encodable {
            let frameID: String
            let x: Double
            let y: Double
            enum CodingKeys: String, CodingKey { case x, y, frameID = "frame_id" }
        }
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
            throw HejoError.invalidRequest(ServerMessage(message: "누를 위치가 화면 밖이다"))
        }
        guard !frameID.isEmpty else { throw HejoError.invalidRequest(ServerMessage(message: "화면 식별자가 없다")) }
        let response = try await sendPreview(topicID: topicID, deliveryID: deliveryID, control: control,
            suffix: "/click", body: HTTPCore.encodeBody(Body(frameID: frameID, x: x, y: y)))
        guard (try? JSONDecoder().decode([String: Bool].self, from: response)) == ["clicked": true] else {
            throw HejoError.decoding("미리보기 누르기 응답 형식 오류")
        }
    }

    /// 미리보기 페이지의 숫자 키패드를 서버가 찾아 누른다(73차). 누른 수를 돌려준다.
    /// `digits`는 숫자 1~12자. 값은 요청 본문에만 싣고 오류 설명·로그에 넣지 않는다.
    /// 409 `keypad_not_found`·`preview_stale`은 `HejoError.browserPreviewFailure`로 구별한다.
    public func pressBrowserPreviewKeypad(
        topicID: String, deliveryID: String, frameID: String, digits: String, control: BrowserPreviewControl? = nil
    ) async throws -> Int {
        struct Body: Encodable {
            let frameID: String
            let digits: String
            enum CodingKeys: String, CodingKey { case digits, frameID = "frame_id" }
        }
        struct Pressed: Decodable { let pressed: Int }
        guard (1...12).contains(digits.count), digits.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) else {
            throw HejoError.invalidRequest(ServerMessage(message: "숫자 1~12자만 입력할 수 있다"))
        }
        guard !frameID.isEmpty else { throw HejoError.invalidRequest(ServerMessage(message: "화면 식별자가 없다")) }
        let response = try await sendPreview(topicID: topicID, deliveryID: deliveryID, control: control,
            suffix: "/keypad", body: HTTPCore.encodeBody(Body(frameID: frameID, digits: digits)))
        guard let result = try? JSONDecoder().decode(Pressed.self, from: response),
              (0...12).contains(result.pressed) else { throw HejoError.decoding("미리보기 숫자 입력 응답 형식 오류") }
        return result.pressed
    }

    public func inputBrowserPreview(
        topicID: String, deliveryID: String, frameID: String, input: BrowserPreviewInput, control: BrowserPreviewControl? = nil
    ) async throws {
        guard SecureScreenFrame.validID(frameID) else {
            throw HejoError.invalidRequest(ServerMessage(message: "화면 식별자 형식 오류"))
        }
        var payload = try input.fields()
        payload["frame_id"] = .string(frameID)
        let response = try await sendPreview(topicID: topicID, deliveryID: deliveryID, control: control,
            suffix: "/input", body: HTTPCore.encodeBody(payload))
        try Self.requireInputApplied(response)
    }

    public func inputBrowserPreview(
        topicID: String, deliveryID: String, scrollID: String, scrollSeq: Int,
        scroll: Int, x: Double, y: Double, control: BrowserPreviewControl
    ) async throws {
        let payload = try ScreenScroll.payload(id: scrollID, seq: scrollSeq, scroll: scroll, x: x, y: y)
        let response = try await sendPreview(topicID: topicID, deliveryID: deliveryID, control: control,
            suffix: "/input", body: HTTPCore.encodeBody(payload))
        try Self.requireInputApplied(response)
    }

    private func previewPath(_ topicID: String, _ deliveryID: String) -> String {
        "/topics/\(pathSegment(topicID))/deliveries/\(pathSegment(deliveryID))/browser-preview"
    }

    private func sendPreview(
        topicID: String, deliveryID: String, control: BrowserPreviewControl?, suffix: String = "", body: Data? = nil
    ) async throws -> Data {
        let path = previewPath(topicID, deliveryID)
        let response = try await sendSecureInput(method: body == nil ? "GET" : "POST", path: path + suffix,
            body: body, proof: control?.header(topicID: topicID, deliveryID: deliveryID))
        // 증명이 있는 요청은 sendSecureInput이 이미 상태를 검사한다.
        if control == nil { try Self.checkScreenStatus(response) }
        if control != nil || suffix == "/input" { try Self.requireScreenNoStore(response) }
        return response.body
    }

    private static func isPrintable(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}
