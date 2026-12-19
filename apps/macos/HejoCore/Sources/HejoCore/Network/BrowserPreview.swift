import Foundation

/// 브라우저 미리보기 한 장. `profile`은 화면의 주인(헤드 또는 위임받은 직원)이며 서버가 생략하면 nil이다.
public struct BrowserPreviewFrame: Sendable, Equatable {
    public let jpeg: Data
    public let profile: String?

    public init(jpeg: Data, profile: String? = nil) {
        self.jpeg = jpeg
        self.profile = profile
    }
}

extension PluginClient {
    /// 수행 중인 헤드 전달의 현재 화면만 읽는다. 화면이 없으면 nil을 반환한다.
    public func browserPreview(topicID: String, deliveryID: String) async throws -> Data? {
        try await browserPreviewFrame(topicID: topicID, deliveryID: deliveryID)?.jpeg
    }

    /// 화면과 화면 주인 프로필을 함께 읽는다. 헤드 전달 또는 그 전달이 넘긴 위임의 직원 전달이 수행 중일 때만 화면이 있다.
    public func browserPreviewFrame(topicID: String, deliveryID: String) async throws -> BrowserPreviewFrame? {
        struct Preview: Decodable {
            let frame: String?
            let profile: String?
            enum CodingKeys: String, CodingKey { case frame, profile }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                frame = try c.decodeIfPresent(String.self, forKey: .frame)
                // 선택 필드는 형식이 틀려도 화면 표시를 막지 않는다. 주인 표시만 생략한다.
                profile = (try? c.decodeIfPresent(String.self, forKey: .profile)) ?? nil
            }
        }
        let path = "/topics/\(pathSegment(topicID))/deliveries/\(pathSegment(deliveryID))/browser-preview"
        let preview = try await core.getJSON(Preview.self, path: path)
        guard let frame = preview.frame else { return nil }

        // 마지막 base64 묶음의 패딩에 따라 실제 크기가 달라지므로 디코딩 뒤에도 검사한다.
        let limit = 512 * 1024
        guard frame.utf8.count <= ((limit + 2) / 3) * 4,
              let jpeg = Data(base64Encoded: frame), jpeg.count <= limit,
              jpeg.starts(with: [0xff, 0xd8, 0xff]), jpeg.suffix(2).elementsEqual([0xff, 0xd9])
        else { throw HejoError.decoding("브라우저 미리보기 JPEG 형식 또는 크기 오류") }
        let owner = preview.profile.flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 128,
                  trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return trimmed
        }
        return BrowserPreviewFrame(jpeg: jpeg, profile: owner)
    }
}
