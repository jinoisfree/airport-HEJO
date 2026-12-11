// 벨트 그림 시험 도구: 사람 한 명이나 장면 하나를 화면에 띄우지 않고 메모리의 비트맵으로 그려 화소를 읽는다.
import AppKit
import SwiftUI

@testable import HejoApp

/// 그림 한 장의 화소(RGBA 8비트, 미리 곱한 알파).
struct BeltBitmap: Equatable {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    /// 알파가 0이 아닌 화소 수.
    var inkedPixels: Int {
        var count = 0
        var i = 3
        while i < bytes.count {
            if bytes[i] != 0 { count += 1 }
            i += 4
        }
        return count
    }

    /// 두 그림에서 값이 다른 화소 수.
    func differingPixels(from other: BeltBitmap) -> Int {
        guard width == other.width, height == other.height else { return width * height }
        var count = 0
        var i = 0
        while i < bytes.count {
            if bytes[i] != other.bytes[i] || bytes[i + 1] != other.bytes[i + 1] || bytes[i + 2] != other.bytes[i + 2]
                || bytes[i + 3] != other.bytes[i + 3]
            {
                count += 1
            }
            i += 4
        }
        return count
    }
}

/// 시험에 쓰는 사람 종류 하나(이름, 생김새, 자세).
struct BeltDrawSample {
    let name: String
    let look: PersonLook
    let pose: PersonPose
}

@MainActor
enum BeltDrawProbe {
    /// 시안의 8배 보기 바탕(`#0C1522`).
    static let mockBackground = Color(.sRGB, red: 12 / 255, green: 21 / 255, blue: 34 / 255, opacity: 1)
    static let darkPalette = BeltPalette(
        ink: Color(.sRGB, red: 223 / 255, green: 230 / 255, blue: 240 / 255, opacity: 1), background: mockBackground, isDark: true)

