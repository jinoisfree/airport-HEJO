// 번역한 글을 부르는 화면이 원하는 모양으로 그리게 한다. 목록 줄의 이름처럼 번역됐을 때만 원래 글을 옆에 둘 때 쓴다.
import SwiftUI

/// `enabled`면 기기 번역을 요청하고, 지금 보일 글과 번역 여부를 `content`에 준다. 번역할 수 없으면 원문이다.
struct SkillTranslated<Content: View>: View {
    let text: String
    let enabled: Bool
    @ViewBuilder let content: (SkillLineShown) -> Content

    @Environment(\.skillTranslationCenter) private var injectedCenter
    @Local private var result: SkillTranslationResult?

    private struct TaskKey: Equatable {
        let text: String
        let enabled: Bool
        /// 언어 자료가 새로 생기면 바뀌어, 보이는 줄을 다시 해 본다.
        let revision: Int
    }

    var body: some View {
        let center = injectedCenter ?? .shared
        content(SkillLineDisplay.resolve(text: text, enabled: enabled, result: result, cached: enabled ? center.cached(text) : nil))
            // 목록에서 줄이 화면 밖으로 나가면 이 일이 취소되고, 아직 보내지 않은 요청은 줄에서 빠진다.
            .task(id: TaskKey(text: text, enabled: enabled, revision: center.revision.value)) {
                guard enabled, let translated = await center.translate(text) else { return }
                result = SkillTranslationResult(source: text, translated: translated)
            }
    }
}
