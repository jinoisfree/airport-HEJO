import Foundation

/// `GET /topics/{topic_id}/attachments/{attachment_id}`의 응답: 같은 주제에 보관 중인 보낸 사진 하나(계약 6절 "보낸 사진 읽기").
/// `data`는 `data_base64`를 푼 원본 바이트다. 앱은 메모리에만 두고 디스크·로그에 쓰지 않는다.
/// base64가 깨졌으면 해석 오류(`DecodingError`)다.
public struct AttachmentImage: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let mime: String
    /// 서버가 알려 준 바이트 수.
    public let size: Int
    public let data: Data

    enum CodingKeys: String, CodingKey { case id, name, mime, size, data = "data_base64" }

    public init(id: String, name: String, mime: String, size: Int, data: Data) {
        self.id = id
        self.name = name
        self.mime = mime
        self.size = size
        self.data = data
    }

    public init(from decoder: Decoder) throws {
        let v = try decoder.container(keyedBy: CodingKeys.self)
        id = try v.decode(String.self, forKey: .id)
        name = try v.decode(String.self, forKey: .name)
        mime = try v.decode(String.self, forKey: .mime)
        size = try v.decode(Int.self, forKey: .size)
        guard let bytes = Data(base64Encoded: try v.decode(String.self, forKey: .data)) else {
            throw DecodingError.dataCorruptedError(forKey: .data, in: v, debugDescription: "base64가 아님")
        }
        data = bytes
    }

    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(id, forKey: .id)
        try v.encode(name, forKey: .name)
        try v.encode(mime, forKey: .mime)
        try v.encode(size, forKey: .size)
        try v.encode(data.base64EncodedString(), forKey: .data)
    }
}
