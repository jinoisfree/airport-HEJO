import Foundation

extension PluginClient {
    /// 수행 중인 헤드 전달의 현재 화면만 읽는다. 화면이 없으면 nil을 반환한다.
    public func browserPreview(topicID: String, deliveryID: String) async throws -> Data? {
        struct Preview: Decodable { let frame: String? }
        let path = "/topics/\(pathSegment(topicID))/deliveries/\(pathSegment(deliveryID))/browser-preview"
        let preview = try await core.getJSON(Preview.self, path: path)
        guard let frame = preview.frame else { return nil }

        // 마지막 base64 묶음의 패딩에 따라 실제 크기가 달라지므로 디코딩 뒤에도 검사한다.
        let limit = 512 * 1024
        guard frame.utf8.count <= ((limit + 2) / 3) * 4,
              let jpeg = Data(base64Encoded: frame), jpeg.count <= limit,
              jpeg.starts(with: [0xff, 0xd8, 0xff]), jpeg.suffix(2).elementsEqual([0xff, 0xd9])
        else { throw HejoError.decoding("브라우저 미리보기 JPEG 형식 또는 크기 오류") }
        return jpeg
    }
}
