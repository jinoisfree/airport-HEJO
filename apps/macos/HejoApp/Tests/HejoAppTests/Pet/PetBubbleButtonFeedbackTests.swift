// hejo-v1-1 REQ-HV11-08 AC-02(갈래 PET): 펫 말풍선의 AppKit 버튼(알약 단추·답장 보내기)이 SwiftUI 공용 스타일과 같은 수치
// (`HejoButtonMetrics`)로 올림·누름 반응을 내는지 본다. 화면에 띄우지 않고 버튼의 상태와 층 값·애니메이션 시간을 읽는다.
import AppKit
import Testing
@testable import HejoApp

@Suite @MainActor struct PetBubbleButtonFeedbackTests {
    private func pill() -> BubbleActionButton {
        let button = BubbleActionButton(title: "허락")
        button.frame = CGRect(x: 0, y: 0, width: 100, height: 24)
        button.reduceMotion = { false }
        button.layout()
        return button
    }

    // 규칙: 올리면 0.12초 동안 밝아진다(불투명도 쉬는 값 → 1, 흰 덮개 +밝기). 내리면 쉬는 모양으로 돌아간다.
    @Test func hoverBrightensWithTheSharedMetrics() throws {
        let button = pill()
        #expect(abs(button.alphaValue - CGFloat(HejoButtonMetrics.restingOpacity)) < 1e-6)
        #expect(button.shadeLayer.opacity == 0)
        button.mouseEntered(with: try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                                       windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
        #expect(button.hovered)
        #expect(button.alphaValue == 1)
        #expect(abs(Double(button.shadeLayer.opacity) - HejoButtonMetrics.hoverBrightness) < 1e-6)
        #expect(button.shadeLayer.backgroundColor == NSColor.white.cgColor)
        #expect(button.shadeLayer.animation(forKey: "hejo.feedback.opacity")?.duration == HejoButtonMetrics.hoverDuration)
        #expect(button.layer?.transform.m11 == 1)                                     // 올림은 크기를 바꾸지 않는다
        button.setHovered(false)
        #expect(!button.hovered && button.shadeLayer.opacity == 0)
    }

    // 규칙: 누르면 0.10초 동안 0.97배로 줄고 어두워진다(검은 덮개). 떼면 돌아간다.
    @Test func pressShrinksAndDarkens() {
        let button = pill()
        button.setHovered(true)
        button.setPressed(true)
        #expect(button.feedbackScale == HejoButtonMetrics.pressedScale)
        #expect(abs((button.layer?.transform.m11 ?? 0) - HejoButtonMetrics.pressedScale) < 1e-6)
        #expect(abs(Double(button.shadeLayer.opacity) - abs(HejoButtonMetrics.pressedBrightness)) < 1e-6)
        #expect(button.shadeLayer.backgroundColor == NSColor.black.cgColor)
        #expect(button.layer?.animation(forKey: "hejo.feedback.transform")?.duration == HejoButtonMetrics.pressDuration)
        // 가운데를 기준으로 준다(왼쪽 아래 모서리로 쏠리지 않는다).
        let center = CGPoint(x: 50, y: 12).applying(CATransform3DGetAffineTransform(button.layer!.transform))
        #expect(abs(center.x - 50) < 1e-6 && abs(center.y - 12) < 1e-6)
        button.setPressed(false)
        #expect(button.layer?.transform.m11 == 1)
    }

    // 규칙: 비활성 버튼은 올림·누름에 반응하지 않는다.
    @Test func disabledDoesNotReact() {
        let button = pill()
        button.isEnabled = false
        button.setHovered(true)
        button.setPressed(true)
        #expect(!button.hovered && !button.pressed)
        #expect(button.layer?.transform.m11 == 1 && button.shadeLayer.opacity == 0)
    }

    // 규칙: '동작 줄이기'에서는 누름에 크기 변화 없이 밝기만 바뀐다.
    @Test func reduceMotionKeepsSizeButDarkens() {
        let button = pill()
        button.reduceMotion = { true }
        button.setPressed(true)
        #expect(button.layer?.transform.m11 == 1)
        #expect(button.shadeLayer.opacity > 0 && button.shadeLayer.backgroundColor == NSColor.black.cgColor)
    }

    // 규칙: 답장 보내기 단추도 같은 반응을 내고, 비활성일 때는 불투명도 0.4로 반응 없이 머문다.
    @Test func replySendButtonUsesTheSameFeedback() {
        let card = BubbleReplyCard(frame: CGRect(x: 0, y: 0, width: 231, height: 46))
        card.send.reduceMotion = { false }
        card.aim(nil)                                                                   // 펫 컨트롤러가 상태를 반영하는 길
        card.layout()
        #expect(!card.send.isEnabled && card.send.alphaValue == 0.4)                 // 받을 대상·글이 없어 비활성
        card.send.setHovered(true)
        #expect(!card.send.hovered && card.send.alphaValue == 0.4)
        card.send.isEnabled = true
        card.send.setHovered(true)
        card.send.setPressed(true)
        #expect(card.send.alphaValue == 1 && abs((card.send.layer?.transform.m11 ?? 0) - HejoButtonMetrics.pressedScale) < 1e-6)
        #expect(card.send.shadeLayer.cornerRadius == 14)
    }
}
