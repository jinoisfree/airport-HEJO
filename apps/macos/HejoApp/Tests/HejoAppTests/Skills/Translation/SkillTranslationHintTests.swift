// 번역 안내와 번역 부품을 실제 창에 올려 본다. 번역기는 가짜이고 닫은 기록은 임시 저장소에만 남는다.
import AppKit
import Observation
import SwiftUI
import Testing

@testable import HejoApp

private actor HintTranslator: SkillTranslating {
    private var states: [SkillSourceLanguage: SkillTranslationAvailability]
    private(set) var checks = 0
    private(set) var sent: [String] = []

    init(_ states: [SkillSourceLanguage: SkillTranslationAvailability]) { self.states = states }

    func set(_ language: SkillSourceLanguage, _ state: SkillTranslationAvailability) { states[language] = state }

    func availability(of language: SkillSourceLanguage) async -> SkillTranslationAvailability {
        checks += 1
        return states[language] ?? .installed
    }

    func translate(_ texts: [String], from language: SkillSourceLanguage) async throws -> [String] {
        sent += texts
        return texts.map { "번역 " + $0 }
    }
}

/// 안내가 차지한 높이.
@MainActor @Observable
private final class HintBox {
    var language: SkillLanguage = .korean
    @ObservationIgnored var height: CGFloat = -1
}

private struct HintStage: View {
    let box: HintBox
    let center: SkillTranslationCenter
    let defaults: UserDefaults

    var body: some View {
        VStack(spacing: 0) {
            SkillTranslationHint(language: box.language)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { box.height = $0 }
            Color.clear
        }
        .environment(\.palette, TerminalPalette.make(isDark: true))
        .environment(\.skillTranslationCenter, center)
        .environment(\.skillTranslationDefaults, defaults)
    }
}

@MainActor
@Suite(.serialized, .oneWindow) struct SkillTranslationHintTests {
    private static let hint = "skill.translation.hint"
    private static let close = "skill.translation.hint.close"

    private func show(_ box: HintBox, _ translator: HintTranslator, _ defaults: UserDefaults) -> NSWindow {
        RowInteraction.show(HintStage(box: box, center: SkillTranslationCenter(translator: translator), defaults: defaults),
                            size: CGSize(width: 520, height: 200))
    }

    private func count(_ window: NSWindow) -> Int { RowInteraction.find(window, identifier: Self.hint).count }

    @Test func 영어_자료가_없으면_안내를_한_번_보이고_닫으면_다시_보이지_않는다() async throws {
        let made = TestDefaults.make("skill-hint")
        defer { made.cleanup() }
        let translator = HintTranslator([.english: .missing])
        let box = HintBox()
        let window = show(box, translator, made.defaults)
        #expect(await waitUntil(timeout: .seconds(10)) { count(window) == 1 })
        #expect(box.height > 0)
        let texts = RowInteraction.nodes(window).compactMap(\.text).joined(separator: "\n")
        #expect(texts.contains("한국어로 보려면 Mac 설정에서 번역 언어를 받아 주세요"))
        #expect(texts.contains("시스템 설정 › 일반 › 언어 및 지역 › 번역 언어…"))

        let button = try #require(RowInteraction.find(window, identifier: Self.close).first)
        #expect(button.label == "번역 안내 닫기")
        await SkillClick.click(window, button)
        #expect(await waitUntil(timeout: .seconds(10)) { count(window) == 0 && box.height == 0 })
        // 닫은 기록 하나만 남긴다.
        #expect(made.defaults.persistentDomain(forName: made.name)?.keys.sorted() == [SkillTranslationHint.closedKey])
        #expect(made.defaults.bool(forKey: SkillTranslationHint.closedKey))
        RowInteraction.close(window)

        // 다시 열어도 보이지 않고 자료를 확인하지도 않는다.
        let checks = await translator.checks
        let reopenedBox = HintBox()
        let reopened = show(reopenedBox, translator, made.defaults)
        defer { RowInteraction.close(reopened) }
        #expect(await waitUntil(timeout: .seconds(10)) { reopenedBox.height == 0 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(count(reopened) == 0)
        #expect(reopenedBox.height == 0)
        #expect(await translator.checks == checks)
    }

