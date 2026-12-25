import SwiftUI
import Testing

@testable import HejoApp

/// 비행기 그림: 순간마다 화소를 읽어 움직임·색·자리를 확인한다. 시계와 창은 쓰지 않는다.
@MainActor @Suite struct WaitingFlightDrawingTests {
    nonisolated static let widths: [CGFloat] = [280, 371, 560]
    nonisolated static let anchor: CGFloat = 160

    // MARK: 움직임

    /// 장면마다 서로 다른 모습이어야 하는 순간들. 실패는 정상 비행, 고장, 회항, 돌아온 뒤의 경고등 두 순간이다.
    private static func moments(_ scene: WaitingScene) -> [Double] {
        switch scene {
        case .working: [0, 0.5, 1.6]
        case .asking: [0.1, 0.5, 0.8]
        case .landing: [0.6, 1.1, 2.9]
        case .failed: [0.6, 1.5, 2.6, 4.9, 5.6]
        }
    }

    @Test(arguments: WaitingScene.allCases, FlightCraft.allCases)
    func everySceneMovesForEveryCraft(scene: WaitingScene, craft: FlightCraft) throws {
        let pictures = try Self.moments(scene).map { try picture(scene, craft, at: $0) }
        for (before, after) in zip(pictures, pictures.dropFirst()) {
            #expect(before.differingPixels(from: after) > 20)
        }
        #expect(try picture(scene, craft, at: 0.6) == picture(scene, craft, at: 0.6))
    }

    @Test(arguments: WaitingScene.allCases, FlightCraft.allCases)
    func reducedMotionShowsOneStillPicture(scene: WaitingScene, craft: FlightCraft) throws {
        let first = try picture(scene, craft, at: 0, reduceMotion: true)
        for elapsed in [0.7, 2.5, 60] {
            #expect(try picture(scene, craft, at: elapsed, reduceMotion: true) == first)
        }
        // 테두리만이 아니라 비행기도 있다(밝은 몸통).
        #expect(first.count { $0.isLight } > 15)
        #expect(first.count { $0.matches(scene.expected) } > 300)
    }

    @Test func eachCraftHasItsOwnShape() throws {
        let pictures = try FlightCraft.allCases.map { try picture(.landing, $0, at: 0, reduceMotion: true) }
        #expect(pictures[0].differingPixels(from: pictures[1]) > 20)
        #expect(pictures[1].differingPixels(from: pictures[2]) > 20)
        #expect(pictures[0].differingPixels(from: pictures[2]) > 20)
    }

    // MARK: 색

    @Test(arguments: [WaitingScene.working, .asking, .landing], FlightCraft.allCases)
    func sceneUsesOnlyItsOwnColour(scene: WaitingScene, craft: FlightCraft) throws {
        let picture = try picture(scene, craft, at: 1)
        #expect(picture.count { $0.matches(scene.expected) } > 100)
        for other in WaitingScene.allCases where other != scene {
            #expect(picture.count { $0.matches(other.expected) } == 0)
        }
    }

    @Test(arguments: FlightCraft.allCases)
    func failureStartsGreenAndTurnsRed(craft: FlightCraft) throws {
        let flying = try picture(.failed, craft, at: 1)
        #expect(flying.count { $0.matches(0x5FE0A0) } > 100)
        #expect(flying.count { $0.matches(0xFF716E) } == 0)

        let returning = try picture(.failed, craft, at: 3)
        #expect(returning.count { $0.matches(0xFF716E) } > 100)
        #expect(returning.count { $0.matches(0x5FE0A0) } == 0)
    }

    /// 고장 뒤에 연기(색이 거의 없는 회색)가 피어오르고, 다 돌아와 멈춘 뒤에는 걷힌다.
    @Test func failureLeavesSmokeUntilItParks() throws {
        // 고장 나기 직전의 비행기는 아직 이 자리에 닿지 않는다.
        let turn = CGRect(x: 205, y: 0, width: 55, height: 30)
        let before = try picture(.failed, .liner, at: 1.1).count(in: turn) { $0.isSmoke }
        let during = try picture(.failed, .liner, at: 2.4).count(in: turn) { $0.isSmoke }
        let after = try picture(.failed, .liner, at: 6).count(in: turn) { $0.isSmoke }
        #expect(before == 0)
        #expect(during > 20)
        #expect(after == 0)
    }

