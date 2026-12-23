// 영어 번역 자료가 없을 때의 안내(핸드오프 6.4절). 한 번 닫으면 다시 보이지 않는다.
// 자료를 내려받거나 설정 창을 열지 않고 받는 곳만 알려 준다.
import AppKit
import SwiftUI

enum SkillTranslationHintRule {
    static let title = "한국어로 보려면 Mac 설정에서 번역 언어를 받아 주세요"
    /// macOS 27.2의 한국어 화면에 적힌 이름 그대로다.
    static let place = "시스템 설정 › 일반 › 언어 및 지역 › 번역 언어…"

    static func shows(language: SkillLanguage, english: SkillTranslationAvailability?, closed: Bool) -> Bool {
        language == .korean && english == .missing && !closed
    }
}

/// 보일 것이 없으면 높이가 0이다. 아래 칸과의 간격(10)은 보일 때만 스스로 둔다.
struct SkillTranslationHint: View {
    let language: SkillLanguage

    static let closedKey = "hejo.skills.translationHintClosed"

    @Environment(\.palette) private var palette
    @Environment(\.skillTranslationCenter) private var injectedCenter
    @Environment(\.skillTranslationDefaults) private var injectedDefaults
    @Local private var english: SkillTranslationAvailability?
    /// 닫자마자 화면을 다시 그리려고 둔다. 다음에 열 때는 저장한 값을 읽는다.
    @Local private var closedNow = false

    private var center: SkillTranslationCenter { injectedCenter ?? .shared }
    private var defaults: UserDefaults { injectedDefaults ?? .standard }
    private var closed: Bool { closedNow || defaults.bool(forKey: Self.closedKey) }
    private var shown: Bool { SkillTranslationHintRule.shows(language: language, english: english, closed: closed) }

    var body: some View {
        // 빈 화면에는 `.task`가 돌지 않으므로 빈 묶음을 둔다.
        VStack(spacing: 0) {
            if shown { row.padding(.bottom, 10) }
        }
        .task(id: language) {
            guard language == .korean, !closed else { return }
            english = await center.availability(of: .english)
        }
        // 설정에서 자료를 받고 돌아오면 안내를 거두고 보이는 글을 번역한다.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard shown else { return }
            Task { english = await center.availability(of: .english, fresh: true) }
        }
    }

    private var row: some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: "globe").font(.system(size: 13)).foregroundStyle(palette.dim).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(SkillTranslationHintRule.title).font(.system(size: 12.5)).foregroundStyle(palette.ink)
                Text(SkillTranslationHintRule.place).font(.system(size: 11.5)).foregroundStyle(palette.dim)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("skill.translation.hint")
            Spacer(minLength: 0)
            Button {
                defaults.set(true, forKey: Self.closedKey)
                closedNow = true
            } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.dim)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.hejo)
            .help("다시 보지 않아요")
            .accessibilityLabel("번역 안내 닫기")
            .accessibilityIdentifier("skill.translation.hint.close")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(palette.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct SkillTranslationDefaultsKey: EnvironmentKey {
    static var defaultValue: UserDefaults? { nil }
}

extension EnvironmentValues {
    /// 시험이 임시 저장소를 넣는 자리. 비어 있으면 `UserDefaults.standard`.
    var skillTranslationDefaults: UserDefaults? {
        get { self[SkillTranslationDefaultsKey.self] }
        set { self[SkillTranslationDefaultsKey.self] = newValue }
    }
}
