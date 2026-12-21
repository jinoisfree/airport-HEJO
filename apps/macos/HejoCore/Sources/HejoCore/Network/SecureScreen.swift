import Foundation
import ImageIO

/// 전용 인증 화면 한 장. 식별자와 그림은 메모리에서만 다룬다.
public struct SecureScreenFrame: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public let frameID: String
    public let png: Data
    public let width: Int
    public let height: Int

    public var description: String { "SecureScreenFrame" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    // 디코딩 전에 앱이 다룰 이미지와 픽셀 메모리에 상한을 둔다.
    private static let maxResponseBytes = 32 * 1024 * 1024
    private static let maxPixels = 8192 * 4320

    fileprivate static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && SecureInputRequest.isPrintable(id)
            && !id.unicodeScalars.contains(where: { $0.properties.isWhitespace })
    }

    fileprivate static func decode(_ body: Data) -> Self? {
        guard body.count <= maxResponseBytes,
              case .object(let fields)? = try? JSONDecoder().decode(JSONValue.self, from: body),
              fields.count == 4,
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
        return Self(frameID: id, png: png, width: size.width, height: size.height)
    }
}

extension PluginClient {
    public func secureInputScreen(id: String) async throws -> SecureScreenFrame {
        let body = try await sendScreen(id: id, body: nil)
        guard let frame = SecureScreenFrame.decode(body) else {
            throw HejoError.decoding("전용 인증 화면 형식 오류")
        }
        return frame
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
