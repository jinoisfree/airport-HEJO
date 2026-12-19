// 펫 설정(UserDefaults) 기본값·범위·보관 규칙과 펫 이름 규칙 시험. 임시 도메인만 쓰고 표준 도메인은 건드리지 않는다.
import Foundation
import Testing
@testable import HejoApp

@Suite struct PetSettingsTests {
    private func make() -> (PetSettings, UserDefaults, () -> Void) {
        let (defaults, _, cleanup) = TestDefaults.make("pet-settings")
        return (PetSettings(defaults: defaults), defaults, cleanup)
    }

    // 규칙: 값이 없으면 기본값 — 이름 hejo, 크기 100%, 말풍선 항상 보이기 꺼짐, 바로 답하기 켬, 세 손가락 탭 켬, 쉬기 꺼짐, 위치 없음.
    @Test func defaults() {
        let (settings, _, cleanup) = make(); defer { cleanup() }
        #expect(settings.name == "hejo")
        #expect(settings.scalePercent == 100 && settings.scale == 1)
        #expect(!settings.bubbleAlwaysShown)
        #expect(settings.bubbleReplyEnabled)
        #expect(settings.threeTapEnabled)
        #expect(!settings.paused)
        #expect(settings.position == nil)
        #expect(settings.lastTerminalMode == .full)
        #expect(!settings.lightPinned)
        #expect(settings.terminalFrame(for: .full) == nil)
        #expect(settings.terminalFrame(for: .light) == nil)
    }

    // 규칙: 크기는 25~200%로 자른다. 이상한 값(NaN)은 100%.
    @Test func scaleIsClamped() {
        let (settings, defaults, cleanup) = make(); defer { cleanup() }
        settings.scalePercent = 5; #expect(settings.scalePercent == 25)
        settings.scalePercent = 900; #expect(settings.scalePercent == 200)
        settings.scalePercent = 125; #expect(settings.scale == 1.25)
        defaults.set(Double.nan, forKey: "hejo.pet.scalePercent"); #expect(settings.scalePercent == 100)
    }

    // 규칙: 저장한 값은 다시 만들어도 그대로다(이름은 공백을 정리해 저장). 잘못된 저장 이름은 기본 이름으로 돌아간다.
    @Test func valuesRoundTrip() {
        let (settings, defaults, cleanup) = make(); defer { cleanup() }
        settings.name = "  콩이   두 번째  "
        settings.bubbleAlwaysShown = true
        settings.bubbleReplyEnabled = false
        settings.threeTapEnabled = false
        settings.paused = true
        settings.position = CGPoint(x: 120.5, y: 40)
        let again = PetSettings(defaults: defaults)
        #expect(again.name == "콩이 두 번째")
        #expect(again.bubbleAlwaysShown && !again.bubbleReplyEnabled && !again.threeTapEnabled && again.paused)
        #expect(again.position == CGPoint(x: 120.5, y: 40))
        settings.position = nil
        #expect(again.position == nil)
        defaults.set(String(repeating: "가", count: 21), forKey: "hejo.pet.name")
        #expect(again.name == "hejo")
    }

    // 규칙: 펫 설정 키는 전부 `hejo.pet.` 아래에 있고 인증 정보(토큰·비밀번호·키체인)를 담는 항목이 없다.
    @Test func keysCarryNoCredentials() {
        let (settings, defaults, cleanup) = make(); defer { cleanup() }
        settings.name = "a"; settings.scalePercent = 80; settings.bubbleAlwaysShown = true; settings.bubbleReplyEnabled = true
        settings.threeTapEnabled = true; settings.position = CGPoint(x: 1, y: 2); settings.paused = true
        settings.lastTerminalMode = .light
        settings.lightPinned = true
        settings.setTerminalFrame(CGRect(x: 20, y: 10, width: 1200, height: 840), for: .full)
        settings.setTerminalFrame(CGRect(x: 40, y: 50, width: 420, height: 800), for: .light)
        let keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("hejo.") }
        #expect(keys.count == 14)
        #expect(keys.allSatisfy { $0.hasPrefix("hejo.pet.") })
        let banned = ["token", "password", "secret", "credential", "key", "auth"]
        for key in keys { for word in banned { #expect(!key.lowercased().contains(word), "\(key)") } }
    }

    // 규칙: 펫 이름은 1~20자, 공백만이거나 제어 문자가 있으면 거절한다.
    @Test func nameValidation() {
        #expect(PetIdentity.validationMessage(for: "hejo") == nil)
        #expect(PetIdentity.validationMessage(for: "   ") == "펫 이름을 입력해 주세요.")
        #expect(PetIdentity.validationMessage(for: String(repeating: "a", count: 20)) == nil)
        #expect(PetIdentity.validationMessage(for: String(repeating: "a", count: 21)) == "이름은 20자까지 입력할 수 있어요.")
        #expect(PetIdentity.validationMessage(for: "a\u{0007}b") == "표시할 수 있는 문자로 이름을 입력해 주세요.")
    }

    // 규칙: 설정 창 펫 탭의 이름 입력은 옛 창과 같은 규칙·같은 문구로 거절하고, 통과하면 공백을 정리해 같은 키에 저장한다.
    @MainActor @Test func settingsTabNameUsesSameRules() {
        let (settings, defaults, cleanup) = make(); defer { cleanup() }
        let model = PetSettingsModel(settings: settings)
        for input in ["   ", String(repeating: "a", count: 21), "a\u{0007}b"] {
            #expect(!model.commitName(input) && model.nameIsInvalid && model.nameHint == PetIdentity.validationMessage(for: input))
        }
        #expect(defaults.string(forKey: "hejo.pet.name") == nil)
        #expect(model.commitName("  콩이   두 번째  ") && !model.nameIsInvalid)
        #expect(defaults.string(forKey: "hejo.pet.name") == "콩이 두 번째" && model.name == "콩이 두 번째")
    }

    // 규칙: 받침에 따라 조사가 바뀐다(이/가, 과/와).
    @Test func koreanParticles() {
        #expect(PetIdentity.subject("콩") == "콩이" && PetIdentity.subject("hejo") == "hejo가" && PetIdentity.subject("하나") == "하나가")
        #expect(PetIdentity.greeting("콩") == "콩과 함께" && PetIdentity.greeting("하나") == "하나와 함께")
    }

    // 규칙: 설정 창의 미리보기 이름표는 원본의 자세 아홉 가지에 따라보기 둘과 졸기 하나를 더한 열두 개이고, 졸기는 한 바퀴를 모두 보여 준다.
    @Test func previewNames() {
        #expect(PetPreview.names.count == 12)
        #expect(PetPreview.names.last == "조는 중" && PetPreview.names[0] == "쉬는 중")
        #expect(PetPreview.seconds(forRow: 11) == PetAnimationTimeline.dozeCycle)
        #expect(PetPreview.seconds(forRow: 3) == 2 && PetPreview.pointerSeconds == 15)
    }
}
