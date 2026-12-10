// 복사한 펫 그림이 번들에서 읽히고 원본과 같은 칸 구성·몸통 경계를 갖는지 확인한다(화면 없이 이미지 파일만 읽는다).
import AppKit
import Foundation
import Testing
@testable import HejoApp

@Suite @MainActor struct SpriteAtlasTests {
    // 규칙: Bundle.module의 Pet 폴더에서 그림 네 장을 읽고, 잰 몸통 경계가 배치 경계와 같다(원본 smoke 검사).
    @Test func loadsFromBundle() throws {
        let atlas = try SpriteAtlas()
        #expect(atlas.counts == [7, 8, 8, 4, 5, 8, 8, 6, 6, 8, 8, 15])
        #expect(atlas.measuredBoundsMatchLayout)
        let cell = atlas.image(row: 0, frame: 0)
        #expect(cell.size == NSSize(width: 192, height: 208))
    }

    // 규칙: 번들에 LICENSE가 함께 들어 있다(그림 권리 표시).
    @Test func licenseShipsWithArt() {
        #expect(Bundle.module.url(forResource: "LICENSE", withExtension: nil, subdirectory: "Pet") != nil)
    }

    // 규칙: 그림 폴더가 비어 있으면 어떤 그림이 없는지 알리며 실패한다(조용히 빈 펫을 그리지 않는다).
    @Test func missingSheetThrows() {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-pet-empty-" + UUID().uuidString)
        #expect(throws: SpriteAtlas.LoadError.missingSheet("spritesheet")) { try SpriteAtlas(resourceDirectory: empty) }
    }

    // 규칙: 눌림 판정은 투명한 곳이 아니라 몸통 픽셀에서만 된다(쉬기 첫 컷의 몸 한가운데는 눌리고 칸 모서리는 안 눌린다).
    @Test func hitTestUsesOpaquePixels() throws {
        let atlas = try SpriteAtlas()
        let cell = CGRect(x: 0, y: 0, width: 192, height: 208)
        let body = PetLayout.visibleSprite(in: cell)
        #expect(atlas.opaque(at: CGPoint(x: body.midX, y: body.midY), in: cell, row: 0, frame: 0))
        #expect(!atlas.opaque(at: CGPoint(x: 1, y: 1), in: cell, row: 0, frame: 0))
    }
}
