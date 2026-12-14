import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AgentPhotoImage {
    static let types: [UTType] = [.jpeg, .png, .heic]
    private static let byteLimit = 16 * 1024 * 1024
    private static let pixelLimit = 64_000_000
    private static let maxSide = 512

    static func prepare(_ url: URL) async throws -> Data {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        do {
            guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw PhotoFailure.image }
            let handle = try FileHandle(forReadingFrom: url)
            defer { handle.closeFile() }
            guard let bytes = try handle.read(upToCount: byteLimit + 1) else { throw PhotoFailure.image }
            return try encode(bytes)
        } catch {
            throw PhotoFailure.image
        }
    }

    static func encode(_ bytes: Data) throws -> Data {
        guard !bytes.isEmpty, bytes.count <= byteLimit,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(source), types.contains(where: { $0.identifier == type as String }),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
              width > 0, height > 0, width <= pixelLimit / height else { throw PhotoFailure.image }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let canvas = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw PhotoFailure.image }
        // 원본의 위치 정보와 색상 프로필을 복사하지 않고 픽셀만 다시 그린다.
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(bounds)
        canvas.draw(image, in: bounds)
        let output = NSMutableData()
        guard let pixels = canvas.makeImage(),
              let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw PhotoFailure.image }
        CGImageDestinationAddImage(destination, pixels,
                                   [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PhotoFailure.image }
        return output as Data
    }
}
