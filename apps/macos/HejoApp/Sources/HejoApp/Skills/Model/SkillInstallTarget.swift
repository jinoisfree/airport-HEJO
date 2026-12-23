// 설치 요청에 보낼 식별자와 공식 스킬과 이름이 같은지의 판단(핸드오프 6.3절). 상태가 없는 계산만 둔다.
import Foundation
import HejoCore

enum SkillInstallTarget {
    static let sameNameReason = "같은 이름의 공식 스킬이 있어 여기서는 설치할 수 없어요"

    /// `preview`·`scan`·`install`에 보낼 식별자. Hermes는 `/`가 없는 식별자를 이름 검색으로 바꿔 다른 스킬을 고를 수 있어
    /// ClawHub의 짧은 이름은 `clawhub/<이름>`으로 보낸다. 줄의 식별자와 작업 열쇠는 바꾸지 않는다.
    static func identifier(_ skill: HubSkill) -> String {
        SkillLedger.key(identifier: skill.identifier, source: skill.source)
    }

    static func isOfficial(source: String, identifier: String) -> Bool {
        source == "official" || identifier.hasPrefix("official/")
    }

    /// 공식이 아닌 스킬을 물었는데 공식 스킬이 왔는가. Hermes는 끝 이름이 공식과 같은 외부 식별자를 공식 스킬로 바꿔 준다.
    static func replacedByOfficial(_ skill: HubSkill, source: String, identifier: String) -> Bool {
        !isOfficial(source: skill.source, identifier: skill.identifier) && isOfficial(source: source, identifier: identifier)
    }

    static func replacedByOfficial(_ skill: HubSkill, _ preview: HubPreview) -> Bool {
        replacedByOfficial(skill, source: preview.source, identifier: preview.identifier)
    }
}
