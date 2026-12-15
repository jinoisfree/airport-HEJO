import HejoCore
import SwiftUI

/// 금융 총괄 지정(`chat_state`의 후보 목록, `chat_assign`). 후보 이름은 서버가 준 `chat_agent.name` 그대로 보인다.
struct FinanceAgentPicker: View {
    static let unassignedTitle = "금융 총괄 지정"
    let desk: FinanceDesk
    let hire: AgentHireModel?
    @Local private var showingChoices = false
    @Local private var requestedHire = false
    @Local private var pendingProfile: String?

    private var profile: String { desk.lead?.profile ?? "" }

    var body: some View {
        Button {
            pendingProfile = nil
            showingChoices = true
        } label: {
            HStack(spacing: 4) {
                Text(desk.leadName ?? Self.unassignedTitle).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
        }
        .controlSize(.small)
        .disabled(desk.leadBusy || desk.lead == nil)
        .accessibilityIdentifier("finance.agent.picker")
        .popover(isPresented: $showingChoices) {
            if let pendingProfile {
                VStack(alignment: .leading, spacing: 12) {
                    Text(pendingProfile.isEmpty
                         ? "해제하면 금융 대화 입력이 막혀요. 지난 주제와 글은 그대로 남아요."
                         : "금융 총괄을 바꾸면 새 직원이 금융 대화를 이어받아요. 지난 주제와 글은 그대로 남아요.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("취소") { self.pendingProfile = nil }
                        Button(pendingProfile.isEmpty ? "금융 총괄 해제" : "금융 총괄 변경") {
                            assign(pendingProfile)
                        }.disabled(desk.leadBusy)
                    }
                }.padding().frame(width: 240)
            } else {
                choices
            }
        }
        .background {
            if let hire {
                HireSheetPresenter(hire: hire, requested: $requestedHire) {
                    Task {
                        await desk.refreshLead()
                        showingChoices = true
                    }
                }
            }
        }
    }

    private var choices: some View {
        let agents = desk.lead?.agents ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Text("금융 총괄").font(.headline)
            if agents.isEmpty {
                Text("지정할 직원이 없어요.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(agents) { agent in
                            Button { select(agent.profile) } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(agent.name)
                                        if agent.name != agent.profile {
                                            Text(agent.profile).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if profile == agent.profile { Image(systemName: "checkmark") }
                                }
                                .padding(6).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(profile == agent.profile)
                        }
                    }
                }.frame(maxHeight: 230)
            }
            Divider()
            if !profile.isEmpty {
                Button("금융 총괄 해제") { select("") }
            }
            if let hire {
                Button(HireText.button) {
                    Task {
                        guard !hire.isPresented, !hire.busy else { return }
                        showingChoices = false
                        requestedHire = true
                        await hire.begin()
                    }
                }
            }
        }
        .disabled(desk.leadBusy)
        .padding(14).frame(width: 240)
    }

    /// 이미 총괄이 있을 때 바꾸거나 해제하는 것은 한 번 더 확인한다. 처음 지정은 바로 한다.
    private func select(_ next: String) {
        if profile.isEmpty {
            assign(next)
        } else {
            pendingProfile = next
        }
    }

    private func assign(_ next: String) {
        showingChoices = false
        Task { await desk.assign(next) }
    }
}
