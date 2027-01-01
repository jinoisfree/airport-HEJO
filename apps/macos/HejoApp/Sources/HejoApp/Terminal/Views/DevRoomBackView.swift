import HejoCore
import SwiftUI

/// 헤드 채팅 카드의 뒷면 내용: 개발팀장과의 대화를 그대로 넣는다. 카드 바탕과 머리 카드는 부르는 쪽이 그린다.
struct DevRoomBackView: View {
    let session: HeadDevSession
    let link: DevLink
    let model: TerminalModel
    @Environment(\.palette) private var palette

    static let openingText = "개발팀장과의 대화를 여는 중이에요."
    static let noSettingsText = "서버 설정을 확인할 수 없어 개발팀장과의 대화를 열지 못했어요."

    init(session: HeadDevSession, link: DevLink, model: TerminalModel) {
        self.session = session
        self.link = link
        self.model = model
    }

    var body: some View {
        if let settings = model.navigation.context?.agents {
            // 목록을 받는 동안 다른 작업이 잠깐 골라질 수 있다. 짝인 작업이 잡힌 뒤에만 조작할 수 있게 한다.
            if session.workspace.selectedID == link.jobID {
                StudioWorkspaceChat(model: settings, workspace: session.workspace, push: SettingsPushReviewClient(model: settings),
                                    hire: nil, leadProfile: link.lead, hosted: true, flightLink: link)
                    .environment(\.agentPhotoClient, model.pluginClient)
            } else if let failure = session.workspace.listError {
                VStack {
                    Text(failure)
                    Button("다시 읽기") { Task { await session.attach(link) } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                note(session.workspace.error ?? Self.openingText)
            }
        } else {
            note(Self.noSettingsText)
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.callout).foregroundStyle(palette.dim)
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("chat.devRoom.note")
    }
}
