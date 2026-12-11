// HEJO v1-1 신규(갈래 FONT, REQ-HV11-14 AC-01·02). 본문 글자 크기 저장값 해석과 저장 키. 격리된 UserDefaults 도메인만 쓴다.
import Foundation
import Testing

@testable import HejoApp

@MainActor
@Suite struct BodyTextSizeTests {
    // AC-02: 저장 키 이름과 접두어. 설정 저장소의 키 목록에도 들어 있다.
    @Test func keyNameIsChatBodySize() {
        #expect(BodyTextSize.key == "hejo.settings.chat.bodySize")
        #expect(SettingsKeys.chatBodySize == "hejo.settings.chat.bodySize")
        #expect(SettingsKeys.all.contains(BodyTextSize.key))
    }

    // AC-01: 선택지 네 개(작게 12 / 기본 13.5 / 크게 15 / 아주 크게 17), 기본은 기준 크기와 같다.
    @Test func fourChoicesInOrder() {
        #expect(BodyTextSize.allCases.map(\.rawValue) == [12, 13.5, 15, 17])
        #expect(BodyTextSize.allCases.map(\.label) == ["작게 12", "기본 13.5", "크게 15", "아주 크게 17"])
        #expect(BodyTextSize.defaultValue == .standard)
        #expect(CGFloat(BodyTextSize.standard.rawValue) == MarkdownMetrics.referenceBodySize)
    }

    // AC-02: 네 값은 그대로 읽힌다(Double·Int·문자열 아닌 숫자로 저장된 경우).
    @Test func storedFourValuesResolve() {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        for size in BodyTextSize.allCases {
            defaults.set(size.rawValue, forKey: BodyTextSize.key)
            #expect(BodyTextSize.read(from: defaults) == size)
        }
        defaults.set(12, forKey: BodyTextSize.key) // 정수로 저장돼도 같은 값
        #expect(BodyTextSize.read(from: defaults) == .small)
        defaults.set(Float(15), forKey: BodyTextSize.key)
        #expect(BodyTextSize.read(from: defaults) == .large)
    }

    // AC-02: 값이 없으면 13.5.
    @Test func missingValueIsStandard() {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        #expect(defaults.object(forKey: BodyTextSize.key) == nil)
        #expect(BodyTextSize.read(from: defaults) == .standard)
        #expect(BodyTextSize.resolve(nil) == .standard)
    }

    // AC-02: 네 값이 아니면 13.5(다른 숫자·음수·0·NaN·무한·문자열·불리언·배열).
    @Test func invalidValuesAreStandard() {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let invalid: [Any] = [14, 13, 16.5, 0, -15, 1000, Double.nan, Double.infinity, "15", "크게", true, false, [15], ["size": 15]]
        for value in invalid {
            defaults.set(value, forKey: BodyTextSize.key)
            #expect(BodyTextSize.read(from: defaults) == .standard, "\(value)")
            #expect(BodyTextSize.resolve(value) == .standard, "\(value)")
        }
    }

    // AC-01: 설정 저장소로 바꾸면 숫자로 저장되고, 새 저장소 인스턴스(앱 다시 켜기)에서도 같은 값이 읽힌다. 변경 알림도 온다.
    @Test func storePersistsAsNumberAndNotifies() {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let center = NotificationCenter()
        let store = SettingsStore(defaults: defaults, center: center)
        #expect(store.bodyTextSize == .standard)
        var keys: [String] = []
        let token = center.addObserver(forName: .hejoSettingsDidChange, object: nil, queue: nil) { keys.append($0.userInfo?["key"] as? String ?? "") }
        defer { center.removeObserver(token) }
        store.bodyTextSize = .extraLarge
        #expect(defaults.object(forKey: BodyTextSize.key) as? Double == 17)
        #expect(keys == [BodyTextSize.key])
        #expect(SettingsStore(defaults: defaults, center: NotificationCenter()).bodyTextSize == .extraLarge)
        #expect(BodyTextSizeSource(defaults: defaults, center: NotificationCenter()).size == .extraLarge)
    }

    // AC-01: 일반 탭 글. 선택 이름표와 AX 식별자는 상수 한 곳에 있다.
    @Test func generalTabTexts() {
        #expect(BodyTextSizeText.title == "본문 글자 크기")
        #expect(BodyTextSizeText.identifier == "settings.general.bodySize")
    }
}
