import AppKit
import SwiftUI
import Testing

@testable import HejoApp

/// 말하는 탑승권의 오른쪽 조각: 메모리에서만 그려 상태마다의 모습과 움직임이 멈추는 때를 확인한다.
@MainActor @Suite struct TicketStubTests {
    nonisolated static let phases: [TicketPhase] = [.working, .asking(question: false), .arrived, .failed, .stopped]
    nonisolated static let flipping: [TicketPhase] = [.arrived, .failed]
    nonisolated static let widths: [CGFloat] = [72, 62, 40]
    nonisolated static let schemes: [ColorScheme] = [.dark, .light]

    // MARK: 모습

    @Test(arguments: widths, schemes)
    func everyPhaseHasItsOwnLookAtAFixedSize(width: CGFloat, scheme: ColorScheme) throws {
        let pictures = try Self.phases.map { try picture(still($0, width: width), scheme) }
        for picture in pictures {
            #expect(picture.width == Int(width) * 2)
            #expect(picture.height == 80)
        }
        for i in pictures.indices {
            for j in pictures.indices where j > i { #expect(pictures[i].differs(from: pictures[j])) }
        }
    }

    @Test(arguments: phases, widths)
    func lightAndDarkScreensDiffer(phase: TicketPhase, width: CGFloat) throws {
        #expect(try picture(still(phase, width: width), .dark).differs(from: picture(still(phase, width: width), .light)))
    }

    @Test func questionLooksTheSameAsPermission() throws {
        #expect(try !picture(still(.asking(question: true))).differs(from: picture(still(.asking(question: false)))))
    }

    /// 긴 편명도 점선과 오른쪽 끝을 침범하지 않는다.
    @Test(arguments: [CGFloat(72), 62], ["HJ1000", "HJ12345", "HJ1234567890"])
    func longFlightCodeStaysInside(width: CGFloat, code: String) throws {
        for phase in [TicketPhase.working, .asking(question: false), .stopped] {
            let empty = try picture(still(phase, width: width, code: ""))
            let filled = try picture(still(phase, width: width, code: code))
            #expect(filled.width == Int(width) * 2)
            #expect(filled.differs(from: empty))
            #expect(!filled.differs(from: empty, columns: 0..<6))
            #expect(!filled.differs(from: empty, columns: filled.width - 6..<filled.width))
        }
    }

    @Test(arguments: phases)
    func narrowStubHidesTheFlightCode(phase: TicketPhase) throws {
        let one = try picture(still(phase, width: 40, code: "HJ001"))
        #expect(try !one.differs(from: picture(still(phase, width: 40, code: "HJ1000"))))
    }

    // MARK: 뒤집힘

    @Test(arguments: flipping, widths)
    func flipShowsTheFrontThenTurnsThenTheBack(phase: TicketPhase, width: CGFloat) throws {
        let start = try picture(flip(phase, at: 0, width: width))
        let front = try picture(StubFront(phase: phase, flightCode: "HJ001", width: width))
        let turning = try picture(flip(phase, at: 0.4, width: width))
        let end = try picture(flip(phase, at: StubMotion.duration(phase), width: width))
        #expect(!start.differs(from: front))
        #expect(turning.differs(from: start))
        #expect(turning.differs(from: end))
        #expect(end.differs(from: start))
        #expect(!end.differs(from: try picture(StubBack(phase: phase, width: width))))
        for picture in [start, turning, end] { #expect(picture.width == Int(width) * 2 && picture.height == 80) }
    }

    /// 움직이지 않아야 할 때는 방금 바뀐 상태라도 끝난 모습이다.
    @Test(arguments: flipping, schemes)
    func stillConditionsShowTheFinishedLook(phase: TicketPhase, scheme: ColorScheme) throws {
        let end = try picture(StubBack(phase: phase, width: 72), scheme)
        let now = Date()
        let long = now.addingTimeInterval(-60)
        #expect(try !picture(stub(phase, flippedAt: nil), scheme).differs(from: end))
        #expect(try !picture(stub(phase, flippedAt: now, visible: false), scheme).differs(from: end))
        #expect(try !picture(stub(phase, flippedAt: now, reduceMotion: true), scheme).differs(from: end))
        #expect(try !picture(stub(phase, flippedAt: long), scheme).differs(from: end))
        // 아직 시작하지 않은 뒤집힘은 앞면이다(시각을 실제로 쓴다).
        #expect(try picture(stub(phase, flippedAt: now.addingTimeInterval(60)), scheme).differs(from: end))
    }

    @Test func flipOvershootsOnceAndSettlesAtHalfATurn() {
        #expect(StubMotion.degrees(at: -5) == 0)
        #expect(StubMotion.degrees(at: 0) == 0)
        #expect(StubMotion.degrees(at: 0.2) == 0)
        #expect(StubMotion.degrees(at: 0.95) == 180)
        #expect(StubMotion.degrees(at: 1000) == 180)
        let angles = stride(from: 0.2, through: 0.95, by: 0.01).map(StubMotion.degrees(at:))
        let peak = angles.max() ?? 0
        #expect(peak > 185 && peak < 192)
        let top = angles.firstIndex(of: peak) ?? 0
        #expect(zip(angles[...top], angles[...top].dropFirst()).allSatisfy { $0 <= $1 })
        #expect(zip(angles[top...], angles[top...].dropFirst()).allSatisfy { $0 >= $1 })
    }

    /// 아래쪽이 앞으로 나오며 넓어지고, 가운데 축은 움직이지 않는다.
    @Test func turnUsesTheFixedViewingDistance() {
        let size = CGSize(width: 72, height: 40)
        let turn = StubMotion.turn(60, size: size)
        let near = CGPoint(x: 72, y: 40).applying(turn)
        let far = CGPoint(x: 72, y: 0).applying(turn)
        let depth = 20 * sin(Double.pi / 3)
        #expect(abs(near.x - (36 + 36 / (1 - depth / 260))) < 0.001)
        #expect(abs(far.x - (36 + 36 / (1 + depth / 260))) < 0.001)
        #expect(abs(near.y - (20 + 10 / (1 - depth / 260))) < 0.001)
        let axis = CGPoint(x: 72, y: 20).applying(turn)
        #expect(abs(axis.x - 72) < 0.001 && abs(axis.y - 20) < 0.001)
    }

    // MARK: 깜빡임

    @Test func failureBlinksTwiceAndStaysLit() {
        let levels = stride(from: 0.0, through: 5, by: 0.01).map { StubMotion.brightness(.failed, at: $0) }
        let dimmings = zip(levels, levels.dropFirst()).filter { $0 == 1 && $1 == StubMotion.dimmed }
        #expect(dimmings.count == 2)
        #expect(StubMotion.brightness(.failed, at: 0.94) == 1)
        #expect(StubMotion.brightness(.failed, at: 1.28) == 0.45)
        #expect(StubMotion.brightness(.failed, at: 1.5) == 1)
        #expect(StubMotion.brightness(.failed, at: 1.72) == 0.45)
        #expect(StubMotion.brightness(.failed, at: StubMotion.duration(.failed)) == 1)
        #expect(stride(from: 0.0, through: 5, by: 0.01).allSatisfy { StubMotion.brightness(.arrived, at: $0) == 1 })
    }

    @Test func dimmedBackIsDarkerOnlyForFailure() throws {
        let lit = try picture(flip(.failed, at: 1.5)), dark = try picture(flip(.failed, at: 1.28))
        let a = lit.pixel(20, 40), b = dark.pixel(20, 40)
        for (before, after) in [(a.r, b.r), (a.g, b.g), (a.b, b.b)] {
            #expect(abs(Double(after) - Double(before) * 0.45) < 3)
        }
        #expect(try !picture(flip(.arrived, at: 1.5)).differs(from: picture(flip(.arrived, at: 1.28))))
    }

    // MARK: 그리는 때

    @Test(arguments: flipping)
    func scheduleStopsWhenTheMotionEnds(phase: TicketPhase) {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let end = start.addingTimeInterval(StubMotion.duration(phase))
        let dates = Array(StubFlipSchedule(end: end).entries(from: start, mode: .normal).prefix(1000))
        #expect(dates.first == start)
        #expect(zip(dates, dates.dropFirst()).allSatisfy { $1.timeIntervalSince($0) > 1.0 / 30 - 0.0001 })
        // 맨 끝 시각은 그려지지 않으므로, 끝을 지난 시각이 그 앞에 하나 있어야 한다.
        #expect(dates.dropLast().last.map { $0 >= end } == true)
        #expect(dates.last.map { $0 < end.addingTimeInterval(0.1) } == true)
        // 이미 끝난 뒤에 다시 보이면 한 번만 그린다.
        #expect(Array(StubFlipSchedule(end: end).entries(from: end.addingTimeInterval(1), mode: .normal)).count == 1)
    }

    /// 실제 `TimelineView`가 끝난 모습까지 그리고 멈추는지 본다. 창은 화면에 올리지 않는다.
    @Test func timelineReachesTheEndAndThenRests() async throws {
        final class Ticks { var dates: [Date] = [] }
        let ticks = Ticks()
        let end = Date().addingTimeInterval(0.3)
        let host = NSHostingView(
            rootView: TimelineView(StubFlipSchedule(end: end)) { timeline in
                let _ = ticks.dates.append(timeline.date)
                Text(verbatim: "\(timeline.date.timeIntervalSinceReferenceDate)")
            })
        host.frame = NSRect(x: 0, y: 0, width: 72, height: 40)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        func wait(_ seconds: TimeInterval, until done: () -> Bool = { false }) async throws {
            let limit = Date().addingTimeInterval(seconds)
            while Date() < limit, !done() {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await wait(10) { ticks.dates.last.map { $0 >= end } ?? false }
        #expect(ticks.dates.last.map { $0 >= end } == true)
        try await wait(0.2)
        let settled = ticks.dates.count
        try await wait(0.4)
        #expect(ticks.dates.count == settled)
    }

    // MARK: 바코드

    @Test func barsMixFourSpeedsWithinTheirRange() {
        #expect(Set((0..<14).map(StubMotion.barPeriod)) == [0.6, 0.75, 1, 1.5])
        #expect((0..<14).map(StubMotion.barWidth) == [2, 2, 3, 2, 2, 3, 2, 2, 3, 2, 2, 3, 2, 2])
        for index in 0..<14 {
            let period = StubMotion.barPeriod(index)
            #expect(StubMotion.barScale(index, at: nil) == 1)
            #expect(abs(StubMotion.barScale(index, at: 0) - 1) < 0.0001)
            #expect(abs(StubMotion.barScale(index, at: period / 2) - 0.28) < 0.0001)
            for time in stride(from: 0, to: 3, by: 0.05) {
                #expect((0.2799...1.0001).contains(StubMotion.barScale(index, at: time)))
            }
        }
    }

    @Test func barsDrawDifferentHeightsAsTimePasses() throws {
        let moments: [TimeInterval?] = [nil, 0.2, 0.5]
        let pictures = try moments.map { try picture(StubBars(count: 14, time: $0)) }
        #expect(pictures[0].differs(from: pictures[1]))
        #expect(pictures[1].differs(from: pictures[2]))
    }

    @Test func barsMoveOnlyWhileVisibleWithMotion() async throws {
        let resting = try picture(StubFront(phase: .working, flightCode: "HJ001", width: 72))
        #expect(try !picture(stub(.working, visible: false)).differs(from: resting))
        #expect(try !picture(stub(.working, reduceMotion: true)).differs(from: resting))
        // 3초마다 모든 막대가 잠깐 꽉 차므로 두 순간을 본다.
        let first = try picture(stub(.working))
        try await Task.sleep(for: .milliseconds(200))
        let second = try picture(stub(.working))
        #expect(first.differs(from: resting) || second.differs(from: resting))
        // 다른 상태에는 되풀이하는 움직임이 없다.
        #expect(try !picture(stub(.stopped)).differs(from: picture(still(.stopped))))
        #expect(try !picture(stub(.asking(question: false))).differs(from: picture(still(.asking(question: false)))))
    }

    // MARK: 도구

    private func stub(
        _ phase: TicketPhase, width: CGFloat = 72, code: String = "HJ001", flippedAt: Date? = nil, visible: Bool = true,
        reduceMotion: Bool = false
    ) -> TicketStub {
        TicketStub(
            phase: phase, flightCode: code, width: width, flippedAt: flippedAt, visible: visible, reduceMotion: reduceMotion)
    }

    private func still(_ phase: TicketPhase, width: CGFloat = 72, code: String = "HJ001") -> TicketStub {
        stub(phase, width: width, code: code, reduceMotion: true)
    }

    private func flip(_ phase: TicketPhase, at elapsed: TimeInterval, width: CGFloat = 72) -> StubFlip {
        StubFlip(phase: phase, flightCode: "HJ001", width: width, elapsed: elapsed)
    }

    /// 2배로 그린 그림. 원근이 있는 그림은 CoreGraphics 비트맵에 바로 그릴 수 없어 `cgImage`를 쓴다.
    private func picture(_ view: some View, _ scheme: ColorScheme = .dark) throws -> BeltBitmap {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = 2
        return BeltDrawProbe.bitmap(try #require(renderer.cgImage))
    }
}

extension BeltBitmap {
    fileprivate func pixel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    /// 눈에 띄게 다른가. `cgImage`는 같은 그림도 가장자리 값이 조금씩 달라질 수 있어 작은 차이는 세지 않는다.
    fileprivate func differs(from other: BeltBitmap, columns: Range<Int>? = nil) -> Bool {
        guard width == other.width, height == other.height else { return true }
        for y in 0..<height {
            for x in columns ?? 0..<width {
                let a = pixel(x, y), b = other.pixel(x, y)
                if max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) > 8 { return true }
            }
        }
        return false
    }
}