    @Test(arguments: [
        [SkillSourceLanguage.english: SkillTranslationAvailability.unsupported, .chinese: .unsupported, .japanese: .unsupported],
        // 영어만 있으면 다른 언어의 자료가 없어도 안내하지 않는다.
        [.english: .installed, .chinese: .missing, .japanese: .missing],
    ])
    func 받을_수_없거나_영어_자료가_있으면_안내도_자리도_없다(states: [SkillSourceLanguage: SkillTranslationAvailability]) async throws {
        let made = TestDefaults.make("skill-hint")
        defer { made.cleanup() }
        let translator = HintTranslator(states)
        let box = HintBox()
        let window = show(box, translator, made.defaults)
        defer { RowInteraction.close(window) }
        var checked = false
        for _ in 0..<400 where !checked {
            checked = await translator.checks > 0
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(checked)
        try await Task.sleep(for: .milliseconds(200))
        #expect(count(window) == 0)
        #expect(box.height == 0)
    }

    @Test func 원문을_고르면_안내가_없고_한국어로_바꾸면_보인다() async throws {
        let made = TestDefaults.make("skill-hint")
        defer { made.cleanup() }
        let translator = HintTranslator([.english: .missing])
        let box = HintBox()
        box.language = .original
        let window = show(box, translator, made.defaults)
        defer { RowInteraction.close(window) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(count(window) == 0)
        #expect(await translator.checks == 0)
        box.language = .korean
        #expect(await waitUntil(timeout: .seconds(10)) { count(window) == 1 })
        box.language = .original
        #expect(await waitUntil(timeout: .seconds(10)) { count(window) == 0 && box.height == 0 })
    }

    @Test func 안내_규칙은_한국어이고_영어_자료가_없고_닫지_않았을_때만_참이다() {
        for language in [SkillLanguage.korean, .original] {
            for english in [SkillTranslationAvailability?.none, .installed, .missing, .unsupported] {
                for closed in [false, true] {
                    let expected = language == .korean && english == .missing && !closed
                    #expect(SkillTranslationHintRule.shows(language: language, english: english, closed: closed) == expected)
                }
            }
        }
    }

    @Test func 원문과_빈_글은_번역기로_가지_않고_자료가_생기면_보이는_줄을_다시_번역한다() async throws {
        let translator = HintTranslator([.english: .missing])
        let center = SkillTranslationCenter(translator: translator)
        let window = RowInteraction.show(
            VStack {
                SkillTranslatedText(text: "Shown row text", enabled: true, showsTag: true)
                SkillTranslatedText(text: "Original row text", enabled: false, showsTag: true)
                SkillTranslatedText(text: "", enabled: true, showsTag: true)
                SkillTranslatedText(text: "整理会议记录", enabled: true)
            }
            .environment(\.palette, TerminalPalette.make(isDark: true))
            .environment(\.skillTranslationCenter, center),
            size: CGSize(width: 520, height: 200))
        defer { RowInteraction.close(window) }
        func texts() -> [String] { RowInteraction.nodes(window).compactMap(\.text) }

        // 영어 자료가 없어도 중국어 줄은 번역된다.
        #expect(await waitUntil(timeout: .seconds(10)) { texts().contains("번역 整理会议记录") })
        #expect(texts().contains("Shown row text"))
        #expect(!texts().contains("자동 번역"))

        await translator.set(.english, .installed)
        #expect(await center.availability(of: .english, fresh: true) == .installed)
        #expect(await waitUntil(timeout: .seconds(10)) { texts().contains("번역 Shown row text") })
        #expect(texts().filter { $0 == "자동 번역" }.count == 1)
        #expect(texts().contains("Original row text"))
        #expect(await translator.sent.sorted() == ["Shown row text", "整理会议记录"])
    }
}
