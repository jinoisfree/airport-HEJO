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

/// 화면에 직접 보내는 글의 제한(계약 6절 **확대 화면 조작**, 도움 `screen`의 `text`). 1~2000 유니코드 스칼라이고
/// 제어 문자는 줄바꿈 `\n`과 탭만 된다. 보안 입력 카드의 값(1~64자, `SecureInputRequest.isValidValue`)과 다르다.
public enum ScreenText {
    public static let maxLength = 2000

    public static func isValid(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= maxLength else { return false }
        return !scalars.contains {
            switch $0.properties.generalCategory {
            case .control: return $0 != "\n" && $0 != "\t"
            case .lineSeparator, .paragraphSeparator: return true
            default: return false
            }
        }
    }
}

/// 브라우저 미리보기 한 장. `profile`은 화면의 주인(헤드 또는 위임받은 직원)이며 서버가 생략하면 nil이다.
/// `frameID`·`width`·`height`(73차)는 누르기·숫자 입력에 쓰며 셋이 모두 올바를 때만 채워진다(구 서버면 모두 nil).
/// 연속 전송의 표시 전용 그림(`display`)은 `frameID` 없이 `width`·`height`·스크롤 순번만 가질 수 있다(`init(display:)`).
public struct BrowserPreviewFrame: Sendable, Equatable {
    public let jpeg: Data
    /// 그림 형식. 일반 미리보기는 JPEG만 받으므로 늘 `.jpeg`다(도움 화면과 같은 이름의 형식 필드).
    public let imageFormat: ScreenImageFormat
    public let profile: String?
    /// 이 화면 한 장의 불투명 식별자(누르기 요청에 그대로 보낸다).
    public let frameID: String?
    /// 그 페이지의 보이는 영역 크기(CSS 픽셀).
    public let width: Int?
    public let height: Int?
    /// 그 화면의 최상위 문서 출처(`https://example.com`). 표시에만 쓴다. 표시 전용 그림과 구 서버에서는 nil이다.
    public let origin: String?
    private let scroll: ScreenScroll?
    public var scrollID: String? { scroll?.id }
    public var scrollSeq: Int? { scroll?.seq }

