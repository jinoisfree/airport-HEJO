import Foundation

extension PluginClient {
    private static let sealedPhotoSize = 29...(512 * 1024)

    public func readAgentPhoto(profile: String, access: Data) async throws -> Data? {
        let result = try await photoRequest(method: "POST", profile: profile, access: access)
        if result["sealed"] == .null { return nil }
        guard case .string(let encoded) = result["sealed"],
              let sealed = Data(base64Encoded: encoded),
              Self.sealedPhotoSize.contains(sealed.count),
              sealed.base64EncodedString() == encoded else {
            throw HejoError.decoding("직원 사진 응답 형식 오류")
        }
        return sealed
    }

    public func putAgentPhoto(profile: String, access: Data, sealed: Data) async throws {
        _ = try await photoRequest(method: "PUT", profile: profile, access: access, sealed: sealed)
    }

    public func deleteAgentPhoto(profile: String, access: Data) async throws {
        _ = try await photoRequest(method: "DELETE", profile: profile, access: access)
    }

    private func photoRequest(
        method: String, profile: String, access: Data, sealed: Data? = nil
    ) async throws -> [String: JSONValue] {
        guard access.count == 32 else {
            throw HejoError.invalidValue(ServerMessage(code: "invalid_value", details: ["field": .string("access")]))
        }
        var body = ["access": access]
        if let sealed {
            guard Self.sealedPhotoSize.contains(sealed.count) else {
                throw HejoError.invalidValue(ServerMessage(code: "invalid_value", details: ["field": .string("sealed")]))
            }
            body["sealed"] = sealed
        }
        // base64의 /를 이스케이프하면 유효한 최대 크기 사진도 본문 한도를 넘을 수 있다.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let path = "/agents/\(pathSegment(profile))/photo" + (method == "POST" ? "/read" : "")
        let response = try await core.execute(method: method, path: path, body: encoder.encode(body))
        guard response.status == 200,
              let result = try? JSONDecoder().decode([String: JSONValue].self, from: response.body),
              method == "POST" || result["ok"] == .bool(true) else {
            throw HejoError.decoding("직원 사진 요청 결과를 확인할 수 없습니다.")
        }
        return result
    }
}
