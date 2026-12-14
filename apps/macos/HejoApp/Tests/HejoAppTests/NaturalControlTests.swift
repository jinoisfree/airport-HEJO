import Foundation
import Testing
@testable import HejoApp

@MainActor
struct NaturalControlTests {
    @Test func directInputOnly() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        for text in ["“알림 꺼 줘”", "알림 꺼 줘라고 했어", "알림 꺼\n줘", "알림 꺼 줘 말고 켜 줘", "테마 바꿔 줘", "도구 꺼 줘", "채팅 보여 줘"] {
            let result = NaturalControl.handle(text, context: context) { _ in
                Issue.record("일반 대화를 변경 요청으로 해석했어요.")
                return false
            }
            #expect(result == nil)
        }
        let current = NaturalControl.handle("현재 테마 알려 줘", context: context) { _ in
            Issue.record("조회에는 확인이 필요 없어요.")
            return false
        }
        #expect(current?.contains("시스템 따름") == true)
        context.store.notificationSound = false
        let sound = NaturalControl.handle("알림 소리 보여 줘", context: context) { _ in
            Issue.record("조회로 소리를 켜면 안 돼요.")
            return false
        }
        #expect(sound?.contains("끔") == true)
    }

    @Test func canceledOrStale() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        let canceled = NaturalControl.handle("테마를 다크로 바꿔 줘", context: context) { detail in
            #expect(detail.contains("시스템 따름 → 다크"))
            return false
        }
        #expect(canceled?.contains("취소") == true)
        #expect(context.store.theme == .system)
        let stale = NaturalControl.handle("다크 모드로 바꿔 줘", context: context) { _ in
            context.general.setTheme(.light)
            return true
        }
        #expect(stale?.contains("다시 요청") == true)
        #expect(context.store.theme == .light)
    }

    @Test func readsBackSettingsAndDetectsFailedWrite() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        func apply(_ text: String) -> String? {
            NaturalControl.handle(text, context: context) { _ in true }
        }
        #expect(apply("채팅을 크게 보여 줘")?.contains("15") == true)
        #expect(apply("펫을 작게 해")?.contains("90%") == true)
        #expect(apply("펫 크기를 201%로 바꿔 줘")?.contains("25~200%") == true)
        #expect(apply("중요한 알림만 받아")?.contains("실패") == true)
        #expect(apply("질문 알림 꺼 줘") != nil)
        #expect(apply("알림 소리 꺼 줘") != nil)
        #expect(apply("테마를 다크로 설정해 주세요.") != nil)
        #expect(apply("보내기 키를 ⌘+Enter로 바꿔 줘") != nil)
        let restored = navigationFixture(defaults)
        #expect(restored.store.bodyTextSize == .large)
        #expect(restored.pet.scalePercent == 90)
        #expect(restored.store.notificationPreferences.enabledKinds == [.approval, .failed])
        #expect(!restored.store.notificationSound)
        #expect(restored.store.theme == .dark)
        #expect(restored.store.sendKey == .commandEnter)
        context.pet.onAction = { _ in }
        #expect(apply("말풍선 켜 줘")?.contains("확인하지 못했어요") == true)
        #expect(!context.pet.bubbleAlwaysShown)
    }
}