    /// `size`(점) 크기 캔버스를 1배로 그린 그림.
    /// `ImageRenderer.cgImage`는 같은 내용을 거듭 그려도 몇몇 가장자리 화소가 한 단계(±1)씩 달라질 때가 있어(렌더러 자체의 차이),
    /// 시험이 만든 CoreGraphics 비트맵에 `render`로 직접 그린다. 이 길은 같은 입력이면 화소까지 같다.
    static func image(size: CGSize, background: Color? = nil, draw: @escaping (inout GraphicsContext, CGSize) -> Void) -> CGImage? {
        let canvas = Canvas { context, canvasSize in
            var c = context
            if let background { c.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(background)) }
            draw(&c, canvasSize)
        }
        .frame(width: size.width, height: size.height)
        let w = Int(size.width.rounded(.up)), h = Int(size.height.rounded(.up))
        guard w > 0, h > 0,
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ImageRenderer(content: canvas).render { _, renderIn in renderIn(ctx) }
        return ctx.makeImage()
    }

    static func bitmap(_ image: CGImage) -> BeltBitmap {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return BeltBitmap(width: w, height: h, bytes: bytes)
    }

    /// 시안 단위 상자 `box`(발밑 원점) 안에 사람 한 명을 `zoom`배로 그린다.
    static func person(
        _ sample: BeltDrawSample, zoom: CGFloat = 8, box: CGRect = CGRect(x: -10, y: -21, width: 20, height: 23.5),
        time: Double? = nil, background: Color? = nil
    ) -> CGImage? {
        let size = CGSize(width: box.width * zoom, height: box.height * zoom)
        return image(size: size, background: background) { context, _ in
            let request = PersonDrawRequest(
                look: sample.look, pose: sample.pose, foot: CGPoint(x: -box.minX * zoom, y: -box.minY * zoom), scale: zoom, time: time)
            BeltPainter.drawPerson(request, in: &context)
        }
    }

    static func writePNG(_ image: CGImage, to path: String) {
        let rep = NSBitmapImageRep(cgImage: image)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    // MARK: 종류 목록 (시안의 8배 보기와 같은 값)

    /// 시안의 `base`.
    static func base(_ edit: (inout PersonLook) -> Void = { _ in }) -> PersonLook {
        var look = PersonLook(
            role: .passenger, shirt: 0x2F80ED, pants: 0x2D3A5A, skin: 0xF6C9A8, hair: 0x23262E, bag: .none, bagColor: 0xF2B01E,
            capColor: 0xFF7B72, longHair: false, skirt: false, cap: false, suit: false, phase: 0.1)
        edit(&look)
        return look
    }

    static func pose(_ act: PersonAct, size: CGFloat = 1, tied: Bool = false, fallen: Double = 0, flip: Bool = false) -> PersonPose {
        PersonPose(act: act, flip: flip, size: size, tied: tied, fallen: fallen)
    }

    /// 시안의 `SHOW`(승객 변형 아홉).
    static var passengers: [BeltDrawSample] {
        [
            .init(name: "passenger-carrier-walk", look: base { $0.bag = .carrier }, pose: pose(.walk)),
            .init(
                name: "passenger-backpack-walk",
                look: base { $0.bag = .backpack; $0.shirt = 0xF26B4E; $0.longHair = true; $0.hair = 0x6B4526 }, pose: pose(.walk)),
            .init(
                name: "passenger-handbag-skirt",
                look: base {
                    $0.bag = .handbag; $0.shirt = 0xF2C94C; $0.skirt = true; $0.longHair = true; $0.pants = 0x7A8399; $0.bagColor = 0xB79CFF
                }, pose: pose(.stand)),
            .init(
                name: "passenger-run-cap",
                look: base { $0.bag = .backpack; $0.shirt = 0x27AE60; $0.bagColor = 0x5B8DEF; $0.cap = true }, pose: pose(.run)),
            .init(
                name: "passenger-phone",
                look: base { $0.bag = .carrier; $0.shirt = 0x9B6BDF; $0.bagColor = 0x4CC38A; $0.skin = 0xD29A72 }, pose: pose(.phone)),
            .init(name: "passenger-chat", look: base { $0.bag = .handbag; $0.shirt = 0xE86AA6; $0.bagColor = 0xD9C7A0 }, pose: pose(.chat)),
            .init(
                name: "passenger-suit",
                look: base { $0.bag = .carrier; $0.suit = true; $0.shirt = 0x2B3350; $0.bagColor = 0x8B95A7; $0.phase = 0.6 },
                pose: pose(.walk)),
            .init(
                name: "passenger-elder", look: base { $0.bag = .handbag; $0.hair = 0xC9C5BD; $0.shirt = 0x3FB6C9; $0.bagColor = 0xFF7B72 },
                pose: pose(.stand)),
            .init(
                name: "passenger-kid", look: base { $0.bag = .backpack; $0.shirt = 0xF4F1EA; $0.bagColor = 0xFF7B72; $0.hair = 0x3B2A20 },
                pose: pose(.walk, size: 0.68)),
        ]
    }

    /// 시안의 직원 여덟(자세는 시안의 `ACT`).
    static var staff: [BeltDrawSample] {
        let act: [StaffJob: PersonAct] = [
            .pilot: .walk, .crew: .walk, .marshal: .stand, .security: .stand, .handler: .walk, .mechanic: .walk, .info: .phone, .cleaner: .stand,
        ]
        return StaffJob.allCases.map { job in
            .init(
                name: "staff-\(job.rawValue)",
                look: base { $0.role = .staff(job); $0.skin = job == .security || job == .mechanic ? 0xD29A72 : 0xF6C9A8 },
                pose: pose(act[job] ?? .stand))
        }
    }

    /// 특공대(굽은 어깨형, 방패, 세 체형). 시안처럼 체형 셋은 피부 `#C98A63`.
    static var swat: [BeltDrawSample] {
        SwatBuild.allCases.map { build in
            let classic = build == .classic || build == .classicShield
            return .init(name: "swat-\(build.rawValue)", look: base { $0.role = .swat(build); $0.skin = classic ? 0xF6C9A8 : 0xC98A63 }, pose: pose(.stand))
        }
    }

    /// 재미있는 캐릭터 다섯(자세는 시안 그대로)과 묶인 모습.
    static var funs: [BeltDrawSample] {
        let act: [FunCharacter: PersonAct] = [.fighter: .run, .nightHero: .stand, .dino: .walk, .astronaut: .walk, .blueHero: .walk]
        return FunCharacter.allCases.map { character in
            .init(name: "fun-\(character.rawValue)", look: base { $0.role = .fun(character) }, pose: pose(act[character] ?? .walk))
        } + [
            .init(name: "fun-tied-blueHero", look: base { $0.role = .fun(.blueHero) }, pose: pose(.stand, tied: true)),
            .init(name: "fun-tied-fighter", look: base { $0.role = .fun(.fighter) }, pose: pose(.stand, tied: true)),
            .init(name: "fun-fallen-dino", look: base { $0.role = .fun(.dino) }, pose: pose(.stand, fallen: 1)),
            .init(name: "fun-fallen-fighter-flip", look: base { $0.role = .fun(.fighter) }, pose: pose(.stand, fallen: 1, flip: true)),
        ]
    }

    static var all: [BeltDrawSample] { passengers + staff + swat + funs }
}
