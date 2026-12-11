// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import Testing
@testable import HejoApp

/// 받는 직원 표시(계약 9.1): 멘션 → 마지막으로 답한 직원 → 프로젝트 담당.
@Suite struct RecipientDisplayTests {
    private let mira = Member(profile: "mira", displayName: "Mira", role: "writer", status: .standby, joinedAt: "2026-01-01T00:00:00Z")
    private let atlas = Member(profile: "atlas", displayName: "Atlas", role: "developer", status: .standby, joinedAt: "2026-01-01T00:00:00Z")
    private let nova = Member(profile: "nova", displayName: "Nova", role: "researcher", status: .standby, joinedAt: "2026-01-01T00:00:00Z")
    private var members: [Member] { [mira, atlas, nova] }

    // 규칙: @멘션이 있으면 멘션된 직원이 받고, 서버에는 명시 수신자(`to`)로 보낸다.
    @Test func mentionPicksMentionedMember() {
        let display = RecipientResolver.resolve(text: "@Atlas 프리뷰 만들어줘", members: members, defaultRecipient: nil)
        #expect(display == .mentioned([atlas]))
        #expect(display.explicitRecipients == ["atlas"])
        #expect(display.title == "Atlas")
        #expect(display.reasonText == "멘션")
        #expect(display.placeholder == "Atlas에게 메시지 · @직원, /commands, /skills")
    }

    // 규칙: 여러 멘션은 멘션 순서로, 같은 직원은 한 번만 센다(이름 대소문자 무시).
    @Test func mentionsKeepOrderAndDropDuplicates() {
        let display = RecipientResolver.resolve(text: "@nova 그리고 @Atlas, 다시 @NOVA", members: members, defaultRecipient: nil)
        #expect(display == .mentioned([nova, atlas]))
        #expect(display.explicitRecipients == ["nova", "atlas"])
        #expect(display.title == "Nova, Atlas")
    }

    // 규칙: 멘션이 없으면 `default_recipient`를 그대로 보여 준다(마지막으로 답한 직원). 명시 수신자는 보내지 않는다.
    @Test func withoutMentionUsesLastResponder() {
        let display = RecipientResolver.resolve(
            text: "계속해 줘", members: members, defaultRecipient: DefaultRecipient(profile: "atlas", reason: .lastResponder))
        #expect(display == .lastResponder(atlas))
        #expect(display.explicitRecipients == nil)
        #expect(display.reasonText == "마지막으로 답함")
        #expect(display.canSend)
        #expect(display.primaryProfile == "atlas")
    }

    // 규칙: 마지막으로 답한 직원이 없으면 프로젝트 담당이 받는다.
    @Test func withoutMentionAndResponderUsesLead() {
        let display = RecipientResolver.resolve(
            text: "시작", members: members, defaultRecipient: DefaultRecipient(profile: "mira", reason: .lead))
        #expect(display == .lead(mira))
        #expect(display.reasonText == "프로젝트 담당")
    }

    // 규칙: 받을 직원이 없으면(담당 해제 등) 보낼 수 없다 — 묵시적 대체 금지.
    @Test func noRecipientCannotSend() {
        let display = RecipientResolver.resolve(text: "안녕", members: members, defaultRecipient: nil)
        #expect(display == .none)
        #expect(!display.canSend)
        #expect(display.primaryProfile == nil)
        #expect(display.placeholder == "받을 직원이 없어요 · @직원으로 지정하세요")
    }

    // 규칙: 멤버가 아닌 이름을 멘션하면 보내지 못한다(서버가 거절하는 경우를 미리 막는다).
    @Test func unknownMentionBlocksSending() {
        let display = RecipientResolver.resolve(
            text: "@Bob 도와줘 @Atlas", members: members, defaultRecipient: DefaultRecipient(profile: "mira", reason: .lead))
        #expect(display == .unknownMention(["Bob"]))
        #expect(!display.canSend)
        #expect(display.explicitRecipients == nil)
    }

