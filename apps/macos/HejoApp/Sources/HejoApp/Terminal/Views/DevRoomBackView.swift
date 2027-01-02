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
        let workspace = session.workspace
        if let settings = model.navigation.context?.agents {
            // 목록을 받는 동안 다른 작업이 잠깐 골라질 수 있다. 짝인 작업이 잡힌 뒤에만 조작할 수 있게 한다.
            if workspace.visible, HubPairedMonitor.matchingJob(link: link, workspace: workspace) != nil {
                StudioWorkspaceChat(model: settings, workspace: workspace, push: SettingsPushReviewClient(model: settings),
                                    hire: nil, leadProfile: link.lead, hosted: true, flightLink: link)
                    .environment(\.agentPhotoClient, model.pluginClient)
            } else if workspace.visible, workspace.otherTab == nil, workspace.hasReadTimeline,
                      let failure = workspace.transientStatusFailure,
                      let job = HubPairedMonitor.verifiedJob(link: link, workspace: workspace) {
                // 확인된 주 탭의 이전 기록과 다시 읽기만 제공한다. 질문·승인·입력은 새 상태를 받은 뒤에 올린다.
                let rows = workspace.flightEntries.filter { entry in
                    switch entry.row {
                    case .card(_, let card): return card.kind == "report"
                    case .photos: return false
                    default: return true
                    }
                }
                StudioFlightLog(workspace: workspace, job: job, link: link, rows: rows, loaded: true, failure: failure)
            } else if let failure = workspace.listError ?? workspace.statusError {
                VStack {
                    Text(failure)
                    Button("다시 읽기") { Task { await workspace.reload() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if workspace.selectedID == link.jobID {
                note(DevRoomWindow.unavailableText)
            } else {
                note(workspace.error ?? Self.openingText)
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
