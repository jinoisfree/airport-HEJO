import Foundation
import Testing
@testable import HejoApp

@MainActor
struct VoicePreferencesTests {
    @Test("기본값과 저장, 목록 밖의 분은 기본값")
    func roundTrip() {
        let (defaults, _, cleanup) = TestDefaults.make("voice-preferences")
        defer { cleanup() }
        let first = VoicePreferences(defaults: defaults)
        #expect(first.greeting && first.keepsWhenClosed && first.idleMinutes == 3 && first.lastTopic == nil)
        let topic = VoicePreferences.LastTopic(serverKey: "epoch", topicID: "t", day: "2026-12-22")
        first.greeting = false
        first.keepsWhenClosed = false
        first.idleMinutes = 10
        first.lastTopic = topic
        let again = VoicePreferences(defaults: defaults)
        #expect(!again.greeting && !again.keepsWhenClosed && again.idleMinutes == 10 && again.lastTopic == topic)
        again.lastTopic = nil
        defaults.set(7, forKey: VoicePreferences.Key.idleMinutes)
        let last = VoicePreferences(defaults: defaults)
        #expect(last.lastTopic == nil && last.idleMinutes == 3)
    }
}