    public init(jpeg: Data, profile: String? = nil, frameID: String? = nil, width: Int? = nil, height: Int? = nil,
                scrollID: String? = nil, scrollSeq: Int? = nil, origin: String? = nil) {
        self.jpeg = jpeg
        self.origin = origin
        imageFormat = .jpeg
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

    /// 입력 없이 표시만 하는 그림(연속 전송의 `display`). 크기는 둘 다 올바를 때만 두고 누르기는 쓰지 않는다.
    public init(display jpeg: Data, profile: String? = nil, width: Int? = nil, height: Int? = nil,
                scrollID: String? = nil, scrollSeq: Int? = nil) {
        self.jpeg = jpeg
        imageFormat = .jpeg
        self.profile = profile
        frameID = nil
        origin = nil
        if let width, let height, width > 0, height > 0 {
            self.width = width
            self.height = height
        } else {
            self.width = nil
            self.height = nil
        }
        scroll = scrollID.flatMap { id in scrollSeq.flatMap { ScreenScroll(id: id, seq: $0) } }
    }

    /// 화면 직접 누르기·숫자 입력을 쓸 수 있는 화면인가(73차 필드가 모두 있음).
    public var isInteractive: Bool { frameID != nil }

    /// 입력 가능한 확인된 그림(연속 전송의 `verified`, 단건 조회의 `frame_id` 있는 그림)인가. `isInteractive`와 같다.
    public var isVerified: Bool { frameID != nil }
}

/// 일반 미리보기 연속 전송에서 받는 것. 그림·화면 없음은 `.frame`, AI 포인터는 `.pointer`, 내용 없는 연결 확인은 `.alive`.
public enum BrowserPreviewEvent: Sendable, Equatable {
    /// nil은 화면 없음(`state`의 `frame: null`, 구 서버 단건의 `frame: null`).
    case frame(BrowserPreviewFrame?)
    /// 사용자가 제어권을 갖지 않은 동안의 AI 포인터. 제어권 증명이 있는 연결에서는 오지 않는다.
    case pointer(ScreenPointer)
    case alive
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
            guard ScreenText.isValid(text) else {
                throw HejoError.invalidRequest(ServerMessage(message: "줄바꿈과 탭을 뺀 제어 문자 없이 1~\(ScreenText.maxLength)자만 입력할 수 있다"))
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

    /// 화면 연속 전송(계약 6절 **화면 연속 전송**). 구 서버가 JSON 단건을 주면 `.frame` 하나 뒤 정상 종료한다.
    /// 느린 수신자에게는 표시 전용 그림을 최신 한 장만 남기고 확인된 그림·화면 상태·누름 포인터는 보존한다.
    /// `small`이면 작은 화면용 해상도를 요청한다(`X-Hejo-Screen-Size: small`).
    public func browserPreviewEvents(
        topicID: String, deliveryID: String, control: BrowserPreviewControl? = nil, small: Bool = false
    ) async throws -> AsyncThrowingStream<BrowserPreviewEvent, Error> {
        try await screenStream(path: previewPath(topicID, deliveryID),
                               proof: control?.header(topicID: topicID, deliveryID: deliveryID),
                               maxBytes: 1024 * 1024, maxBody: Self.previewLimit, small: small,
                               decode: Self.previewItem)
    }

    private static let previewLimit = 512 * 1024

    private struct PreviewHeader: Decodable {
        var kind: String?
        var hasFrame = false
        var frame: String?
        var image: String?
        var profile: String?
        var origin: String?
        var frameID: String?
        var width: Int?
        var height: Int?
        var scroll: ScreenScroll?
        var pointer: ScreenPointer?
        enum CodingKeys: String, CodingKey {
            case kind, frame, image, profile, origin, width, height
            case frameID = "frame_id"
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decodeIfPresent(String.self, forKey: .kind)
            // 모르는 종류는 다른 필드를 읽지 않고 버린다.
            if let kind, !["state", "display", "verified", "pointer"].contains(kind) { return }
            hasFrame = c.contains(.frame)
            frame = try c.decodeIfPresent(String.self, forKey: .frame)
            image = try c.decodeIfPresent(String.self, forKey: .image)
            scroll = try ScreenScroll.decode(decoder)
            pointer = kind == "pointer" ? ScreenPointer.decode(decoder) : nil
            // 선택 필드는 형식이 틀려도 화면 표시를 막지 않는다. 주인 표시·누르기만 생략한다.
            profile = try? c.decodeIfPresent(String.self, forKey: .profile)
            origin = try? c.decodeIfPresent(String.self, forKey: .origin)
            frameID = try? c.decodeIfPresent(String.self, forKey: .frameID)
            width = try? c.decodeIfPresent(Int.self, forKey: .width)
            height = try? c.decodeIfPresent(Int.self, forKey: .height)
        }
    }

    /// 단건 조회의 JSON(그림은 Base64)을 읽는다.
    static func decodeBrowserPreview(_ response: Data, allowsScroll: Bool) throws -> BrowserPreviewFrame? {
        guard case .ready(.frame(let frame), _) = try previewItem(response, nil, allowsScroll: allowsScroll) else {
            throw HejoError.decoding("미리보기 응답 형식 오류")
        }
        return frame
    }

    /// 레코드 하나(또는 구 서버의 JSON 단건)를 해석한다. 표시 전용 그림은 꺼낼 때 그림을 검사한다.
    static func previewItem(_ header: Data, _ body: Data?, allowsScroll: Bool) throws -> ScreenItem<BrowserPreviewEvent> {
        let invalid = HejoError.decoding("미리보기 응답 형식 오류")
        try Task.checkCancellation()
        guard let preview = try? JSONDecoder().decode(PreviewHeader.self, from: header) else { throw invalid }
        let picture = preview.kind == "display" || preview.kind == "verified" || (preview.kind == nil && preview.frame != nil)
        guard preview.scroll == nil || (allowsScroll && picture) else {
            throw HejoError.decoding("스크롤이 허용되지 않은 화면")
        }
        switch preview.kind {
        case nil:
            // 구 서버의 JSON 단건.
            guard body == nil, preview.hasFrame else { throw invalid }
            guard let frame = preview.frame else { return .ready(.frame(nil), .state) }
            try Task.checkCancellation()
            // 마지막 base64 묶음의 패딩에 따라 실제 크기가 달라지므로 디코딩 뒤에도 검사한다.
            guard frame.utf8.count <= ((previewLimit + 2) / 3) * 4, let jpeg = Data(base64Encoded: frame) else {
                throw HejoError.decoding("브라우저 미리보기 JPEG 형식 또는 크기 오류")
            }
            let result = try previewFrame(jpeg, preview, display: false)
            return .ready(.frame(result), result.isVerified ? .verified : .display)
        case "state":
            guard body?.isEmpty == true, preview.image == nil, preview.frame == nil else { throw invalid }
            return preview.hasFrame ? .ready(.frame(nil), .state) : .ready(.alive, .alive)
        case "display", "verified":
            guard let body, !body.isEmpty, !preview.hasFrame, preview.image == ScreenImageFormat.jpeg.rawValue
            else { throw invalid }
            if preview.kind == "display" {
                return .display { .frame(try previewFrame(body, preview, display: true)) }
            }
            let result = try previewFrame(body, preview, display: false)
            return .ready(.frame(result), result.isVerified ? .verified : .display)
        case "pointer":
            // 사용자가 제어하는 동안의 포인터는 서버도 보내지 않지만 와도 표시하지 않는다.
            guard !allowsScroll, body?.isEmpty == true, let pointer = preview.pointer else { return .skip }
            return .ready(.pointer(pointer), pointer.kind == .click ? .click : .move)
        default:
            return .skip
        }
    }

    private static func previewFrame(_ jpeg: Data, _ preview: PreviewHeader, display: Bool) throws -> BrowserPreviewFrame {
        guard jpeg.count <= previewLimit, jpeg.starts(with: [0xff, 0xd8, 0xff]), jpeg.suffix(2).elementsEqual([0xff, 0xd9])
        else { throw HejoError.decoding("브라우저 미리보기 JPEG 형식 또는 크기 오류") }
        let owner = preview.profile.flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 128, Self.isPrintable(trimmed) else { return nil }
            return trimmed
        }
        // 보이는 영역 크기는 상식적인 범위만 받는다(틀리면 누르기만 숨긴다).
        let size = 1...100_000
        let width = preview.width.flatMap { size.contains($0) ? $0 : nil }
        let height = preview.height.flatMap { size.contains($0) ? $0 : nil }
        if display {
            // 표시 전용 그림은 서버가 frame_id를 붙이지 않는다. 붙어 와도 입력에 쓰지 않는다.
            return BrowserPreviewFrame(display: jpeg, profile: owner, width: width, height: height,
                                       scrollID: preview.scroll?.id, scrollSeq: preview.scroll?.seq)
        }
        let frameID = preview.frameID.flatMap { value -> String? in
            guard !value.isEmpty, value.utf8.count <= 256, Self.isPrintable(value) else { return nil }
            return value
        }
        return BrowserPreviewFrame(jpeg: jpeg, profile: owner, frameID: frameID, width: width, height: height,
                                   scrollID: preview.scroll?.id, scrollSeq: preview.scroll?.seq,
                                   origin: preview.origin.flatMap(siteOrigin))
    }

    /// 스킴·호스트·포트만 있는 http(s) 출처만 받는다. 경로·계정·쿼리가 섞여 오면 표시하지 않는다.
    private static func siteOrigin(_ value: String) -> String? {
        guard value.utf8.count <= 300, isPrintable(value), let parts = URLComponents(string: value),
              parts.scheme == "https" || parts.scheme == "http", let host = parts.host, !host.isEmpty,
              parts.path.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { return nil }
        return value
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
