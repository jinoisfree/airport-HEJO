import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct DeviceFrame: Decodable, Sendable {
    public let sequence: Int
    public let jpeg: Data

    private enum CodingKeys: CodingKey { case sequence, jpeg }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        sequence = try fields.decode(Int.self, forKey: .sequence)
        let encoded = try fields.decode(String.self, forKey: .jpeg)
        let limit = 1_048_576
        guard sequence > 0, encoded.utf8.count <= ((limit + 2) / 3) * 4,
              let bytes = Data(base64Encoded: encoded), bytes.count <= limit,
              bytes.starts(with: [0xff, 0xd8, 0xff]), bytes.suffix(2).elementsEqual([0xff, 0xd9]),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetType(source) == UTType.jpeg.identifier as CFString,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...1920).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...1080).contains(height)
        else { throw HejoError.decoding("기기 화면 순번 또는 JPEG 오류") }
        jpeg = bytes
    }
}

struct DeviceFrameResponse: Decodable {
    let frame: DeviceFrame?

    private enum CodingKeys: CodingKey { case frame }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        frame = try fields.decode(DeviceFrame?.self, forKey: .frame)
    }
}