    // 규칙: 이메일 주소의 @는 멘션이 아니다(@는 글 맨 앞이나 공백 바로 뒤에서만).
    @Test func emailAddressIsNotAMention() {
        let display = RecipientResolver.resolve(
            text: "user@example.com 으로 보내줘", members: members, defaultRecipient: DefaultRecipient(profile: "nova", reason: .lastResponder))
        #expect(display == .lastResponder(nova))
    }

    // 규칙: 한글 이름 뒤에 조사가 붙어도 그 직원이고, 영문 이름은 글자가 더 이어지면 다른 이름이다.
    @Test func koreanParticleAndLongerAsciiName() {
        let korean = Member(profile: "atlas", displayName: "아틀라스", role: nil, status: .standby, joinedAt: "2026-01-01T00:00:00Z")
        #expect(RecipientResolver.mentions(in: "@아틀라스에게 부탁", members: [korean]).members == [korean])
        let longer = RecipientResolver.mentions(in: "@Atlasia 안녕", members: [atlas])
        #expect(longer.members.isEmpty)
        #expect(longer.unknown == ["Atlasia"])
    }

    // 규칙: 사용자 메시지 아래에는 받은 직원 이름과 `에게 전달됨`을 보인다(프로필 이름이 멤버에 없으면 프로필 이름 그대로).
    @Test func receiptTextNamesRecipients() {
        #expect(RecipientResolver.receiptText(recipients: ["atlas"], members: members) == "Atlas에게 전달됨")
        #expect(RecipientResolver.receiptText(recipients: ["nova", "atlas"], members: members) == "Nova, Atlas에게 전달됨")
        #expect(RecipientResolver.receiptText(recipients: ["ghost"], members: members) == "ghost에게 전달됨")
        #expect(RecipientResolver.receiptText(recipients: nil, members: members) == nil)
        #expect(RecipientResolver.receiptText(recipients: [], members: members) == nil)
    }

    // 10단계 추가 5: 프로젝트 멤버가 1명이면 '○○에게 전달됨'을 보이지 않는다(받는 직원을 고를 일이 없다). 2명 이상이면 이름 글.
    @Test func receiptTextIsHiddenInAOneMemberProject() {
        #expect(RecipientResolver.receiptText(recipients: ["atlas"], members: [atlas]) == nil)
        #expect(RecipientResolver.receiptText(recipients: ["atlas", "nova"], members: [atlas]) == nil)
        #expect(RecipientResolver.receiptText(recipients: ["atlas"], members: [atlas, nova]) == "Atlas에게 전달됨")
        #expect(RecipientResolver.receiptText(recipients: ["atlas"], members: members) == "Atlas에게 전달됨")
    }

    // 이미 보낸 메시지도 지금 멤버 수를 따른다: 같은 메시지가 1명일 땐 숨고, 직원이 입장해 2명이 되면 보인다.
    @Test func receiptTextFollowsTheCurrentMemberCount() {
        let recipients = ["atlas"]
        #expect(RecipientResolver.receiptText(recipients: recipients, members: [atlas]) == nil)
        #expect(RecipientResolver.receiptText(recipients: recipients, members: [atlas, mira]) == "Atlas에게 전달됨")
        #expect(RecipientResolver.receiptText(recipients: recipients, members: [mira, atlas]) == "Atlas에게 전달됨")
    }

    // 전달 실패·대기 같은 상태 표시는 멤버 수와 무관하다(1명이어도 남는다).
    @Test func deliveryFailureStaysVisibleInAOneMemberProject() {
        let failed = Delivery(id: "dlv_1", messageID: "msg_1", recipientProfile: "atlas", topicSessionID: "tsess_1", state: .failed)
        let queued = Delivery(id: "dlv_2", messageID: "msg_1", recipientProfile: "atlas", topicSessionID: "tsess_1", state: .queued)
        #expect(RecipientResolver.receiptText(recipients: ["atlas"], members: [atlas]) == nil)
        #expect(DeliveryStatusText.lines(deliveries: [failed], mode: .queue, members: [atlas]) == ["Atlas · 전달하지 못했어요"])
        #expect(DeliveryStatusText.lines(deliveries: [queued], mode: .queue, members: [atlas]) == ["Atlas · 앞의 답이 끝나면 시작해요 (대기)"])
    }
}
