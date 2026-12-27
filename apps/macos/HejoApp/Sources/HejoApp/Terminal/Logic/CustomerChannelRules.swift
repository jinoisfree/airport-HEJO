// HEJO v1 10단계(갈래 D). 고객 주제 출처 표시와 프로젝트 '고객 채널' 켜기·끄기의 글·검증. 순수 값이라 시험한다.
import Foundation
import HejoCore

/// 고객 주제의 출처와 시크릿 대화 표시(주제 행·채팅 머리).
enum CustomerOriginText {
    /// 뱃지 글자(`시크릿`·`인스타`·`톡톡`). 일반 주제면 `nil`. 모르는 출처는 원문 값 그대로.
    static func badge(for topic: Topic) -> String? {
        if topic.secret { return "시크릿" }
        guard topic.isCustomer, let origin = topic.origin else { return nil }
        return origin.sourceDisplayName
    }

    /// 뱃지 자리가 없는 관제실 작은 창에서 편명 줄 뒤에 같은 글자를 덧붙인다(`… · 시크릿`).
    static func line(_ base: String, topic: Topic) -> String {
        guard let badge = badge(for: topic) else { return base }
        return base + " · " + badge
    }

    /// 기존 접근성 라벨 **뒤에** 뱃지 글자를 덧붙인다(`…, 인스타`). 앞부분 형식은 그대로라 기존 라벨 검색이 깨지지 않는다.
    static func accessibilityLabel(_ base: String, topic: Topic) -> String {
        guard let badge = badge(for: topic) else { return base }
        return base + ", " + badge
    }
}

/// 프로젝트의 고객 채널 상태 글·연결 폼 규칙.
enum CustomerChannelText {
    static let inUse = "이 직원은 다른 프로젝트에 이미 연결돼 있어요"
    static let notAMember = "이 프로젝트의 직원만 고를 수 있어요"
    static let sourcesRequired = "출처를 하나 이상 골라 주세요"
    static let profileRequired = "담당할 직원을 골라 주세요"
    static let disconnectedNotice = "고객 채널을 껐어요. 이미 만든 고객 주제와 대화는 그대로 남아 있어요."
    static let disconnectHint = "끄면 새 고객 문의는 주제로 만들어지지 않아요. 이미 만든 주제는 그대로 남아요."
    static let connectHint = "고른 직원의 고객 문의가 이 프로젝트의 주제로 나타나요. 고객 1명당 주제 1개예요."

    /// `연결됨 · 흑우 · 인스타·톡톡` / `연결 안 됨`. 직원 이름은 멤버의 표시 이름(없으면 프로필).
    static func status(of project: Project) -> String {
        guard let channel = project.customerChannel else { return "연결 안 됨" }
        let name = project.members.first { $0.profile == channel.profile }?.displayNameOrProfile ?? channel.profile
        return "연결됨 · \(name) · \(sourcesText(channel.sources))"
    }

    /// 출처를 `인스타·톡톡`으로(계약 순서 `instagram`, `naver_talk`).
    static func sourcesText(_ sources: [String]) -> String {
        CustomerChannelForm.ordered(sources).map(CustomerSource.displayName(for:)).joined(separator: "·")
    }

    /// 프로젝트 화면 칩 글자.
    static func chipTitle(for project: Project) -> String {
        project.customerChannel == nil ? "고객 채널" : "고객 채널 · 연결됨"
    }

    /// 칩·문맥 메뉴가 읽히는 접근성 이름: `고객 채널, 연결됨, 흑우, 인스타·톡톡` / `고객 채널, 연결 안 됨`.
    static func chipAccessibilityName(for project: Project) -> String {
        "고객 채널, " + status(of: project).replacingOccurrences(of: " · ", with: ", ")
    }

    /// 켜기·바꾸기 오류 문구. 모르는 오류는 기존 오류 안내 방식을 쓴다.
    static func errorText(_ error: Error) -> String {
        switch error as? HejoError {
        case .notAMember?: return notAMember
        case .invalidValue?: return sourcesRequired   // 이 요청에서 400 invalid_value는 `sources`뿐이다(계약 6절)
        default: return TerminalErrorText.text(error)
        }
    }
}

/// '켜기…' 카드의 입력(담당 직원 하나 + 출처 하나 이상).
struct CustomerChannelForm: Equatable, Sendable {
    var profile: String?
    var sources: Set<String>

    /// 연결이 있으면 그 값으로, 없으면 담당(멤버일 때) 아니면 첫 멤버와 모든 출처로 채운다.
    static func initial(for project: Project) -> CustomerChannelForm {
        if let channel = project.customerChannel {
            return CustomerChannelForm(profile: channel.profile, sources: Set(channel.sources))
        }
        let lead = project.members.first { $0.profile == project.leadProfile }?.profile
        return CustomerChannelForm(profile: lead ?? project.members.first?.profile, sources: Set(CustomerSource.all))
    }

    /// 계약 순서(`instagram`, `naver_talk`)로 정렬하고 모르는 값·중복은 뺀다.
    static func ordered(_ sources: some Sequence<String>) -> [String] {
        let wanted = Set(sources)
        return CustomerSource.all.filter(wanted.contains)
    }

    var orderedSources: [String] { Self.ordered(sources) }

    /// 직원이 있고 출처가 하나 이상이다.
    var canSubmit: Bool { profile != nil && !orderedSources.isEmpty }

    mutating func toggle(_ source: String) {
        if sources.contains(source) { sources.remove(source) } else { sources.insert(source) }
    }

    /// 보내기 전 검증 문구(통과하면 `nil`).
    var validationText: String? {
        if profile == nil { return CustomerChannelText.profileRequired }
        if orderedSources.isEmpty { return CustomerChannelText.sourcesRequired }
        return nil
    }
}
