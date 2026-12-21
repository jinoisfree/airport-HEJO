// 관제실 칸 펫 바탕 그림 413장과 앞 층 그림 213장이 번들에서 읽히고 크기가 432×309인지 확인한다
// (화면 없이 이미지 파일만 읽는다). 작업 head-control-room, 날파리 사냥(T-3).
import AppKit
import Foundation
import Testing
@testable import HejoApp

@Suite @MainActor struct OfficeAtlasTests {
    // 규칙(K2·8차·T-3): 동작 9가지(음표·하트 스크롤, 휴대폰 놓치기, 날파리 사냥 포함)의 바탕 컷이 모두(413장),
    // 날파리 사냥의 앞 층 컷이 모두(213장) 번들 `Pet/Office`에서 읽히고, 픽셀 크기가 432×309다.
    @Test func loadsAllFramesFromBundle() throws {
        let atlas = try OfficeAtlas()
        #expect(atlas.imageCount == 413)
        #expect(atlas.foregroundCount == 213)
        #expect(OfficeMotion.allCases.contains(.scrollMusic) && OfficeMotion.allCases.contains(.scrollHeart))
        #expect(OfficeMotion.allCases.contains(.phoneDrop) && OfficeMotion.allCases.contains(.phoneHunt))
        for motion in OfficeMotion.allCases {
            for index in 0..<motion.frameCount {
                let image = atlas.image(motion, frame: index)
                let cg = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil), "\(motion)-\(index)")
                #expect(cg.width == 432 && cg.height == 309, "\(motion.resourceName(frame: index))")
                #expect(image.size == NSSize(width: 432, height: 309))
                let foreground = atlas.foreground(OfficeFrame(motion: .look, index: index, picture: motion))
                if motion.hasForeground {
                    let layer = try #require(foreground, "\(motion.foregroundResourceName(frame: index))")
                    let fg = try #require(layer.cgImage(forProposedRect: nil, context: nil, hints: nil))
                    #expect(fg.width == 432 && fg.height == 309, "\(motion.foregroundResourceName(frame: index))")
                    #expect(layer.size == NSSize(width: 432, height: 309))
                    // 앞 층은 알파가 있다(투명 바탕 위 펫 행동만).
                    #expect(![.none, .noneSkipFirst, .noneSkipLast].contains(fg.alphaInfo),
                            "\(motion.foregroundResourceName(frame: index))")
                } else {
                    #expect(foreground == nil, "\(motion)")
                }
            }
        }
        // 컷 번호는 컷 수로 나눈 나머지를 쓴다.
        #expect(atlas.image(.work, frame: 16) === atlas.image(.work, frame: 0))
        #expect(atlas.image(OfficeFrame(motion: .look, index: 3)) === atlas.image(.look, frame: 3))
        #expect(atlas.image(.look, frame: 32) === atlas.image(.look, frame: 0))
        // 스크롤·놓치기·날파리 컷은 picture 기준으로 그림을 고른다.
        #expect(atlas.image(.scrollMusic, frame: 10) === atlas.image(.scrollMusic, frame: 0))
        #expect(atlas.image(OfficeFrame(motion: .look, index: 2, picture: .scrollHeart)) === atlas.image(.scrollHeart, frame: 2))
        #expect(atlas.image(.scrollMusic, frame: 0) !== atlas.image(.scrollHeart, frame: 0))
        #expect(atlas.image(.phoneDrop, frame: 72) === atlas.image(.phoneDrop, frame: 0))
        #expect(atlas.image(OfficeFrame(motion: .look, index: 71, picture: .phoneDrop)) === atlas.image(.phoneDrop, frame: 71))
        #expect(atlas.image(.phoneHunt, frame: 213) === atlas.image(.phoneHunt, frame: 0))
        #expect(atlas.image(OfficeFrame(motion: .look, index: 29, picture: .phoneHunt)) === atlas.image(.phoneHunt, frame: 29))
    }

    // 규칙(T-3): 앞 층은 그림 동작(`picture`)이 날파리 사냥일 때만 있고, 컷 번호는 컷 수로 나눈 나머지를 쓴다.
    // 논리 동작이 허락 대기(`phone`)여도 그림이 날파리 사냥이면 앞 층이 있다.
    @Test func foregroundFollowsPicture() throws {
        let atlas = try #require(OfficeAtlas.shared)
        #expect(atlas.foreground(OfficeFrame(motion: .look, index: 0, picture: .phone)) == nil)
        #expect(atlas.foreground(OfficeFrame(motion: .look, index: 0)) == nil)
        #expect(atlas.foreground(OfficeFrame(motion: .phoneDrop, index: 5)) == nil)
        #expect(atlas.foreground(OfficeFrame(motion: .phoneHunt, index: 29, picture: .phone)) == nil)
        let hunt = try #require(atlas.foreground(OfficeFrame(motion: .look, index: 29, picture: .phoneHunt)))
        #expect(atlas.foreground(OfficeFrame(motion: .phone, index: 29, picture: .phoneHunt)) === hunt)
        #expect(atlas.foreground(OfficeFrame(motion: .look, index: 29 + 213, picture: .phoneHunt)) === hunt)
        #expect(atlas.foreground(OfficeFrame(motion: .look, index: 29 - 213, picture: .phoneHunt)) === hunt)
        #expect(atlas.foreground(OfficeFrame(motion: .phoneHunt, index: 30)) !== hunt)
        // 앞 층과 바탕은 다른 그림이다.
        #expect(atlas.image(OfficeFrame(motion: .phoneHunt, index: 29)) !== hunt)
    }

    // 규칙(T-3): 번들의 그림 이름이 `<motion>-NN.heic`(01부터, 컷 100개 이상이면 NNN) 규칙과,
    // 앞 층은 `<motion>-fx-NNN.png`(`hasForeground` 동작만) 규칙과 맞는다(빠진 것·남는 것이 없다).
    @Test func bundleNamesMatchMotions() throws {
        let directory = try #require(Bundle.module.url(forResource: "work-01", withExtension: "heic", subdirectory: OfficeAtlas.subdirectory))
            .deletingLastPathComponent()
        let all = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let files = all.filter { $0.hasSuffix(".heic") }
        let expected = OfficeMotion.allCases.flatMap { motion in (0..<motion.frameCount).map { motion.resourceName(frame: $0) + ".heic" } }
        #expect(files.count == 413)
        #expect(Set(files) == Set(expected))
        #expect(files.contains("phone-drop-72.heic") && files.contains("look-32.heic") && files.contains("sleep-24.heic"))
        #expect(files.contains("phone-hunt-001.heic") && files.contains("phone-hunt-213.heic"))

        let pngs = all.filter { $0.hasSuffix(".png") }
        let expectedForegrounds = OfficeMotion.allCases.filter(\.hasForeground).flatMap { motion in
            (0..<motion.frameCount).map { motion.foregroundResourceName(frame: $0) + ".png" }
        }
        #expect(pngs.count == 213)
        #expect(Set(pngs) == Set(expectedForegrounds))
        #expect(pngs.contains("phone-hunt-fx-001.png") && pngs.contains("phone-hunt-fx-213.png"))
    }

    // 규칙: 그림 폴더가 비어 있으면 어떤 그림이 없는지 알리며 실패한다(조용히 빈 칸을 그리지 않는다).
    @Test func missingImageThrows() {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-office-empty-" + UUID().uuidString)
        #expect(throws: OfficeAtlas.LoadError.missingImage("look-01")) { try OfficeAtlas(resourceDirectory: empty) }
    }

    // 규칙: 바탕 그림이 다 있어도 앞 층 PNG가 없으면 그 이름을 알리며 실패한다.
    @Test func missingForegroundThrows() throws {
        let source = try #require(Bundle.module.url(forResource: "work-01", withExtension: "heic", subdirectory: OfficeAtlas.subdirectory))
            .deletingLastPathComponent()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-office-nofx-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for motion in OfficeMotion.allCases {
            for index in 0..<motion.frameCount {
                let name = motion.resourceName(frame: index) + ".heic"
                try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent(name),
                                                           withDestinationURL: source.appendingPathComponent(name))
            }
        }
        #expect(throws: OfficeAtlas.LoadError.missingImage("phone-hunt-fx-001")) { try OfficeAtlas(resourceDirectory: directory) }
    }
}
