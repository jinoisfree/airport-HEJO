import HejoCore
import Testing

@testable import HejoApp

@MainActor
struct FlightGateTests {
    @Test func flipChangesFaceAtEdgeAndFinishesUpright() {
        let running = FlightGatePlate(number: 7, state: .running, reduceMotion: false)
        var done = FlightGatePlate(number: 7, state: .done, reduceMotion: false)
        #expect(FlightGate.flipDuration == 0.64)
        #expect(running.frameState.face == .running)
        #expect(running.frameState.degrees == 0)
        #expect(done.frameState.face == .done)
        #expect(done.frameState.degrees == 0)

        // 같은 행에 SwiftUI가 전달하는 보간값을 앞면부터 뒷면까지 고정해 본다.
        done.animatableData = running.animatableData
        #expect(done.frameState == running.frameState)
        done.animatableData = 0.25
        #expect(done.frameState.face == .running)
        #expect(done.frameState.degrees == 45)
        done.animatableData = 0.5
        #expect(done.frameState.face == .done)
        #expect(done.frameState.degrees == -90)
        done.animatableData = 0.75
        #expect(done.frameState.face == .done)
        #expect(done.frameState.degrees == -45)
        done.animatableData = 1
        #expect(done.frameState.face == .done)
        #expect(done.frameState.degrees == 0)
    }

    @Test func failureAndReducedMotionIgnoreInFlightRotation() {
        for (state, reduced) in [(ActivityState.failed, false), (.failed, true), (.running, true), (.done, true)] {
            var plate = FlightGatePlate(number: 2, state: state, reduceMotion: reduced)
            for progress in [0.0, 0.25, 0.5, 1.0] {
                plate.animatableData = progress
                #expect(plate.frameState.face == state)
                #expect(plate.frameState.degrees == 0)
            }
        }
    }
}
