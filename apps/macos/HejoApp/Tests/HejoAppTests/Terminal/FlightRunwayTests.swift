import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct FlightRunwayTests {
    @Test func continuesAcrossStepChangesAndLongRuns() {
        for boundary in [5.0, 25.0, 120.0, 3600.0] {
            let before = FlightRunway(elapsed: boundary - 0.01, departureElapsed: nil, reduceMotion: false).pose(width: 300)
            let after = FlightRunway(elapsed: boundary + 0.01, departureElapsed: nil, reduceMotion: false).pose(width: 300)
            let distance = after.center.x - before.center.x
            #expect(distance > 0 && distance < 1)
            #expect(after.center.x <= 287)
            #expect(after.center.y == 13)
            #expect(after.glintPhase != before.glintPhase)
            #expect(after.dashPhase != before.dashPhase)
        }
    }

    @Test func departsOnceFromCurrentPosition() {
        let taxi = FlightRunway(elapsed: 10, departureElapsed: nil, reduceMotion: false).pose(width: 180)
        let start = FlightRunway(elapsed: 10, departureElapsed: 0, reduceMotion: false).pose(width: 180)
        #expect(start == taxi)
        let climb = FlightRunway(elapsed: 10.8, departureElapsed: 0.8, reduceMotion: false).pose(width: 180)
        #expect(climb.center.x > start.center.x)
        #expect(climb.center.y < start.center.y)
        #expect(climb.degrees < 0)
        #expect(climb.opacity > 0 && climb.opacity < 1)
        for seconds in [1.5, 3.0] {
            let end = FlightRunway(elapsed: 10 + seconds, departureElapsed: seconds, reduceMotion: false).pose(width: 180)
            #expect(end.opacity == 0)
        }
    }

    @Test func reducedMotionFreezesAllEffectsEvenOnNarrowRunway() {
        let start = FlightRunway(elapsed: 0, departureElapsed: nil, reduceMotion: true).pose(width: 20)
        let later = FlightRunway(elapsed: 18.14, departureElapsed: 1, reduceMotion: true).pose(width: 20)
        #expect(start == later)
        #expect(start.center == CGPoint(x: 10, y: 13))
        #expect(start.opacity == 1)
        #expect(start.degrees == 0)
    }
}
