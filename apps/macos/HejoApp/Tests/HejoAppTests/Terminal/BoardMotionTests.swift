import SwiftUI
import Testing
@testable import HejoApp

@Suite struct BoardMotionTests {
    @Test func alertPulsesBetweenDimAndWhiteTintEveryTwoPointEightSeconds() {
        let peak = BoardAlertPulse(at: 0)
        let dim = BoardAlertPulse(at: 1.4)
        #expect(peak.opacity == 1)
        #expect(peak.whiteMix == 0.28)
        #expect(dim.opacity == 0.44)
        #expect(dim.whiteMix == 0)
        #expect(BoardAlertPulse(at: 2.8).opacity == peak.opacity)
    }

    @Test func statusInkIsOpaqueForEveryKind() {
        for (kind, hex) in [(BoardDisplayKind.paging, 0xFFC53D as UInt32), (.arrived, 0x5FE0A0),
                            (.boarding, 0x75BAFF), (.error, 0xFF716E), (.departed, 0x959FAD)] {
            #expect(kind.boardInk == Color(hex: hex, opacity: 1))
        }
    }

    @Test func departureAndReducedMotionDisableBothTimelines() {
        for kind in BoardDisplayKind.allCases {
            #expect(!kind.animates(reduceMotion: true))
            #expect(kind.animates(reduceMotion: false) == (kind != .departed))
        }
    }

    @Test func kindsTakeTurnsEveryQuarterCycle() {
        let kinds: [BoardDisplayKind] = [.paging, .arrived, .boarding, .error]
        for (index, kind) in kinds.enumerated() {
            let phase = kind.flipPhase(at: Double(index) * 1.9 + 0.1)
            #expect(abs(phase - 0.1) < 1e-12)
        }
        #expect(BoardFlip.activeDuration < 1.9)
    }

    @Test func flapRotatesTopThenBottomAndReboundsBeforeResting() {
        func frame(_ time: Double) -> BoardFlip {
            .frame(at: BoardDisplayKind.paging.flipPhase(at: time), index: 0, character: "A")
        }
        guard case let .upper(top) = frame(0.2),
              case let .lower(bottom) = frame(0.6),
              case let .lower(rebound) = frame(0.86) else {
            Issue.record("상단 회전, 하단 회전, 착지 반동 순서가 달라짐")
            return
        }
        #expect(top < 0 && top > -90)
        #expect(bottom > 0 && bottom < 90)
        #expect(rebound > 0 && rebound < bottom)
        #expect(frame(1) == .still)
        #expect(frame(7.59) == .still)
        #expect(frame(7.6) == frame(0))
    }

    @Test func lettersStartAt118MillisecondIntervalsAndPaddingStaysStill() {
        #expect(BoardFlip.frame(at: 0.117, index: 1, character: "R") == .still)
        #expect(BoardFlip.frame(at: 0.118, index: 1, character: "R") == .upper(0))
        #expect(BoardFlip.frame(at: 0.9, index: 7, character: " ") == .still)
        #expect(BoardFlip.frame(at: 0.9, index: 7, character: "G") != .still)
    }
}
