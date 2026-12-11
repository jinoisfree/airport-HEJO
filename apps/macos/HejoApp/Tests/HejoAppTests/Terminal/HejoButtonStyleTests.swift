// REQ-HV11-08: 공용 버튼 반응 수치가 한 곳에 있고 상태별로 설계대로 바뀌는지 본다.
import Testing
@testable import HejoApp

@Suite struct HejoButtonStyleTests {
    @Test func constantsMatchDesign() {
        #expect(HejoButtonMetrics.hoverDuration == 0.12)
        #expect(HejoButtonMetrics.pressDuration == 0.10)
        #expect(HejoButtonMetrics.pressedScale == 0.97)
        #expect(HejoButtonMetrics.hoverBrightness > 0)
        #expect(HejoButtonMetrics.pressedBrightness < 0)
        #expect(HejoButtonMetrics.rowPressedFill > HejoButtonMetrics.rowHoverFill)
    }

    @Test func standardPressShrinksAndDarkens() {
        #expect(HejoButtonMetrics.scale(kind: .standard, pressed: true, enabled: true, reduceMotion: false) == 0.97)
        #expect(HejoButtonMetrics.brightness(kind: .standard, hovered: true, pressed: true, enabled: true) < 0)
        #expect(HejoButtonMetrics.brightness(kind: .standard, hovered: true, pressed: false, enabled: true) > 0)
        #expect(HejoButtonMetrics.opacity(kind: .standard, hovered: false, pressed: false, enabled: true) < 1)
        #expect(HejoButtonMetrics.opacity(kind: .standard, hovered: true, pressed: false, enabled: true) == 1)
    }

    @Test func rowDoesNotShrinkButFillsBackground() {
        #expect(HejoButtonMetrics.scale(kind: .row, pressed: true, enabled: true, reduceMotion: false) == 1)
        #expect(HejoButtonMetrics.rowFill(kind: .row, hovered: true, pressed: false, enabled: true)
            == HejoButtonMetrics.rowHoverFill)
        #expect(HejoButtonMetrics.rowFill(kind: .row, hovered: true, pressed: true, enabled: true)
            == HejoButtonMetrics.rowPressedFill)
        #expect(HejoButtonMetrics.brightness(kind: .row, hovered: true, pressed: true, enabled: true) == 0)
    }

    @Test func disabledDoesNotReact() {
        for kind in [HejoButtonStyle.Kind.standard, .row] {
            #expect(HejoButtonMetrics.scale(kind: kind, pressed: true, enabled: false, reduceMotion: false) == 1)
            #expect(HejoButtonMetrics.brightness(kind: kind, hovered: true, pressed: true, enabled: false) == 0)
            #expect(HejoButtonMetrics.rowFill(kind: kind, hovered: true, pressed: true, enabled: false) == 0)
            #expect(HejoButtonMetrics.opacity(kind: kind, hovered: false, pressed: false, enabled: false) == 1)
        }
    }

    @Test func reduceMotionKeepsSizeButStillDarkens() {
        #expect(HejoButtonMetrics.scale(kind: .standard, pressed: true, enabled: true, reduceMotion: true) == 1)
        #expect(HejoButtonMetrics.brightness(kind: .standard, hovered: false, pressed: true, enabled: true) < 0)
    }
}
