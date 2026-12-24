// 헤드 위임(V7.7, docs/changes/head-delegation/handoff.md REQ-HDG-05): 헤드의 답 아래 위임 줄과, 직원 표시 이름 찾기.
import HejoCore
import SwiftUI

/// 직원 프로필의 표시 이름 찾기. 위임 줄과 대기 카드가 함께 쓴다.
/// 선택한 프로젝트 구성원(`crew`)을 먼저 보고, 모델이 아는 다른 프로젝트·관제실·금융 공간의 구성원도 본다.
/// 아무 데도 없으면 프로필 이름 그대로(REQ-HDG-05 AC-05).
enum StaffNames {
    /// 이 모델이 아는 직원 전부(앞의 것이 우선).
    @MainActor
    static func knownMembers(_ model: TerminalModel) -> [Member] {
        var all = model.crew
        for project in model.projects.items { all += project.members }
        if let head = model.headProject { all += head.members }
        if let finance = model.financeProject { all += finance.members }
        return all
    }

    /// `members`에서 그 프로필의 표시 이름(앞의 것이 우선). 없으면 프로필 그대로.
    static func displayName(of profile: String, among members: [Member]) -> String {
        members.first { $0.profile == profile }?.displayNameOrProfile ?? profile
    }

    @MainActor
    static func displayName(of profile: String, model: TerminalModel) -> String {
        displayName(of: profile, among: knownMembers(model))
    }
}

/// 헤드의 답 아래 위임 줄(위임마다 한 줄). 누르면 그 위임의 주제로 간다(`TerminalModel.openTopic(id:)`).
/// 보고 줄에 작업 후 화면(`screenAttachmentID`, 결제 후 화면이나 부탁한 결과 사진)이 있으면 줄 아래에 작은 사진을 보인다.
struct DelegationLinksView: View {
    let links: [DelegationLink]
    let model: TerminalModel
    /// 이 답이 속한 주제(작업 후 화면을 읽는 곳). 주지 않으면 지금 고른 주제로 읽는다.
    var topicID: String? = nil
    /// 맡긴 일의 상태를 찾을 주제(헤드의 답이 있는 주제). 주지 않으면 상태를 모르는 접힌 줄이다.
    var headTopicID: String? = nil

    static let accessibilityID = "chat.delegation.link"

    /// 작업 후 화면을 읽을 첨부 열쇠. 보고 줄이 아니거나 첨부 id·주제가 없으면 nil.
    static func screenKey(for link: DelegationLink, topicID: String?) -> AttachmentPhotoStore.Key? {
        guard link.isReport, let attachment = link.screenAttachmentID, !attachment.isEmpty,
              let topicID, !topicID.isEmpty else { return nil }
        return AttachmentPhotoStore.Key(topicID: topicID, attachmentID: attachment)
    }

    /// 줄 문구: 보고면 "자세히 보기 · <직원>의 <편명> <제목>", 그 밖(넘김)은 "넘긴 작업 · …". 제목이 비면 편명만.
    static func label(for link: DelegationLink, displayName: String) -> String {
        "\(link.isReport ? "자세히 보기" : "넘긴 작업") · \(displayName)의 \(flight(of: link))"
    }

    /// 화면에 보이는 "<직원> · <편명> <제목>". 이름만 진하고, 자리가 모자라면 맨 뒤의 제목부터 준다.
    static func target(of link: DelegationLink, name: String, ink: Color) -> Text {
        Text("\(Text(name).fontWeight(.semibold).foregroundStyle(ink)) · \(flight(of: link))")
    }

    private static func flight(of link: DelegationLink) -> String {
        let title = link.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? link.flightCode : "\(link.flightCode) \(title)"
    }

    /// 말하는 탑승권에 함께 나올 직원. 넘긴 줄 가운데 진행 중인 것이 하나도 없으면 비어 있고, 줄마다 접힌 줄로 보인다.
    static func ticket(_ holders: [TicketHolder]) -> [TicketHolder] {
        holders.contains { $0.phase != nil } ? holders : []
    }

    var body: some View {
        let members = StaffNames.knownMembers(model)
        let name = { (profile: String) in StaffNames.displayName(of: profile, among: members) }
        let open = { (link: DelegationLink) in _ = Task { await model.openTopic(id: link.topicID) } }
        let holders = Self.ticket(model.ticketHolders(links: links.filter { !$0.isReport }, headTopicID: headTopicID))
        VStack(alignment: .leading, spacing: 5) {
            ForEach(links) { link in
                if link.isReport || holders.isEmpty {
                    ClosedDelegationRow(link: link, displayName: name(link.profile)) { open(link) }
                } else if link.id == holders.first?.id {
                    VoiceTicketCard(
                        holders: holders, showsTools: model.chatPreferences.toolDisplay != .off, displayName: name, open: open)
                }
                if let key = Self.screenKey(for: link, topicID: topicID ?? model.selectedTopicID) {
                    DelegationScreenTile(key: key, photos: model.attachmentPhotos)
                }
            }
        }
    }
}

/// 보고 줄의 "작업 후 화면" 작은 사진. 그 답의 주제에서 보낸 사진 읽기 API로 읽고(`AttachmentPhotoStore`),
/// 그림은 메모리에만 둔다. 누르면 말풍선 사진과 같은 방식으로 크게 본다. 결제나 작업의 완료를 보증하지 않는다.
struct DelegationScreenTile: View {
    static let identifier = "chat.delegation.screen"
    static let title = "작업 후 화면"
    static let failedText = "화면을 불러오지 못했습니다"
    static let tileMaxSize = CGSize(width: 200, height: 130)

    let key: AttachmentPhotoStore.Key
    let photos: AttachmentPhotoStore

    static func label(failed: Bool) -> String { failed ? "\(title), \(failedText)" : title }

    var body: some View {
        let state = photos.state(for: key)
        VStack(alignment: .leading, spacing: 3) {
            Text(Self.title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Button { MessagePhotoTile.tap(photos, key) } label: {
                tile(state)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.label(failed: state == .failed))
            .accessibilityIdentifier(Self.identifier)
            .accessibilityAddTraits(.isButton)
            .privacySensitive()
            .modifier(LoadsPhotoWhenVisible(photos: photos, key: key))
            .popover(isPresented: MessagePhotoTile.presentation(photos, key)) {
                if let image = photos.image(for: key) {
                    let side = MessagePhotoTile.enlargedMaxSide
                    let size = MessagePhotoTile.fit(image, max: CGSize(width: side, height: side))
                    Image(decorative: image, scale: 1).resizable().interpolation(.high)
                        .frame(width: size.width, height: size.height)
                        .padding(8)
                        .accessibilityLabel(Self.title)
                        .privacySensitive()
                }
            }
        }
        .padding(.leading, 10)
    }

    @ViewBuilder private func tile(_ state: AttachmentPhotoStore.State) -> some View {
        switch state {
        case .loaded(let image):
            let size = MessagePhotoTile.fit(image, max: Self.tileMaxSize)
            Image(decorative: image, scale: 1).resizable().interpolation(.high)
                .frame(width: size.width, height: size.height)
        case .loading, .failed:
            let failed = state == .failed
            VStack(spacing: 4) {
                Image(systemName: failed ? "exclamationmark.triangle" : "photo")
                if failed { Text(Self.failedText).font(.caption2).lineLimit(2).multilineTextAlignment(.center) }
            }
            .padding(.horizontal, 8)
            .frame(width: 150, height: 90)
            .background(.primary.opacity(0.1))
        }
    }
}
