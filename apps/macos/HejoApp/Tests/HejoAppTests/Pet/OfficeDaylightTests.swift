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