    /// 돌아온 비행기는 왼쪽에 서 있고 그 뒤로는 경고등만 깜박인다.
    @Test(arguments: FlightCraft.allCases)
    func failedCraftParksOnTheLeftWithABlinkingBeacon(craft: FlightCraft) throws {
        let lit = try picture(.failed, craft, at: 4.5 + .pi / 2 / 4.2 + 2 * .pi / 4.2)
        let dark = try picture(.failed, craft, at: 4.5 + 1.5 * .pi / 4.2 + 2 * .pi / 4.2)
        let parking = CGRect(x: 0, y: 0, width: 60, height: 40)
        #expect(lit.differingPixels(from: dark) > 20)
        #expect(lit.count(in: parking) { $0.isLight || $0.matches(0xFF716E) } > 40)
        #expect(lit.differingPixels(from: dark, outside: parking) == 0)
    }

    // MARK: 윤곽선과 꼬리

    /// 몸통 밖의 색은 상태 색 윤곽선 한 겹뿐이고 멀리 번지지 않는다. 엔진 불꽃은 빛이 아니어서 끄고 본다.
    @Test(arguments: FlightCraft.allCases, [false, true])
    func onlyOneThinOutlineSurroundsTheCraft(craft: FlightCraft, isBroken: Bool) throws {
        // 1pt를 16화소로 키워 본다. 가장 큰 비행기에 옛 빛(5pt)이 붙어도 끝에서 잘리지 않는 크기다.
        let zoom: CGFloat = 16
        let size = CGSize(width: 36 * zoom, height: 26 * zoom)
        // 기종마다 두 배율과 네 상태 색을 모두 지난다.
        let looks: [(scale: CGFloat, scene: WaitingScene)] = [
            (craft.scale, isBroken ? .landing : .working), (FlightCraftArt.circlingScale, isBroken ? .failed : .asking),
        ]
        for look in looks {
            let image = try #require(BeltDrawProbe.image(size: size) { context, _ in
                context.scaleBy(x: zoom, y: zoom)
                // 가운데 축을 화소 한가운데에 둔다. 경계에 걸치면 뾰족한 코끝이 두 줄로 나뉘어 몸통으로 읽히지 않는다.
                let center = FlightPoint(x: 18 + 0.5 / zoom, y: 13 + 0.5 / zoom)
                FlightCraftArt.draw(
                    craft, at: center, scale: look.scale, tint: look.scene.tint, thrust: nil, isBroken: isBroken, time: 0, in: context)
            })
            let around = BeltDrawProbe.bitmap(image).surroundings(colour: look.scene.expected, awayFrom: 8)
            // 가장 작은 비행기도 몸통이 1만 화소를 넘고, 0.5pt 밖의 윤곽선이 5천 화소쯤 된다.
            #expect(around.bodyPixels > 5000)
            #expect(around.colouredPixels > 2000)
            // 윤곽선 1pt(16화소)에 가장자리 다듬기와 코끝의 오차를 더해 1.5pt까지 본다. 옛 고장 빛은 2pt(32화소)였다.
            #expect(around.farthest <= 24)
            // 불투명도 0.5는 한 겹이면 128, 두 겹이면 191이다.
            #expect(around.strongestAlpha <= 140)
        }
    }

    /// 여객기 꼬리는 폭 2pt 줄 하나다. 밑에 더 넓은 빛을 깔지 않는다.
    @Test func linerTrailIsOneNarrowLine() throws {
        let zoom: CGFloat = 4
        let track = FlightTrack(Path { path in
            path.move(to: CGPoint(x: 0, y: 12))
            path.addLine(to: CGPoint(x: 240, y: 12))
        })
        let image = try #require(BeltDrawProbe.image(size: CGSize(width: 240 * zoom, height: 24 * zoom)) { context, _ in
            context.scaleBy(x: zoom, y: zoom)
            FlightCraftArt.trail(.liner, on: track, at: 230, tint: WaitingScene.working.tint, in: context)
        })
        let bitmap = BeltDrawProbe.bitmap(image)
        // 줄은 가운데에서 1pt까지 나가고 0.5pt는 가장자리 다듬기의 여유다. 옛 밑줄은 폭 6pt라 3pt까지 나갔다.
        let line = CGRect(x: 0, y: 10.5 * zoom, width: 240 * zoom, height: 3 * zoom)
        #expect(bitmap.inkedPixels == bitmap.count(in: line) { $0.a > 0 })
        // 가운데 두 화소 줄. 길이 210pt(840화소)에서 뒤쪽 3분의 1 남짓은 너무 옅어 색을 읽지 않으므로 줄마다 500화소쯤 남는다.
        let middle = CGRect(x: 0, y: 12 * zoom - 1, width: 240 * zoom, height: 2)
        #expect(bitmap.count(in: middle) { $0.matches(WaitingScene.working.expected) } > 800)
    }

    // MARK: 자리

    @Test(arguments: widths, FlightCraft.allCases)
    func nothingIsDrawnBeyondTheOverhang(width: CGFloat, craft: FlightCraft) throws {
        let margin: CGFloat = 24
        let paths = FlightPaths(width: width)
        for scene in WaitingScene.allCases {
            for elapsed in Self.moments(scene) {
                let image = try #require(BeltDrawProbe.image(size: CGSize(width: width + 2 * margin, height: 40 + 2 * margin)) { context, _ in
                    context.translateBy(x: margin, y: margin)
                    WaitingFlightPainter.draw(Self.frame(scene, craft, at: elapsed, width: width), paths: paths, in: context)
                })
                let bitmap = BeltDrawProbe.bitmap(image)
                let row = CGRect(x: margin, y: margin, width: width, height: 40)
                    .insetBy(dx: -FlightPaths.overhang, dy: -FlightPaths.overhang)
                #expect(bitmap.inkedPixels > 0)
                #expect(bitmap.inkedPixels == bitmap.count(in: row) { $0.a > 0 })
            }
        }
    }

    /// 둘레 길은 어느 너비에서도 줄 안쪽 2pt를 따라 네 변을 모두 지난다.
    @Test(arguments: widths)
    func loopFollowsTheEdgeOfTheRealWidth(width: CGFloat) {
        let points = Self.samples(FlightPaths(width: width).loop)
        #expect(abs((points.map(\.x).min() ?? 0) - 2) < 0.1)
        #expect(abs((points.map(\.x).max() ?? 0) - (width - 2)) < 0.1)
        #expect(abs((points.map(\.y).min() ?? 0) - 2) < 0.1)
        #expect(abs((points.map(\.y).max() ?? 0) - 38) < 0.1)
    }

    /// 착륙은 글자판 바로 왼쪽에서 끝나고, 회항은 글자판 앞에서 돌아 왼쪽 끝으로 온다.
    @Test(arguments: widths)
    func landingAndTurnStayLeftOfTheStatusTiles(width: CGFloat) throws {
        let tilesLeft = width - CenterMetrics.boardRowPadding - 103
        let paths = FlightPaths(width: width)
        let touchdown = paths.landing.at(paths.landing.length)
        #expect(touchdown.x < tilesLeft - 10 && touchdown.x > tilesLeft - 30)
        #expect(touchdown.y > 30)
        let turn = Self.samples(paths.turnBack)
        let farthest = turn.map(\.x).max() ?? 0
        #expect(farthest < tilesLeft - 10 && farthest > tilesLeft - 30)
        #expect(paths.turnBack.at(paths.turnBack.length).x < 40)

        let tiles = CGRect(x: tilesLeft, y: 10, width: 103, height: 20)
        for craft in FlightCraft.allCases {
            #expect(try picture(.landing, craft, at: 2.6, width: width).count(in: tiles) { $0.a > 0 } == 0)
            #expect(try picture(.failed, craft, at: 2.5, width: width).count(in: tiles) { $0.a > 0 } == 0)
        }
    }

    @Test(arguments: FlightCraft.allCases)
    func askingCirclesThePhotoOrLapsTheRow(craft: FlightCraft) throws {
        // 둘레를 도는 비행기의 날개가 닿지 않는 가운데 높이만 본다. 고리가 퍼지는 폭까지 사진 자리로 친다.
        let middle = CGRect(x: 20, y: 17, width: 331, height: 6)
        let photo = CGRect(x: Self.anchor - 42, y: 0, width: 84, height: 40)
        let circling = try picture(.asking, craft, at: 1)
        #expect(circling.count { $0.isLight } > 10)
        #expect(circling.count { $0.isLight } == circling.count(in: photo) { $0.isLight })
        #expect(circling.count(in: middle) { $0.a > 0 } > 0)
        #expect(circling.count(in: middle) { $0.a > 0 } == circling.count(in: photo.intersection(middle)) { $0.a > 0 })

        let lapping = try picture(.asking, craft, at: 1, anchorX: nil)
        #expect(lapping.count(in: middle) { $0.a > 0 } == 0)
        #expect(lapping.count { $0.isLight } > 10)
        #expect(lapping.differingPixels(from: try picture(.asking, craft, at: 2, anchorX: nil)) > 20)
    }

    @Test(arguments: FlightCraft.allCases, [anchor, nil])
    func landingFadesOutByTheEndOfTheScene(craft: FlightCraft, anchorX: CGFloat?) throws {
        // 글자판을 넘긴 뒤에는 비행기가 글자판 앞 땅에 닿아 있다.
        let ground = CGRect(x: 371 - 160, y: 26, width: 53, height: 14)
        #expect(try picture(.landing, craft, at: 2.2, anchorX: anchorX).count(in: ground) { $0.isLight } > 10)
        #expect(try picture(.landing, craft, at: 3.2, anchorX: anchorX).inkedPixels == 0)
        #expect(try picture(.landing, craft, at: 500, anchorX: anchorX).inkedPixels == 0)
    }

    // MARK: 층

    /// 비행기는 줄 가장자리를 타고 난다. 바깥쪽 날개도 안쪽만큼 보여야 한다(줄 크기로 자르면 반쪽만 남는다).
    @Test(arguments: FlightCraft.allCases)
    func bothWingsShowOnTheEdge(craft: FlightCraft) throws {
        let margin: CGFloat = 12
        let playing = WaitingFlightPlaying(scene: .working, craft: craft, startedAt: 0)
        let context = try #require(CGContext(
            data: nil, width: 395, height: 64, bitsPerComponent: 8, bytesPerRow: 395 * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let view = WaitingFlightLayer(playing: playing).frame(width: 371, height: 40).padding(margin)
            .environment(\.hejoReduceMotion, true)
        ImageRenderer(content: view).render { _, draw in draw(context) }
        let bitmap = BeltDrawProbe.bitmap(try #require(context.makeImage()))
        let edge = margin + FlightPaths.inset
        let outer = bitmap.count(in: CGRect(x: 0, y: 0, width: 395, height: edge)) { $0.isLight }
        let inner = bitmap.count(in: CGRect(x: 0, y: edge, width: 395, height: edge)) { $0.isLight }
        #expect(outer > 10)
        #expect(Double(outer) > 0.6 * Double(inner))
    }

    @Test func hiddenOrEmptyLayerDrawsNothing() throws {
        let playing = WaitingFlightPlaying(scene: .working, craft: .jet, startedAt: 0)
        #expect(try layer(WaitingFlightLayer(playing: playing, anchorX: nil, visible: true)).inkedPixels > 0)
        #expect(try layer(WaitingFlightLayer(playing: playing, anchorX: nil, visible: false)).inkedPixels == 0)
        #expect(try layer(WaitingFlightLayer(playing: nil, anchorX: nil, visible: true)).inkedPixels == 0)
        #expect(try layer(WaitingFlightLayer(playing: playing, visible: false), reduceMotion: true).inkedPixels == 0)
    }

    @Test func layerUnderReducedMotionIgnoresTheClock() throws {
        let early = WaitingFlightPlaying(scene: .failed, craft: .liner, startedAt: 0)
        let late = WaitingFlightPlaying(scene: .failed, craft: .liner, startedAt: Date.timeIntervalSinceReferenceDate)
        let first = try layer(WaitingFlightLayer(playing: early), reduceMotion: true)
        #expect(first.inkedPixels > 0)
        #expect(try layer(WaitingFlightLayer(playing: late), reduceMotion: true) == first)
    }

    @Test func framesAreAtLeastAThirtiethOfASecondApart() {
        let dates = Array(WaitingFlightLayer.schedule.entries(from: Date(timeIntervalSinceReferenceDate: 1000), mode: .normal).prefix(20))
        #expect(dates.count == 20)
        for (a, b) in zip(dates, dates.dropFirst()) { #expect(b.timeIntervalSince(a) > 1.0 / 30 - 0.0001) }
    }

    @Test func pathsAreComputedOncePerWidth() {
        var computed: [CGFloat] = []
        let cache = FlightPathCache { width in
            computed.append(width)
            return FlightPaths(width: width)
        }
        func drawTimes(_ count: Int, width: CGFloat) {
            for i in 0..<count {
                let playing = WaitingFlightPlaying(scene: WaitingScene.allCases[i % 4], craft: .sst, startedAt: 0)
                _ = BeltDrawProbe.image(size: CGSize(width: width, height: 40)) { context, size in
                    WaitingFlightLayer.draw(
                        playing, now: Double(i) * 0.3, anchorX: nil, reduceMotion: false, cache: cache, size: size, in: context)
                }
            }
        }
        drawTimes(6, width: 371)
        #expect(computed == [371])
        drawTimes(6, width: 420)
        #expect(computed == [371, 420])
    }

    @Test func oddTimesAreSafe() throws {
        #expect(WaitingFlightFrame.elapsed(at: 12, since: 10) == 2)
        #expect(WaitingFlightFrame.elapsed(at: 10, since: 12) == 0)
        #expect(WaitingFlightFrame.elapsed(at: 10, since: -.infinity) == 0)
        #expect(WaitingFlightFrame.elapsed(at: 10, since: .nan) == 0)
        for scene in [WaitingScene.working, .asking, .failed] {
            for craft in FlightCraft.allCases {
                #expect(try picture(scene, craft, at: 1e15).inkedPixels > 0)
                #expect(try picture(scene, craft, at: 1e300, anchorX: nil).inkedPixels > 0)
            }
        }
    }

    // MARK: 도구

    private static func frame(
        _ scene: WaitingScene, _ craft: FlightCraft, at elapsed: Double, width: CGFloat = 371, anchorX: CGFloat? = anchor,
        reduceMotion: Bool = false
    ) -> WaitingFlightFrame {
        WaitingFlightFrame(
            scene: scene, craft: craft, elapsed: elapsed, size: CGSize(width: width, height: 40), anchorX: anchorX,
            reduceMotion: reduceMotion)
    }

    private func picture(
        _ scene: WaitingScene, _ craft: FlightCraft, at elapsed: Double, width: CGFloat = 371, anchorX: CGFloat? = anchor,
        reduceMotion: Bool = false
    ) throws -> BeltBitmap {
        let frame = Self.frame(scene, craft, at: elapsed, width: width, anchorX: anchorX, reduceMotion: reduceMotion)
        let paths = FlightPaths(width: width)
        return BeltDrawProbe.bitmap(try #require(BeltDrawProbe.image(size: frame.size) { context, _ in
            WaitingFlightPainter.draw(frame, paths: paths, in: context)
        }))
    }

    /// `ImageRenderer.cgImage`는 그릴 것이 없으면 앞 그림이 남은 화소를 돌려줄 때가 있어, 비워 둔 비트맵에 직접 그린다.
    private func layer(_ layer: WaitingFlightLayer, reduceMotion: Bool = false) throws -> BeltBitmap {
        let context = try #require(CGContext(
            data: nil, width: 371, height: 40, bitsPerComponent: 8, bytesPerRow: 371 * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let content = layer.frame(width: 371, height: 40).environment(\.hejoReduceMotion, reduceMotion)
        ImageRenderer(content: content).render { _, draw in draw(context) }
        return BeltDrawProbe.bitmap(try #require(context.makeImage()))
    }

    private static func samples(_ track: FlightTrack) -> [FlightPoint] {
        (0...2000).map { track.at(track.length * CGFloat($0) / 2000) }
    }
}

