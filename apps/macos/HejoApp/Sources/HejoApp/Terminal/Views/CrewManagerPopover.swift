// HEJO v1 10단계 추가 4(갈래 D, C1). ＋가 여는 '직원 입장·퇴장' 팝오버.
// Hermes의 모든 직원을 한 줄씩 보여 주고(아바타·표시 이름·역할·이 프로젝트에 있는지), 입장·퇴장을 누른다.
// 퇴장은 확인을 한 번 거친다. 담당이면 '담당이 비게 돼요', 고객 채널이 연결된 직원이면 '고객 채널도 꺼져요'를 확인 문장에 넣는다.
import HejoCore
import SwiftUI

struct CrewManagerPopover: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CrewManagerText.title).font(.system(size: 14, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            content
            if let message = model.crewManager?.message {
                Text(message).font(.system(size: 11)).foregroundStyle(TerminalPalette.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("crew.manage.message")
            }
            Divider()
            Button { model.submit(.openAgentSettings) } label: {
                Text(CrewManagerText.hireLinkTitle).font(.system(size: 12)).foregroundStyle(palette.accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(CrewManagerText.hireLinkTitle)
            .accessibilityIdentifier("crew.manage.hireLink")
        }
        .padding(12).frame(width: 320, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        switch model.crewManager?.phase ?? .loading {
        case .loading:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(CrewManagerText.loading).font(.system(size: 12)) }
        case .failed(let text):
            Text(text).font(.system(size: 12)).foregroundStyle(TerminalPalette.error)
        case .loaded(let agents):
            if agents.isEmpty {
                Text(CrewManagerText.empty).font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) { ForEach(agents) { row($0) } }
            }
        }
    }

    private func row(_ agent: AgentSummary) -> some View {
        let project = model.selectedProject
        let present = project?.members.contains { $0.profile == agent.profile } ?? false
        let isLead = project?.leadProfile == agent.profile
        let name = agent.displayName.isEmpty ? agent.profile : agent.displayName
        let state = model.crewManager
        let pending = state?.pendingRemoval == agent.profile
        let busy = state?.busy.contains(agent.profile) ?? false
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                AvatarView(profile: agent.profile, name: name, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if isLead {
                            Text(CrewManagerText.leadBadge).font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(TerminalPalette.amberInk).padding(.horizontal, 5).padding(.vertical, 1)
                                .background(palette.accent, in: Capsule())
                        }
                    }
                    Text(RoleLabel.text(for: agent.role) + " · " + (present ? CrewManagerText.presentLabel : CrewManagerText.absentLabel))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if present {
                    actionButton(CrewManagerText.leaveTitle, id: "crew.leave.\(agent.profile)", disabled: busy || pending) {
                        model.submit(.askRemoveMember(profile: agent.profile))
                    }
                } else {
                    actionButton(CrewManagerText.enterTitle, id: "crew.enter.\(agent.profile)", disabled: busy) {
                        model.submit(.addMember(profile: agent.profile))
                    }
                }
            }
            if pending {
                Text(CrewManagerText.leaveConfirmMessage(profile: agent.profile, name: name, in: project))
                    .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    Button(CrewManagerText.cancelTitle) { model.submit(.cancelRemoveMember) }
                        .accessibilityIdentifier("crew.leave.cancel.\(agent.profile)")
                    Button(CrewManagerText.confirmLeaveTitle) { model.submit(.removeMember(profile: agent.profile)) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("crew.leave.confirm.\(agent.profile)")
                }
                .controlSize(.small)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name), \(RoleLabel.text(for: agent.role)), " + (present ? "프로젝트에 있음" : "프로젝트에 없음") + (isLead ? ", 담당" : ""))
    }

    private func actionButton(_ title: String, id: String, disabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).frame(height: 24)
                .overlay(Capsule().strokeBorder(palette.line, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}
