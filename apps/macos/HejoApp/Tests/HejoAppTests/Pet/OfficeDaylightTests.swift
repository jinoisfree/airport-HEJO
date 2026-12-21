import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor @Suite struct OfficeDaylightTests {
    // 1970-01-02 00:00 KST
    private let midnight = Date(timeIntervalSince1970: 15 * 3600)
    private var captureDirectory: String? { ProcessInfo.processInfo.environment["HEJO_OFFICE_CAPTURE"] }

    private func state(_ hour: Int, seconds: Int = 0) -> OfficeDaylight {
        OfficeDaylight(date: midnight.addingTimeInterval(Double(hour * 3600 + seconds)), reduced: true)
    }

    @Test func dailyCycle() {
        #expect(state(0).hour == 0)
        #expect(state(12).lights == 0 && state(21).lights == 1)
        #expect(state(6).darkness == 0.5 && state(18).darkness == 0.5)
        #expect(state(2).predawn == 1 && state(21).predawn == 0)
        #expect(!state(20, seconds: -60).snack && state(20).snack)
        #expect(state(3, seconds: -60).snack && !state(3).snack)
        #expect(state(0).coffee == 16 && state(5, seconds: -60).coffee == 16)
        for step in 0...16 {
            let transition = step * (67 * 60 + 30)
            #expect(state(5, seconds: transition - 1).coffee == (step == 0 ? 16 : step - 1))
            #expect(state(5, seconds: transition).coffee == step)
        }
    }

    @Test func flightSelection() {
        for roll in 0..<100 {
            let name = OfficeDaylight.flightName(roll: roll)
            switch roll {
            case 0...3: #expect(name == "ufo")
            case 4...7: #expect(name == "ship")
            default: #expect(["side", "land", "take"].contains(name))
            }
        }
    }

    @Test func regularFlights() throws {
        let noon = midnight.addingTimeInterval(12 * 3600)
        let dates = (0..<75).map { noon.addingTimeInterval(Double($0)) }
        let active = dates.filter { OfficeDaylight(date: $0, reduced: false).flight != nil }
        let start = try #require(active.first)
        let flight = try #require(OfficeDaylight(date: start, reduced: false).flight)
        #expect(active.count == 12)
        for (index, date) in active.enumerated() {
            let current = try #require(OfficeDaylight(date: date, reduced: false).flight)
            #expect(date.timeIntervalSince(start) == Double(index))
            #expect(current.name == flight.name && current.progress == Double(index) / 12)
            #expect(OfficeDaylight(date: date, reduced: true).flight == nil)
        }
        let image = try #require(OfficeAtlas.shared).image(.work, frame: 0)
        for seconds in [0.0, 6.0, 11.95] {
            let scenery = OfficeScenery(image: image, pose: .work, date: start.addingTimeInterval(seconds),
                                        reduced: false, visibleHeight: 138)
            try capture(render(scenery), name: "flight-\(flight.name)-\(seconds)")
        }
    }

    // MARK: 다시 그리는 시각 격자(작업 449b53df T-7)

    /// `from` 이후 `length`초 동안(0.05초 간격으로 봐서) 비행체가 없는 첫 정수 초.
    private func calmSecond(after from: Date, length: Double = 2) throws -> Date {
        let second = try #require((0..<300).first { start in
            stride(from: 0.0, through: length, by: 0.05).allSatisfy {
                OfficeDaylight(date: from.addingTimeInterval(Double(start) + $0), reduced: false).flight == nil
            }
        })
        return from.addingTimeInterval(Double(second))
    }

    private func grid(_ date: Date, plus seconds: Double = 0, reduced: Bool = false) -> TimeInterval {
        OfficeDaylight.gridDate(date.addingTimeInterval(seconds), reduced: reduced).timeIntervalSince1970
    }

    private func close(_ a: TimeInterval, _ b: TimeInterval) -> Bool { abs(a - b) < 1e-6 }

    @Test func redrawGridWithoutFlightOrSteam() throws {
        // 낮 12시, 비행체 없음: 1/4초 격자.
        let calm = try calmSecond(after: midnight.addingTimeInterval(12 * 3600))
        let t = calm.timeIntervalSince1970
        #expect(OfficeDaylight.redrawRate(at: calm, reduced: false) == 4)
        #expect(grid(calm) == t, "격자 위 시각은 그대로")
        for inside in [0.01, 0.1, 0.2, 0.249] { #expect(grid(calm, plus: inside) == t, "같은 칸(+\(inside))") }
        #expect(grid(calm, plus: 0.1) == grid(calm, plus: 0.2))
        #expect(close(grid(calm, plus: 0.26), t + 0.25) && close(grid(calm, plus: 0.6), t + 0.5) && close(grid(calm, plus: 1.9), t + 1.75))
        #expect(!OfficeDaylight(date: calm, reduced: false).snack)
    }

    @Test func redrawGridDuringSteam() throws {
        // 밤 22시(김 있음), 비행체 없음: 1/10초 격자.
        let calm = try calmSecond(after: midnight.addingTimeInterval(22 * 3600))
        let t = calm.timeIntervalSince1970
        #expect(OfficeDaylight(date: calm, reduced: false).snack)
        #expect(OfficeDaylight.redrawRate(at: calm, reduced: false) == 10)
        #expect(grid(calm) == t)
        for inside in [0.01, 0.05, 0.099] { #expect(grid(calm, plus: inside) == t, "같은 칸(+\(inside))") }
        #expect(grid(calm, plus: 0.12) == grid(calm, plus: 0.19))
        #expect(close(grid(calm, plus: 0.12), t + 0.1) && close(grid(calm, plus: 0.55), t + 0.5))
        // 김 시간대 경계: 20시 직전은 1/4초, 20시부터 1/10초(그 시각에 비행체가 지나가면 1/20초).
        let eight = midnight.addingTimeInterval(20 * 3600)
        for (date, expected) in [(eight.addingTimeInterval(-0.01), 4.0), (eight, 10.0)] {
            let flying = OfficeDaylight(date: date, reduced: false).flight != nil
            #expect(OfficeDaylight.redrawRate(at: date, reduced: false) == (flying ? 20 : expected))
        }
        #expect(close(grid(eight, plus: -0.01), eight.timeIntervalSince1970 - (OfficeDaylight(
            date: eight.addingTimeInterval(-0.01), reduced: false).flight != nil ? 0.05 : 0.25)), "20시 직전은 김 시간대로 넘어가지 않는다")
    }

    @Test func redrawGridDuringFlight() throws {
        // 비행체 구간(씨앗이 프로세스마다 달라 시험 안에서 찾는다): 1/20초 격자, 구간 판정은 격자 맞추기 전 시각으로.
        let noon = midnight.addingTimeInterval(12 * 3600)
        let startSecond = try #require((1..<160).first {
            OfficeDaylight(date: noon.addingTimeInterval(Double($0)), reduced: false).flight != nil
                && OfficeDaylight(date: noon.addingTimeInterval(Double($0) - 1), reduced: false).flight == nil
        })
        let start = noon.addingTimeInterval(Double(startSecond))
        let t = start.timeIntervalSince1970
        #expect(OfficeDaylight.redrawRate(at: start, reduced: false) == 20, "구간 첫 시각부터 1/20초")
        #expect(OfficeDaylight.redrawRate(at: start.addingTimeInterval(-0.01), reduced: false) == 4, "구간 직전은 1/4초")
        #expect(close(grid(start, plus: -0.01), t - 0.25), "구간 직전 시각은 구간 안으로 넘어가지 않는다")
        #expect(OfficeDaylight.redrawRate(at: start.addingTimeInterval(11.99), reduced: false) == 20)
        #expect(OfficeDaylight.redrawRate(at: start.addingTimeInterval(12), reduced: false) == 4, "12초 뒤 구간이 끝난다")
        let mid = start.addingTimeInterval(3)
        #expect(grid(mid) == t + 3)
        for inside in [0.01, 0.03, 0.049] { #expect(grid(mid, plus: inside) == t + 3, "같은 칸(+\(inside))") }
        #expect(grid(mid, plus: 0.06) == grid(mid, plus: 0.09))
        #expect(close(grid(mid, plus: 0.06), t + 3.05) && close(grid(mid, plus: 0.27), t + 3.25))
        // 격자에 맞춘 시각도 같은 기체·진행도 근처를 그린다.
        let snapped = OfficeDaylight(date: OfficeDaylight.gridDate(mid.addingTimeInterval(0.03), reduced: false), reduced: false)
        let exact = try #require(OfficeDaylight(date: mid, reduced: false).flight)
        #expect(snapped.flight?.name == exact.name && snapped.flight?.progress == exact.progress)
    }

    @Test func redrawGridReducedMotion() throws {
        // 동작 줄이기: 초 단위 움직임이 없고(`seconds` 0, 비행체 없음) 1초 격자로 `hour`만 따라간다.
        let noon = midnight.addingTimeInterval(12 * 3600)
        for offset in stride(from: 0.0, to: 150, by: 0.35) {
            let date = noon.addingTimeInterval(offset)
            #expect(OfficeDaylight.redrawRate(at: date, reduced: true) == 1)
            let state = OfficeDaylight(date: OfficeDaylight.gridDate(date, reduced: true), reduced: true)
            #expect(state.seconds == 0 && state.flight == nil)
            #expect(grid(date, reduced: true) == floor(date.timeIntervalSince1970))
        }
        for hour in [12.0, 22.0] {
            let date = midnight.addingTimeInterval(hour * 3600)
            #expect(grid(date, plus: 0.2, reduced: true) == grid(date, plus: 0.9, reduced: true))
            #expect(OfficeDaylight(date: OfficeDaylight.gridDate(date.addingTimeInterval(0.9), reduced: true), reduced: true).hour
                    == OfficeDaylight(date: date, reduced: true).hour)
        }
        // 시간이 지나면 낮밤(hour)은 바뀐다.
        let later = OfficeDaylight(date: OfficeDaylight.gridDate(noon.addingTimeInterval(6 * 3600 + 0.5), reduced: true), reduced: true)
        #expect(later.hour == 18 && later.darkness > 0)
    }

    private func render(_ content: some View) throws -> CGImage {
        let view = content.frame(width: 216, height: OfficeLayout.imageHeight(forWidth: 216))
            .frame(width: 216, height: 138, alignment: .bottom).clipped()
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return try #require(renderer.cgImage)
    }

    private func capture(_ frame: CGImage, name: String) throws {
        #expect(frame.width == 432 && frame.height == 276)
        guard let directory = captureDirectory else { return }
        let data = try #require(NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }

    @Test func renderOffice() throws {
        #expect(Set(OfficeScenery.art.keys) == Set(OfficeScenery.names))
        let atlas = try #require(OfficeAtlas.shared)
        for hour in [2, 6, 12, 18, 21] {
            let date = midnight.addingTimeInterval(Double(hour) * 3600)
            for pose in [OfficeMotion.work, .glasses, .look, .phone, .sleep] {
                let scenery = OfficeScenery(image: atlas.image(pose, frame: 0), pose: pose,
                                            date: date, reduced: true, visibleHeight: 138)
                let frame = try render(scenery)
                try capture(frame, name: "office-\(hour)-\(pose.rawValue)")
                let bitmap = NSBitmapImageRep(cgImage: frame)
                let desk = try #require(bitmap.colorAt(x: 115, y: 265)?.usingColorSpace(.deviceRGB))
                #expect(desk.alphaComponent > 0.95 && desk.redComponent > 0.65)
            }
        }
    }

    @Test func missingResourcePreservesOriginal() throws {
        let image = try #require(OfficeAtlas.shared).image(.work, frame: 0)
        let original = try render(Image(nsImage: image).resizable().interpolation(.high))
        var sprites = OfficeScenery.art
        sprites.removeValue(forKey: "sky")
        let fallback = try render(OfficeScenery(image: image, pose: .work, date: midnight,
                                                reduced: true, visibleHeight: 138, sprites: sprites))
        let expected = try #require(original.dataProvider?.data) as Data
        let actual = try #require(fallback.dataProvider?.data) as Data
        #expect(actual == expected)
        try capture(fallback, name: "missing-sky")
    }

    // MARK: 날파리 사냥 앞 층(T-4·T-4a, handoff 6.1, 고정점 asset.md)

    /// 고정점 한 개(432×309 좌표, 위에서부터 y, 컷은 0부터).
    private struct Probe {
        let name: String
        let index: Int
        let x: Int
        let y: Int
    }
    // 날파리 몸통(앞 층 RGBA 30,17,31,255, 3×3 불투명). window-idle 안, sky 밖.
    private let fly = Probe(name: "F", index: 29, x: 209, y: 161)
    // 짜증 풍선 안쪽(앞 층 RGBA 255,255,255,255, 3×3 불투명). window-idle 안, sky 밖.
    private let bubble = Probe(name: "F2", index: 184, x: 88, y: 137)
    // 창밖 땅(window-idle 안, sky 밖)과 하늘(sky 안). 둘 다 앞 층 알파 0인 배경 전용 픽셀.
    private let ground = Probe(name: "B", index: 29, x: 330, y: 180)
    private let skyPoint = Probe(name: "Bsky", index: 29, x: 150, y: 100)

    /// 8비트 반올림과 색 공간 변환(앞 층 PNG sRGB → 렌더 → sRGB 읽기) 1~2단계의 오차를 덮는 채널당 허용 오차.
    private let tolerance = 4.0 / 255

    /// 한국 시각 `hour`시 정각. `reduced: true`로 그리므로 `seconds`가 0이라 구름은 고정 위치이고 비행기는 없다.
    /// 고정 구름(크기 73×36, 중심 x = -54·81·216·351, y = 33·58·25·49, `top` 0)은 x 44~118·180~253·314~388,
    /// y 7~76에만 있어 Bsky(150,100)·B(330,180)·F(209,161)·F2(88,137)에 닿지 않는다. 18시 해(281, 90, 62×62)도
    /// x 250~312라 닿지 않고, 22시 별 46개(반지름 0.95)·달(344, 34)·활주로 불빛도 고정점 3px 안에 없다(좌표 계산으로 확인).
    private func kst(_ hour: Int) -> Date { midnight.addingTimeInterval(Double(hour) * 3600) }

    /// 432×309, 배율 1로 그린다(픽셀 좌표가 자원 좌표와 1:1, `visibleHeight` 309라 `top` 0).
    private func renderFull(index: Int, hour: Int, foreground: Bool, atlas: OfficeAtlas) throws -> Pixels {
        let frame = OfficeFrame(motion: .look, index: index, picture: .phoneHunt)
        let scenery = OfficeScenery(image: atlas.image(frame), pose: .phoneHunt, date: kst(hour), reduced: true,
                                    visibleHeight: 309, foreground: foreground ? atlas.foreground(frame) : nil)
        let renderer = ImageRenderer(content: scenery.frame(width: 432, height: 309).environment(\.colorScheme, .light))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == 432 && image.height == 309)
        if let directory = captureDirectory, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            try data.write(to: URL(fileURLWithPath: directory)
                .appendingPathComponent("hunt-\(index)-\(hour)-\(foreground ? "fg" : "nofg").png"))
        }
        return try Pixels(image)
    }

    /// 그림을 sRGB 8비트 RGBA 판에 그려 읽은 픽셀. 그림에 붙은 색 공간에서 sRGB로 한 번만 바꾼다
    /// (`NSBitmapImageRep.colorAt`은 장치 색 공간을 거쳐 어두운 색이 수 단계 밀려 쓰지 않는다).
    private struct Pixels {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(_ image: CGImage) throws {
            width = image.width
            height = image.height
            var data = [UInt8](repeating: 0, count: width * height * 4)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                              bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return true
            }
            try #require(drawn)
            bytes = data
        }

        /// sRGB 채널 값(0~1, RGBA, 알파 곱한 값). 비트맵 판의 메모리 첫 줄이 그림 맨 위라 y는 위에서부터다.
        func rgba(_ x: Int, _ y: Int) -> [Double] {
            let offset = (y * width + x) * 4
            return (0..<4).map { Double(bytes[offset + $0]) / 255 }
        }
    }

    private func rgba(_ pixels: Pixels, _ x: Int, _ y: Int) -> [Double] { pixels.rgba(x, y) }

    private func foregroundBitmap(_ index: Int, atlas: OfficeAtlas) throws -> Pixels {
        let layer = try #require(atlas.foreground(OfficeFrame(motion: .look, index: index, picture: .phoneHunt)))
        return try Pixels(try #require(layer.cgImage(forProposedRect: nil, context: nil, hints: nil)))
    }

    private func maxDifference(_ a: [Double], _ b: [Double]) -> Double {
        zip(a.prefix(3), b.prefix(3)).map { abs($0 - $1) }.max() ?? 0
    }

    // 규칙(AC-2.1·2.2·2.3, T-4): 앞 층 픽셀(F·F2)은 배경 효과 뒤에 그려져 방 남색만 입는다.
    // 기대값 = 앞 층 RGB × (1−a) + indigo × a, a = darkness × (0.30 − 0.22 × lights)를 `OfficeDaylight` 공개 값으로
    // 따로 계산한다. 창밖 노을 주황·밤 남색·하늘 그라데이션이 섞이면 이 값에서 벗어난다.
    @Test func foregroundGetsRoomTintOnly() throws {
        let atlas = try #require(OfficeAtlas.shared)
        // indigo는 SwiftUI 기본(밝은 모양) 값을 sRGB로 바꾼 것. 렌더도 밝은 모양으로 고정한다.
        var indigoColor: NSColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            indigoColor = NSColor(Color.indigo).usingColorSpace(.sRGB)
        }
        let indigo = try #require(indigoColor)
        let indigoRGB = [indigo.redComponent, indigo.greenComponent, indigo.blueComponent].map { Double($0) }

        // 고정점의 앞 층 색은 번들 그림에서 직접 읽고, asset.md의 값과 1/255 안에서 같은지 확인한다.
        let fixtures: [(Probe, [Double])] = [(fly, [30, 17, 31, 255]), (bubble, [255, 255, 255, 255])]
        var layerColors: [String: [Double]] = [:]
        for (probe, fixture) in fixtures {
            let layer = try foregroundBitmap(probe.index, atlas: atlas)
            for dy in -1...1 {
                for dx in -1...1 {
                    #expect(layer.rgba(probe.x + dx, probe.y + dy)[3] == 1, "\(probe.name) 3×3 알파")
                }
            }
            let color = layer.rgba(probe.x, probe.y)
            #expect(maxDifference(color, fixture.map { $0 / 255 }) <= 1.0 / 255, "\(probe.name) 앞 층 색 \(color)")
            layerColors[probe.name] = color
        }
        for probe in [ground, skyPoint] {
            #expect(try rgba(foregroundBitmap(probe.index, atlas: atlas), probe.x, probe.y)[3] == 0, "\(probe.name) 알파")
        }

        for hour in [12, 18, 22] {
            // 뷰 안에서도 같은 보정(`ServerDisplayClock.adjusted`)을 거친 시각으로 상태를 만든다(시험에서는 보정 0).
            let state = OfficeDaylight(date: ServerDisplayClock.adjusted(kst(hour)), reduced: true)
            let a = state.darkness * (0.30 - 0.22 * state.lights)
            switch hour {
            case 12: #expect(state.darkness == 0)
            case 18: #expect(abs(state.darkness - 0.5) < 0.01 && state.lights > 0 && state.lights < 1)
            default: #expect(state.darkness == 1 && state.lights == 1)
            }
            for probe in [fly, bubble] {
                let layer = try #require(layerColors[probe.name])
                let expected = (0..<3).map { layer[$0] * (1 - a) + indigoRGB[$0] * a }
                let with = try rgba(renderFull(index: probe.index, hour: hour, foreground: true, atlas: atlas), probe.x, probe.y)
                #expect(maxDifference(with, expected) <= tolerance,
                        "\(probe.name) \(hour)시 앞 층 있음: 실제 \(with) 기대 \(expected)")
                // 대조: 앞 층 없이 그리면 창밖 색에 물들어 기대값에서 벗어난다(시험이 실제로 앞 층을 보고 있다).
                if hour != 12 {
                    let without = try rgba(renderFull(index: probe.index, hour: hour, foreground: false, atlas: atlas),
                                           probe.x, probe.y)
                    #expect(maxDifference(without, expected) > tolerance,
                            "\(probe.name) \(hour)시 앞 층 없음: 실제 \(without) 기대 \(expected)")
                }
            }
        }
    }

    // 규칙(AC-2.4, T-4): 배경 전용 픽셀(B·Bsky)은 앞 층을 넘겨도 정확히 같고, 배경은 시간에 따라 계속 변한다.
    @Test func backgroundUnaffectedByForeground() throws {
        let atlas = try #require(OfficeAtlas.shared)
        var colors: [Int: [String: [Double]]] = [:]
        for hour in [12, 18, 22] {
            let with = try renderFull(index: 29, hour: hour, foreground: true, atlas: atlas)
            let without = try renderFull(index: 29, hour: hour, foreground: false, atlas: atlas)
            for probe in [ground, skyPoint] {
                let a = with.rgba(probe.x, probe.y)
                let b = without.rgba(probe.x, probe.y)
                #expect(a == b, "\(probe.name) \(hour)시: 앞 층 있음 \(a) 없음 \(b)")
                colors[hour, default: [:]][probe.name] = a
            }
        }
        for probe in [ground, skyPoint] {
            let noon = try #require(colors[12]?[probe.name])
            let night = try #require(colors[22]?[probe.name])
            let change = zip(noon.prefix(3), night.prefix(3)).map { abs($0 - $1) }.reduce(0, +)
            #expect(change > 30.0 / 255, "\(probe.name) 12시 \(noon) 22시 \(night)")
        }
    }

    // 규칙(T-4a): 관제실 칸이 실제로 쓰는 경로(`ControlRoomBox.sceneryLayers`)가 날파리 컷이면 그 컷의 앞 층을,
    // 다른 그림이면 앞 층 없이 바탕만, 저장소가 없으면 `nil`을 돌려준다.
    @Test func controlRoomPicksForeground() throws {
        let atlas = try #require(OfficeAtlas.shared)
        let hunt = OfficeFrame(motion: .look, index: 29, picture: .phoneHunt)
        let layers = try #require(ControlRoomBox.sceneryLayers(for: hunt, atlas: atlas))
        #expect(layers.image === atlas.image(hunt))
        let foreground = try #require(layers.foreground)
        #expect(foreground === atlas.foreground(hunt))
        // 허락 대기 중이어도 그림이 날파리 컷이면 앞 층이 있다.
        let waiting = OfficeFrame(motion: .phone, index: 184, picture: .phoneHunt)
        #expect(ControlRoomBox.sceneryLayers(for: waiting, atlas: atlas)?.foreground === atlas.foreground(waiting))
        #expect(ControlRoomBox.sceneryLayers(for: waiting, atlas: atlas)?.foreground != nil)
        for frame in [OfficeFrame(motion: .look, index: 0, picture: .phone), OfficeFrame(motion: .work, index: 3),
                      OfficeFrame(motion: .look, index: 10, picture: .phoneDrop)] {
            let other = try #require(ControlRoomBox.sceneryLayers(for: frame, atlas: atlas))
            #expect(other.image === atlas.image(frame))
            #expect(other.foreground == nil)
        }
        #expect(ControlRoomBox.sceneryLayers(for: hunt, atlas: nil) == nil)
    }

    @Test func frameBudget() throws {
        guard captureDirectory != nil else { return }
        let image = try #require(OfficeAtlas.shared).image(.work, frame: 0)
        for composite in [false, true] {
            var samples = [Double]()
            for index in -20..<200 {
                let date = midnight.addingTimeInterval(Double(index) / 20)
                let start = DispatchTime.now().uptimeNanoseconds
                if composite {
                    _ = try render(OfficeScenery(image: image, pose: .work, date: date,
                                                 reduced: false, visibleHeight: 138))
                } else {
                    _ = try render(Image(nsImage: image).resizable().interpolation(.high))
                }
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                if index >= 0 { samples.append(Double(elapsed) / 1_000_000) }
            }
            samples.sort()
            let median = (samples[99] + samples[100]) / 2
            let p95 = samples[189]
            print("Office composite=\(composite) frames=200 median=\(median)ms p95=\(p95)ms")
            if composite { #expect(p95 <= 50) }
        }
    }
}