extension WaitingScene {
    /// 요구에 적힌 상태 색: 작업 중 초록, 내 답 필요 호박, 결과 도착 파랑, 실패 빨강.
    fileprivate var expected: UInt32 {
        switch self {
        case .working: 0x5FE0A0
        case .asking: 0xFFC53D
        case .landing: 0x75BAFF
        case .failed: 0xFF716E
        }
    }
}

/// 화소 하나(미리 곱한 값).
private struct FlightPixel {
    let r, g, b, a: Int

    private var spread: Int { max(r, g, b) - min(r, g, b) }
    /// 비행기 몸통처럼 밝고 색이 옅은 화소.
    var isLight: Bool { a > 200 && min(r, g, b) > 185 }
    /// 불투명하지 않고 색이 거의 없는 화소.
    var isSmoke: Bool { a > 40 && a < 200 && spread < a / 6 }

    /// 투명도를 되돌린 색이 `hex`에 가까운가. 너무 옅은 화소는 반올림 차이가 커서 보지 않는다.
    func matches(_ hex: UInt32) -> Bool {
        guard a > 50 else { return false }
        let wanted = [Int(hex >> 16 & 0xFF), Int(hex >> 8 & 0xFF), Int(hex & 0xFF)]
        return zip([r, g, b], wanted).allSatisfy { abs($0 * 255 / a - $1) <= 14 }
    }
}

