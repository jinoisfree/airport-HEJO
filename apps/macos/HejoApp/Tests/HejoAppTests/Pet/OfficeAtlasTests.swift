// 관제실 칸 펫 그림 69장이 번들에서 읽히고 크기가 432×309인지 확인한다(화면 없이 이미지 파일만 읽는다). 작업 head-control-room.
import AppKit
import Foundation
import Testing
@testable import HejoApp

@Suite @MainActor struct OfficeAtlasTests {
    // 규칙(K2): 동작 7가지(음표·하트 스크롤 포함)의 컷이 모두(69장) 번들 `Pet/Office`에서 읽히고, 픽셀 크기가 432×309다.
    @Test func loadsAllFramesFromBundle() throws {
        let atlas = try OfficeAtlas()
        #expect(atlas.imageCount == 69)
        #expect(OfficeMotion.allCases.contains(.scrollMusic) && OfficeMotion.allCases.contains(.scrollHeart))
        for motion in OfficeMotion.allCases {
            for index in 0..<motion.frameCount {
                let image = atlas.image(motion, frame: index)
                let cg = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil), "\(motion)-\(index)")
                #expect(cg.width == 432 && cg.height == 309, "\(motion.resourceName(frame: index))")
                #expect(image.size == NSSize(width: 432, height: 309))
            }
        }
        // 컷 번호는 컷 수로 나눈 나머지를 쓴다.
        #expect(atlas.image(.work, frame: 6) === atlas.image(.work, frame: 0))
        #expect(atlas.image(OfficeFrame(motion: .look, index: 3)) === atlas.image(.look, frame: 3))
        // 스크롤 컷은 picture 기준으로 그림을 고른다.
        #expect(atlas.image(.scrollMusic, frame: 10) === atlas.image(.scrollMusic, frame: 0))
        #expect(atlas.image(OfficeFrame(motion: .look, index: 2, picture: .scrollHeart)) === atlas.image(.scrollHeart, frame: 2))
        #expect(atlas.image(.scrollMusic, frame: 0) !== atlas.image(.scrollHeart, frame: 0))
    }

    // 규칙: 번들의 그림 이름이 `<motion>-NN.heic`(01부터) 규칙과 맞는다(빠진 것·남는 것이 없다).
    @Test func bundleNamesMatchMotions() throws {
        let directory = try #require(Bundle.module.url(forResource: "work-01", withExtension: "heic", subdirectory: OfficeAtlas.subdirectory))
            .deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".heic") }
        let expected = OfficeMotion.allCases.flatMap { motion in (0..<motion.frameCount).map { motion.resourceName(frame: $0) + ".heic" } }
        #expect(Set(files) == Set(expected))
    }

    // 규칙: 그림 폴더가 비어 있으면 어떤 그림이 없는지 알리며 실패한다(조용히 빈 칸을 그리지 않는다).
    @Test func missingImageThrows() {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-office-empty-" + UUID().uuidString)
        #expect(throws: OfficeAtlas.LoadError.missingImage("look-01")) { try OfficeAtlas(resourceDirectory: empty) }
    }
}
