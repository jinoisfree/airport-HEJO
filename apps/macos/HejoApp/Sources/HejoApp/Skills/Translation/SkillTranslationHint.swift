// 번역 자료가 없을 때의 안내 한 줄(핸드오프 6.4절). L1 갈래가 채운다. 보일 것이 없으면 자리도 차지하지 않는다.
import SwiftUI

struct SkillTranslationHint: View {
    let language: SkillLanguage

    static let closedKey = "hejo.skills.translationHintClosed"

    var body: some View { EmptyView() }
}
