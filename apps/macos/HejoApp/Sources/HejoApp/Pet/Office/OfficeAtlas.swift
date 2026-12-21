// 관제실 칸의 펫 바탕 그림 413장(동작 9가지, `Resources/Pet/Office/<motion>-NN.heic`·`-NNN.heic`, 432×309)과
// 앞 층 그림 213장(`<motion>-fx-NNN.png`, 432×309 투명, `OfficeMotion.hasForeground` 동작만)을 한 번 읽어 두는 저장소.
// 작업 head-control-room. 읽는 방식은 `SpriteAtlas`와 같다(SwiftPM 리소스 `Bundle.module`의 Pet 폴더, ImageIO).
import AppKit
import ImageIO

@MainActor
final class OfficeAtlas {
    /// 자원 그림 한 장의 픽셀 크기(바탕·앞 층 같음).
    static let pixelSize = CGSize(width: 432, height: 309)
    static let subdirectory = "Pet/Office"

    enum LoadError: Error, Equatable {
        /// 그림이 없거나 읽히지 않는다(이름은 확장자 없이).
        case missingImage(String)
        /// 그림 크기가 432×309가 아니다.
        case unexpectedSize(String)
    }

    private var frames: [OfficeMotion: [NSImage]] = [:]
    /// 앞 층 그림(창 영역 위 펫 행동만, 나머지는 투명). `hasForeground` 동작만 들어 있다.
    private var foregrounds: [OfficeMotion: [NSImage]] = [:]

    /// 앱이 함께 쓰는 저장소. 처음 쓸 때 한 번 읽고, 읽지 못하면 `nil`(칸은 그림 없이 바탕만 그린다).
    /// 실패도 기억해 그릴 때마다 다시 읽지 않는다.
    static var shared: OfficeAtlas? {
        if let cached = sharedStorage { return cached }
        let loaded = try? OfficeAtlas()
        sharedStorage = .some(loaded)
        return loaded
    }
    private static var sharedStorage: OfficeAtlas??

    /// - Parameter resourceDirectory: 시험용 그림 폴더. `nil`이면 번들의 `Pet/Office`.
    init(resourceDirectory: URL? = nil) throws {
        for motion in OfficeMotion.allCases {
            frames[motion] = try (0..<motion.frameCount).map {
                try Self.load(motion.resourceName(frame: $0), extension: "heic", directory: resourceDirectory)
            }
            if motion.hasForeground {
                foregrounds[motion] = try (0..<motion.frameCount).map {
                    try Self.load(motion.foregroundResourceName(frame: $0), extension: "png", directory: resourceDirectory)
                }
            }
        }
    }

    /// 그림 한 장의 머리만 읽는다. 413장을 한꺼번에 풀면 메인 스레드가 오래 멈춘다(49장일 때 약 0.4초를 재어 봄).
    /// 여기서는 머리만 읽고(49장에 약 0.03초), 각 컷은 처음 그릴 때 한 번 풀려 캐시된다
    /// (`kCGImageSourceShouldCache` 기본값, 컷당 약 8ms).
    private static func load(_ name: String, extension ext: String, directory: URL?) throws -> NSImage {
        let url = directory?.appendingPathComponent(name + "." + ext)
            ?? Bundle.module.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
        let options = [kCGImageSourceShouldCache: true] as CFDictionary
        guard let url, FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { throw LoadError.missingImage(name) }
        guard image.width == Int(pixelSize.width), image.height == Int(pixelSize.height) else {
            throw LoadError.unexpectedSize(name)
        }
        return NSImage(cgImage: image, size: pixelSize)
    }

    /// 읽어 둔 바탕 그림 수(413).
    var imageCount: Int { frames.values.reduce(0) { $0 + $1.count } }

    /// 읽어 둔 앞 층 그림 수(213).
    var foregroundCount: Int { foregrounds.values.reduce(0) { $0 + $1.count } }

    /// 동작의 한 컷. 컷 번호는 컷 수로 나눈 나머지를 쓴다.
    func image(_ motion: OfficeMotion, frame index: Int) -> NSImage {
        Self.pick(frames[motion] ?? [], index)
    }

    /// 컷의 그림. 논리 동작(`motion`)이 아니라 그림 동작(`picture`)으로 고른다.
    func image(_ frame: OfficeFrame) -> NSImage { image(frame.picture, frame: frame.index) }

    /// 컷의 앞 층 그림(배경 효과 뒤에 그린다). 그림 동작(`picture`)에 앞 층이 없으면 `nil`.
    /// 컷 번호는 컷 수로 나눈 나머지를 쓴다.
    func foreground(_ frame: OfficeFrame) -> NSImage? {
        guard let images = foregrounds[frame.picture], !images.isEmpty else { return nil }
        return Self.pick(images, frame.index)
    }

    private static func pick(_ images: [NSImage], _ index: Int) -> NSImage {
        let count = images.count
        return images[((index % count) + count) % count]
    }
}