/// 몸통과 그 둘레의 색을 잰 값. 거리는 화소 단위다.
private struct BodySurroundings {
    var bodyPixels = 0
    /// 색이 있는 화소에서 가장 가까운 몸통까지의 거리 가운데 가장 먼 것.
    var farthest = 0.0
    /// 몸통에서 정한 거리보다 멀리 떨어진 화소 가운데 상태 색인 것의 수와, 떨어진 화소의 가장 큰 알파.
    var colouredPixels = 0
    var strongestAlpha = 0
}

extension BeltBitmap {
    /// 알파 250 이상을 몸통으로 보고 둘레의 색을 잰다. `margin`화소보다 멀리 떨어진 화소만 상태 색과 알파를 본다.
    /// 먼저 위아래로 한 번씩 훑어 같은 열의 몸통까지 거리를 적어 두고, 색이 있는 화소만 좌우 열을 비교한다.
    /// 좌우는 40화소까지만 보므로 40화소까지의 거리는 정확하고, 그보다 먼 화소도 40화소보다 멀다고 나온다.
    fileprivate func surroundings(colour: UInt32, awayFrom margin: Int) -> BodySurroundings {
        let reach = 40
        var result = BodySurroundings()
        var farthest = 0
        var columnGaps = [Int](repeating: 10_000, count: width * height)
        bytes.withUnsafeBufferPointer { bytes in
            columnGaps.withUnsafeMutableBufferPointer { gaps in
                for y in 0..<height {
                    for x in 0..<width {
                        let i = y * width + x
                        if bytes[i * 4 + 3] >= 250 {
                            gaps[i] = 0
                            result.bodyPixels += 1
                        } else if y > 0 {
                            gaps[i] = gaps[i - width] + 1
                        }
                    }
                }
                for i in (0..<(height - 1) * width).reversed() where gaps[i + width] + 1 < gaps[i] {
                    gaps[i] = gaps[i + width] + 1
                }
                for y in 0..<height {
                    for x in 0..<width {
                        let i = y * width + x
                        let alpha = Int(bytes[i * 4 + 3])
                        guard alpha > 0, gaps[i] > 0 else { continue }
                        // 거리의 제곱으로 비교한다.
                        var nearest = gaps[i] * gaps[i]
                        var step = 1
                        while step <= reach, step * step < nearest {
                            if x >= step { nearest = min(nearest, step * step + gaps[i - step] * gaps[i - step]) }
                            if x + step < width { nearest = min(nearest, step * step + gaps[i + step] * gaps[i + step]) }
                            step += 1
                        }
                        farthest = max(farthest, nearest)
                        guard nearest > margin * margin else { continue }
                        result.strongestAlpha = max(result.strongestAlpha, alpha)
                        if pixel(x, y).matches(colour) { result.colouredPixels += 1 }
                    }
                }
            }
        }
        result.farthest = Double(farthest).squareRoot()
        return result
    }

    fileprivate func count(in rect: CGRect? = nil, where matches: (FlightPixel) -> Bool) -> Int {
        let area = rect ?? CGRect(x: 0, y: 0, width: width, height: height)
        var count = 0
        for y in Int(area.minY)..<min(height, Int(area.maxY)) {
            for x in Int(area.minX)..<min(width, Int(area.maxX)) where matches(pixel(x, y)) { count += 1 }
        }
        return count
    }

    fileprivate func differingPixels(from other: BeltBitmap, outside rect: CGRect) -> Int {
        var count = 0
        for y in 0..<height {
            for x in 0..<width where !rect.contains(CGPoint(x: x, y: y)) {
                let a = pixel(x, y), b = other.pixel(x, y)
                if a.r != b.r || a.g != b.g || a.b != b.b || a.a != b.a { count += 1 }
            }
        }
        return count
    }

    private func pixel(_ x: Int, _ y: Int) -> FlightPixel {
        let i = (y * width + x) * 4
        return FlightPixel(r: Int(bytes[i]), g: Int(bytes[i + 1]), b: Int(bytes[i + 2]), a: Int(bytes[i + 3]))
    }
}
