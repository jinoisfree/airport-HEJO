// Mac 안 번역(macOS 26 이상, 메모리에만)과 설명서 표시. 뼈대: T1 갈래가 채운다. 겉모양(인자)은 다른 갈래가 쓰므로 바꾸지 않는다.
import SwiftUI

/// 스킬 원문(마크다운). 한국어면 기기 번역을 보이고 `원문 보기`로 바꿀 수 있다. 번역할 수 없으면 원문만 보인다.
struct SkillDocumentView: View {
    let markdown: String
    let language: SkillLanguage
    var body: some View { Text(markdown) }
}

/// 짧은 영어 글 한 줄. `enabled`면 기기 번역으로 바꾸고 `자동 번역` 표시를 붙인다. 번역할 수 없으면 원문 그대로 보인다.
struct SkillTranslatedText: View {
    let text: String
    let enabled: Bool
    var lineLimit: Int?
    var showsTag = false
    var body: some View { Text(text).lineLimit(lineLimit) }
}
