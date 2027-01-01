// HEJO v1 8단계(갈래 D, F3). ⌥↩(끼워 넣기)의 문구·숨김이 `SteerBehavior` 하나로 정해지는지 본다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite struct SteerBehaviorTests {
    @Test func titlesAreHonestPerBehavior() {
        #expect(SteerBehavior.steers.title == "끼워 넣어 보내기")
        #expect(SteerBehavior.interrupts.title == "현재 답을 멈추고 새로 시작")
        #expect(SteerBehavior.unknown.title == "끼워 넣기를 시도")
        #expect(SteerBehavior.steers.caution == nil)
        #expect(SteerBehavior.interrupts.caution == nil)
        #expect(SteerBehavior.unknown.caution == "현재 답에 반영되지 않을 수 있어요")
        #expect(SteerBehavior.unknown.helpText == "끼워 넣기를 시도 · 현재 답에 반영되지 않을 수 있어요")
        #expect(SteerBehavior.steers.helpText == SteerBehavior.steers.title)
    }

    @Test func deliveredLineFollowsBehavior() {
        #expect(SteerBehavior.steers.deliveredText == "진행 중인 답에 끼워 넣었어요")
        #expect(SteerBehavior.interrupts.deliveredText == "현재 답을 멈추고 새로 시작했어요")
        #expect(SteerBehavior.unknown.deliveredText.contains("반영되지 않았을 수 있어요"))
    }

    @Test func helpUsesOnlyTheSteerBehavior() {
        let (defaults, _, cleanup) = TestDefaults.make("steer")
        defer { cleanup() }
        defaults.set("queue", forKey: ChatPreferences.Keys.defaultSendMode)
        let queueDefault = ChatPreferences(defaults: defaults)
        #expect(ComposerSendHints.help(queueDefault, running: true, steer: .unknown)
            == "대기열에 보내기 (⌥↩ 끼워 넣기를 시도 · 현재 답에 반영되지 않을 수 있어요)")
        defaults.set("steer", forKey: ChatPreferences.Keys.defaultSendMode)
        #expect(ComposerSendHints.help(ChatPreferences(defaults: defaults), running: true, steer: .unknown)
            == "끼워 넣기를 시도 · 현재 답에 반영되지 않을 수 있어요 (⌥↩ 대기열)")
        // 진행 중이 아니면 끼워 넣기 문구가 없다.
        for behavior in [SteerBehavior.steers, .interrupts, .unknown] {
            #expect(ComposerSendHints.help(queueDefault, running: false, steer: behavior) == "보내기 (↩)")
        }
        // 인자를 생략하면 `SteerBehavior.current`를 쓴다.
        #expect(ComposerSendHints.help(queueDefault, running: true) == ComposerSendHints.help(queueDefault, running: true, steer: .current))
    }

    @Test func deliveryLineUsesBehaviorOnlyForSteerMode() {
        let delivery = Delivery(
            id: "dlv_1", messageID: "msg_1", recipientProfile: "atlas", topicSessionID: "tsess_1", state: .running, replyMessageID: nil, error: nil)
        func line(_ mode: SendMode?, _ steer: SteerBehavior) -> String? {
            DeliveryStatusText.lines(deliveries: [delivery], mode: mode, members: [], steer: steer).first
        }
        #expect(line(.steer, .interrupts) == "atlas · 현재 답을 멈추고 새로 시작했어요")
        #expect(line(.steer, .steers) == "atlas · 진행 중인 답에 끼워 넣었어요")
        #expect(line(.steer, .unknown)?.contains("끼워 넣기를 시도했어요") == true)
        #expect(line(.queue, .interrupts) == "atlas · 답하는 중")
    }
}
