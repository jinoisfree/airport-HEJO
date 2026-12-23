// Mac 안 번역(macOS 26 이상, 메모리에만)과 설명서 표시. 겉모양(인자)은 다른 갈래가 쓰므로 바꾸지 않는다.
// 번역할 수 없으면(낮은 macOS, 언어 자료 없음, 실패·취소) 원문만 보이고 번역 버튼을 두지 않는다.
import SwiftUI

// MARK: 무엇을 보일지(순수 판정)

/// 번역 결과와 그 결과가 나온 원문. 글이 바뀐 뒤 늦게 온 결과를 가려내는 데 쓴다.
struct SkillTranslationResult: Equatable, Sendable {
    let source: String
    let translated: String
}

struct SkillLineShown: Equatable {
    let text: String
    let translated: Bool
}

enum SkillLineDisplay {
    static func resolve(text: String, enabled: Bool, result: SkillTranslationResult?, cached: String? = nil) -> SkillLineShown {
        guard enabled else { return SkillLineShown(text: text, translated: false) }
        if let result, result.source == text { return SkillLineShown(text: result.translated, translated: true) }
        if let cached { return SkillLineShown(text: cached, translated: true) }
        return SkillLineShown(text: text, translated: false)
    }
}

struct SkillDocumentShown: Equatable {
    let text: String
    let showsTag: Bool
    /// `원문 보기`·`번역 보기`. 번역이 없으면 `nil`(버튼 없음).
    let toggleTitle: String?
}

enum SkillDocumentDisplay {
    /// `original`은 그릴 원문, `originalChosenFor`는 사용자가 `원문 보기`를 누른 문서.
    static func resolve(markdown: String, language: SkillLanguage, original: String,
                        result: SkillTranslationResult?, originalChosenFor: String?) -> SkillDocumentShown {
        guard language == .korean, let result, result.source == markdown else {
            return SkillDocumentShown(text: original, showsTag: false, toggleTitle: nil)
        }
        if originalChosenFor == markdown { return SkillDocumentShown(text: original, showsTag: false, toggleTitle: "번역 보기") }
        return SkillDocumentShown(text: result.translated, showsTag: true, toggleTitle: "원문 보기")
    }
}

// MARK: 화면

/// `자동 번역` 표시(시안 `.tag`).
struct SkillAutoTranslatedTag: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Text("자동 번역")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.cardSubtle)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(height: 17)
            .background(palette.cardSubtle.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
            .accessibilityLabel("자동 번역")
            .accessibilityIdentifier("skill.translation.tag")
            .help("이 Mac이 번역한 글이에요")
    }
}

/// 스킬 원문(마크다운). 한국어면 기기 번역을 보이고 `원문 보기`로 바꿀 수 있다. 번역할 수 없으면 원문만 보인다.
struct SkillDocumentView: View {
    let markdown: String
    let language: SkillLanguage

    /// 시안 `.md`의 최대 높이.
    static let maxHeight: CGFloat = 270

    @Environment(\.palette) private var palette
    @Environment(\.skillTranslationCenter) private var injectedCenter
    @Local private var result: SkillTranslationResult?
    @Local private var originalChosenFor: String?
    @Local private var contentHeight: CGFloat = SkillDocumentView.maxHeight

    private struct TaskKey: Equatable {
        let markdown: String
        let language: SkillLanguage
    }

    var body: some View {
        let plan = SkillDocumentPlanMemo.plan(for: markdown)
        let shown = SkillDocumentDisplay.resolve(markdown: markdown, language: language, original: plan.original,
                                                 result: result, originalChosenFor: originalChosenFor)
        VStack(alignment: .leading, spacing: 6) {
            if let title = shown.toggleTitle {
                HStack(spacing: 7) {
                    if shown.showsTag { SkillAutoTranslatedTag() }
                    Spacer(minLength: 0)
                    Button {
                        originalChosenFor = shown.showsTag ? markdown : nil
                    } label: {
                        Text(title).font(.system(size: 12, weight: .semibold)).underline().foregroundStyle(palette.cardSubtle)
                    }
                    .buttonStyle(.hejo)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("skill.document.toggle")
                    .help(shown.showsTag ? "번역하기 전 글을 보여요" : "이 Mac이 번역한 글을 보여요")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(SkillDocumentPlan.chunks(shown.text).enumerated()), id: \.offset) { _, chunk in
                        // 채팅 서식 부품을 그대로 쓴다. 글자만 그리고 http(s) 링크만 연다.
                        FormattedMessageText(source: chunk, style: MessageTextStyle(bodySize: 12.5), onMention: { _ in }, onFlight: { _ in })
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(max(contentHeight, 1), Self.maxHeight))
            .background(Color(hex: palette.isDark ? 0x2B2D34 : 0xFFFFFF), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(palette.isDark ? Color(hex: 0x3A3D45) : Color.black.opacity(0.12), lineWidth: 1))
            .accessibilityIdentifier("skill.document")
        }
        .task(id: TaskKey(markdown: markdown, language: language)) {
            guard language == .korean else { return }
            let center = injectedCenter ?? .shared
            // 번역하는 동안에는 원문이 보인다.
            guard let translated = await center.translateDocument(plan), !Task.isCancelled else { return }
            result = SkillTranslationResult(source: markdown, translated: translated)
        }
    }
}

/// 짧은 영어 글 한 줄. `enabled`면 기기 번역으로 바꾸고 `자동 번역` 표시를 붙인다. 번역할 수 없으면 원문 그대로 보인다.
struct SkillTranslatedText: View {
    let text: String
    let enabled: Bool
    var lineLimit: Int?
    var showsTag = false

    @Environment(\.skillTranslationCenter) private var injectedCenter
    @Local private var result: SkillTranslationResult?

    private struct TaskKey: Equatable {
        let text: String
        let enabled: Bool
    }

    var body: some View {
        let center = injectedCenter ?? .shared
        let shown = SkillLineDisplay.resolve(text: text, enabled: enabled, result: result, cached: enabled ? center.cached(text) : nil)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(shown.text).lineLimit(lineLimit)
            if showsTag, shown.translated { SkillAutoTranslatedTag() }
        }
        // 목록에서 줄이 화면 밖으로 나가면 이 일이 취소되고, 아직 보내지 않은 요청은 줄에서 빠진다.
        .task(id: TaskKey(text: text, enabled: enabled)) {
            guard enabled, let translated = await center.translate(text) else { return }
            result = SkillTranslationResult(source: text, translated: translated)
        }
    }
}

/// 같은 문서를 화면이 다시 그려질 때마다 새로 나누지 않게 최근 것만 기억한다(메모리).
@MainActor
enum SkillDocumentPlanMemo {
    private static var entries: [(markdown: String, plan: SkillDocumentPlan)] = []

    static func plan(for markdown: String) -> SkillDocumentPlan {
        if let hit = entries.first(where: { $0.markdown == markdown }) { return hit.plan }
        let plan = SkillDocumentPlan.make(markdown)
        entries.append((markdown, plan))
        if entries.count > 4 { entries.removeFirst() }
        return plan
    }
}
