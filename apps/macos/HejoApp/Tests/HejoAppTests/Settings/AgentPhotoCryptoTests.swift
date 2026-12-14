import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HejoApp

struct AgentPhotoCryptoTests {
    @Test func sealedSizeIncludesNonceAndTag() throws {
        let crypto = try AgentPhotoCrypto(root: Data(repeating: 3, count: 32),
                                          scope: AgentPhotoScope(serverID: "one", profile: "atlas"))
        let maximum = Data(repeating: 1, count: 524_288 - 12 - 16)
        let sealed = try crypto.seal(maximum)
        #expect(sealed.count == 524_288)
        #expect(try crypto.open(sealed) == maximum)
        #expect(throws: PhotoFailure.image) { try crypto.seal(maximum + Data([1])) }
    }

    @Test func scopeAndNonceIsolation() throws {
        let root = Data(repeating: 7, count: 32)
        let scope = AgentPhotoScope(serverID: "one", profile: "atlas")
        let crypto = try AgentPhotoCrypto(root: root, scope: scope)
        let image = Data([1, 2, 3])
        var sealed = try crypto.seal(image)
        #expect(crypto.access.count == 32)
        #expect(crypto.access != root)
        #expect(try crypto.seal(image) != sealed)
        #expect(try crypto.open(sealed) == image)
        for other in [AgentPhotoScope(serverID: "two", profile: "atlas"),
                      AgentPhotoScope(serverID: "one", profile: "nova")] {
            let another = try AgentPhotoCrypto(root: root, scope: other)
            #expect(scope.account != other.account)
            #expect(crypto.access != another.access)
            #expect(throws: PhotoFailure.integrity) { try another.open(sealed) }
        }
        sealed[12] ^= 1
        #expect(throws: PhotoFailure.integrity) { try crypto.open(sealed) }
        #expect(throws: PhotoFailure.keychain) { try AgentPhotoCrypto(root: Data(), scope: scope) }
    }

    @Test func rotatedAndStripped() throws {
        let result = try AgentPhotoImage.encode(Self.fixture())
        let source = try #require(CGImageSourceCreateWithData(result as CFData, nil))
        let values = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        #expect(values[kCGImagePropertyPixelWidth as String] as? Int == 256)
        #expect(values[kCGImagePropertyPixelHeight as String] as? Int == 512)
        #expect(values[kCGImagePropertyGPSDictionary as String] == nil)
        #expect(result.range(of: Data("photo-marker".utf8)) == nil)
        #expect(throws: PhotoFailure.image) { try AgentPhotoImage.encode(Data([1, 2, 3])) }
        #expect(throws: PhotoFailure.image) {
            try AgentPhotoImage.encode(Data(repeating: 0, count: 16 * 1024 * 1024 + 1))
        }
    }

    static func fixture() throws -> Data {
        let canvas = try #require(CGContext(data: nil, width: 1024, height: 512, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try #require(canvas.makeImage())
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "photo-marker"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1.0, kCGImagePropertyGPSLatitudeRef: "N"]
        ]
        CGImageDestinationAddImage(target, pixels, metadata as CFDictionary)
        try #require(CGImageDestinationFinalize(target))
        try #require((data as Data).range(of: Data("photo-marker".utf8)) != nil)
        return data as Data
    }
}
